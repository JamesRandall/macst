//! The last minute: snapshots that share the memory that didn't change,
//! and what was done to the machine between them. It's deterministic, so
//! replaying from a snapshot reaches any instruction exactly.

use crate::board::PAGE;
use crate::video::Frame;
use crate::floppy::Disc;
use crate::hd::Block;
use crate::machine::ST;
use crate::state::State;
use std::collections::{HashMap, VecDeque};
use std::sync::Arc;

type Pages = Vec<Arc<[u8]>>;

pub struct Snapshot {
    pub at: u64,
    chips: Vec<u8>,
    memory: Vec<Pages>,
    discs: [Option<Arc<Disc>>; 2],
    hard: Vec<Arc<HashMap<u64, Block>>>,
    /// Bytes that weren't already kept.
    fresh: usize,
    /// A small picture, RGBA.
    pub thumbnail: Vec<u32>,
}

/// Something done from outside.
#[derive(Clone, Copy, PartialEq, Debug)]
pub enum Act {
    Key(u8, bool),
    /// A mouse moved, in a port.
    Mouse(u8, i8, i8),
    /// What's held down on whatever's in a port.
    Port(u8, u16),
    /// Something else plugged in.
    Plug(u8, u8),
}
impl Act {
    pub fn perform(self, a: &mut ST) {
        match self {
            Act::Key(k, down) => a.board.ikbd.key(k, down, a.board.now),
            Act::Mouse(_, x, y) => a.board.ikbd.mouse(x, y),
            Act::Port(p, bits) => a.board.ikbd.ports[p as usize & 1].bits = bits,
            Act::Plug(p, kind) => a.board.ikbd.ports[p as usize & 1] = crate::ikbd::Port { kind, bits: 0 },
        }
    }
}

pub struct Rewinder {
    pub snapshots: VecDeque<Snapshot>,
    inputs: VecDeque<(u64, Act)>,
    /// Clocks between snapshots.
    pub interval: u64,
    pub keep: usize,
    /// Bytes to keep, at most.
    pub most: usize,
    pub enabled: bool,
}
impl Default for Rewinder {
    fn default() -> Self {
        Rewinder { snapshots: VecDeque::new(), inputs: VecDeque::new(), interval: 4_010_624, keep: 120, most: 600 << 20, enabled: true }
    }
}

pub const THUMB: (usize, usize) = (96, 72);

pub fn thumbnail(f: &Frame) -> Vec<u32> {
    let (w, h) = THUMB;
    let (x0, y0, vw, vh) = f.view();
    let (dx, dy) = ((vw / w).max(1), (vh / h).max(1));
    (0..w * h).map(|i| {
        let (x, y) = (x0 + i % w * vw / w, y0 + i / w * vh / h);
        let mut s = [0u32; 3];
        for n in 0..dx * dy {
            let p = f.pixels.get((y + n / dx) * f.width + x + n % dx).copied().unwrap_or(0);
            for (c, s) in s.iter_mut().enumerate() {
                *s += p >> (8 * c) & 255;
            }
        }
        let k = (dx * dy) as u32;
        0xFF00_0000 | s[2] / k << 16 | s[1] / k << 8 | s[0] / k
    }).collect()
}

/// The hard discs' blocks that have changed, in order.
pub fn hard_changes(a: &ST) -> Vec<Arc<HashMap<u64, Block>>> {
    a.hard_discs().iter().map(|d| d.changes.clone()).collect()
}

impl Rewinder {
    pub fn reset(&mut self) {
        self.snapshots.clear();
        self.inputs.clear();
    }
    pub fn capture_if_due(&mut self, a: &mut ST) {
        let due = self.snapshots.back().is_none_or(|s| a.board.now >= s.at + self.interval);
        if self.enabled && due {
            self.capture(a);
        }
    }

    /// Takes a snapshot now: also needed after anything from outside that isn't an input.
    pub fn capture(&mut self, a: &mut ST) {
        if !self.enabled {
            return;
        }
        let mut s = State::saver();
        a.sync_chips(&mut s);
        let chips = s.finish();
        let last = self.snapshots.back();
        let mut fresh = chips.len();
        let memory = a.board.memories().into_iter().enumerate().map(|(m, r)| {
            let old = last.and_then(|l| l.memory.get(m)).filter(|o| o.len() == r.dirty.len());
            let pages = r.data.chunks(PAGE).zip(r.dirty.iter_mut()).enumerate().map(|(i, (p, dirty))| {
                let changed = std::mem::take(dirty);
                match old.map(|o| &o[i]) {
                    Some(o) if !changed || **o == *p => o.clone(),
                    _ => {
                        fresh += p.len();
                        p.into()
                    }
                }
            });
            pages.collect()
        }).collect();
        let discs = std::array::from_fn(|i| a.board.fdc.drives[i].disc.clone());
        self.snapshots.push_back(Snapshot { at: a.board.now, chips, memory, discs, hard: hard_changes(a), fresh, thumbnail: thumbnail(&a.board.video.finished) });
        while self.snapshots.len() > self.keep || self.snapshots.len() > 4 && self.snapshots.iter().map(|s| s.fresh).sum::<usize>() > self.most {
            self.snapshots.pop_front();
            let first = self.snapshots[0].at;
            while self.inputs.front().is_some_and(|i| i.0 < first) {
                self.inputs.pop_front();
            }
        }
    }

    /// Does something to the machine, remembering when.
    pub fn input(&mut self, a: &mut ST, act: Act) {
        act.perform(a);
        if self.enabled {
            self.inputs.push_back((a.board.now, act));
        }
    }

    /// The oldest moment there is to go back to.
    pub fn oldest(&self) -> Option<u64> {
        self.snapshots.front().map(|s| s.at)
    }

    fn restore(&self, a: &mut ST, i: usize) {
        let s = &self.snapshots[i];
        for (d, was) in a.board.fdc.drives.iter_mut().zip(&s.discs) {
            d.disc = was.clone();
        }
        for (d, was) in a.hard_discs_mut().into_iter().zip(&s.hard) {
            d.changes = was.clone();
        }
        for (r, was) in a.board.memories().into_iter().zip(&s.memory) {
            for (i, p) in was.iter().enumerate() {
                r.data[i * PAGE..i * PAGE + p.len()].copy_from_slice(p);
            }
            r.dirty.fill(true);
        }
        a.sync_chips(&mut State::loader(&s.chips));
    }

    /// The snapshot to start from to be somewhere before `at`.
    pub fn before(&self, at: u64) -> Option<usize> {
        self.snapshots.iter().rposition(|s| s.at < at)
    }

    /// Restores a snapshot and replays from it, an instruction at a time,
    /// until `done` says so (it's asked before each).
    pub fn replay(&self, a: &mut ST, from: usize, mut done: impl FnMut(&mut ST) -> bool) {
        // (What's printed was printed the first time.)
        let (printed, total) = (std::mem::take(&mut a.board.printed), a.board.printed_total);
        let serial = std::mem::take(&mut a.board.mfp.serial_out);
        self.restore(a, from);
        let start = self.snapshots[from].at;
        let mut inputs = self.inputs.iter().filter(|i| i.0 >= start).peekable();
        let wanted = std::mem::replace(&mut a.board.sound.wanted, false);
        loop {
            while let Some(i) = inputs.next_if(|i| i.0 <= a.board.now) {
                i.1.perform(a);
            }
            if done(a) {
                break;
            }
            a.step();
        }
        a.board.sound.wanted = wanted;
        a.board.printed = printed;
        a.board.printed_total = total;
        a.board.mfp.serial_out = serial;
        a.board.sound.resume(a.board.now);
        a.board.sound.output.clear();
    }

    /// Goes to a moment in the past, exactly. What came after stays until
    /// the machine runs on: see `truncate`.
    pub fn go_to(&self, a: &mut ST, at: u64) -> bool {
        match self.snapshots.iter().rposition(|s| s.at <= at) {
            Some(i) => {
                // (From a frame earlier, if there's one, so there's a whole picture.)
                self.replay(a, i, |a| a.board.now >= at);
                true
            }
            None => false,
        }
    }

    /// Forgets what was to come: the past has changed.
    pub fn truncate(&mut self, now: u64) {
        while self.snapshots.back().is_some_and(|s| s.at > now) {
            self.snapshots.pop_back();
        }
        while self.inputs.back().is_some_and(|i| i.0 > now) {
            self.inputs.pop_back();
        }
    }

    /// Memory used, counting what's shared once.
    pub fn bytes(&self) -> usize {
        self.snapshots.iter().map(|s| s.fresh).sum()
    }
}
