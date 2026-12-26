//! A whole ST: which one, what it's fitted with, and running it.

use crate::board::{Board, Clock, HZ};
use crate::cpu::{self, Cpu};
use crate::floppy::Disc;
use crate::hd::HardDisc;
use crate::rom;
use crate::state::{State, Sync};
use std::sync::Arc;

#[derive(Clone, PartialEq, Debug)]
pub struct Config {
    pub model: &'static str,
    pub cpu: cpu::Model,
    pub mhz: f64,
    pub fpu: bool,
    /// 60 Hz, as it was in America.
    pub ntsc: bool,
    /// The high resolution monitor, rather than a colour one.
    pub mono: bool,
    /// In kilobytes.
    pub memory: usize,
    pub blitter: bool,
    /// The STE's palette, scrolling and sound.
    pub ste: bool,
    pub clock: bool,
    /// 0 none, 1 double density, 2 high.
    pub floppies: [u8; 2],
}

pub struct Model {
    pub name: &'static str,
    pub title: &'static str,
    pub year: u16,
    pub about: &'static str,
    /// Versions of TOS that suit it, the best first.
    pub tos: &'static [&'static str],
}
pub const MODELS: [Model; 7] = [
    Model { name: "520st", title: "520ST", year: 1985, about: "The first of them, with half a megabyte", tos: &["1.00", "1.02", "1.04"] },
    Model { name: "520stfm", title: "520STFM", year: 1986, about: "With the disc drive and power supply inside", tos: &["1.02", "1.04", "1.00"] },
    Model { name: "1040stfm", title: "1040STFM", year: 1986, about: "A megabyte. What most games were made for", tos: &["1.02", "1.04", "1.00"] },
    Model { name: "megast", title: "Mega ST", year: 1987, about: "A separate keyboard, a blitter and a clock", tos: &["1.04", "1.02", "2.06"] },
    Model { name: "520ste", title: "520STE", year: 1989, about: "4096 colours, scrolling and stereo samples", tos: &["1.62", "1.06", "2.06"] },
    Model { name: "1040ste", title: "1040STE", year: 1989, about: "The same, with a megabyte", tos: &["1.62", "1.06", "2.06"] },
    Model { name: "megaste", title: "Mega STE", year: 1991, about: "16 MHz, in the TT’s case", tos: &["2.06", "2.05"] },
];

impl Config {
    /// As it was sold.
    pub fn model(name: &str) -> Option<Config> {
        let m = MODELS.iter().find(|m| m.name == name)?;
        let base = Config { model: m.name, cpu: cpu::Model::M68000, mhz: 8.0, fpu: false, ntsc: false, mono: false, memory: 1024, blitter: false, ste: false, clock: false, floppies: [1, 0] };
        Some(match m.name {
            "520st" | "520stfm" => Config { memory: 512, ..base },
            "megast" => Config { memory: 2048, blitter: true, clock: true, ..base },
            "520ste" => Config { memory: 512, blitter: true, ste: true, ..base },
            "1040ste" => Config { blitter: true, ste: true, ..base },
            "megaste" => Config { memory: 4096, blitter: true, ste: true, clock: true, mhz: 16.0, floppies: [2, 0], ..base },
            _ => base,
        })
    }
    /// The clocks everything's counted in, a second.
    pub fn hz(&self) -> f64 {
        HZ as f64
    }
}

/// Why it stopped.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Stop {
    Time,
    Frame,
    Debugger,
}

pub struct ST {
    pub cpu: Cpu,
    pub board: Board,
    pub config: Config,
}

impl ST {
    pub fn new(config: Config, rom: Arc<Vec<u8>>, hard: Vec<HardDisc>) -> ST {
        let c = &config;
        let at = rom::address(&rom);
        let mut b = Board::new(c.memory, rom, at);
        (b.video.ste, b.video.mono, b.sound.dma.ste) = (c.ste, c.mono, c.ste);
        b.has_blitter = c.blitter;
        b.clock = c.clock.then(Clock::default);
        b.speed = (c.model == "megaste").then_some(3);
        b.fdc.hard = hard.into_iter().take(8).collect();
        for (d, k) in b.fdc.drives.iter_mut().zip(c.floppies) {
            d.present = k > 0;
            d.high = k == 2;
        }
        b.set_speed(c.mhz);
        let mut s = ST { cpu: Cpu::new(c.cpu, c.fpu), board: b, config };
        s.power_cycle();
        s
    }

    pub fn power_cycle(&mut self) {
        for r in self.board.memories() {
            r.data.fill(0);
            r.dirty.fill(true);
        }
        for d in 0..8 {
            (self.cpu.d[d], self.cpu.a[d]) = (0, 0);
        }
        self.board.memory_config = 0;
        self.board.ikbd.power_cycle();
        self.reset();
    }
    /// The button on the back.
    pub fn reset(&mut self) {
        self.board.reset_chips();
        self.cpu.reset(&mut self.board);
    }
    /// What the time was, in seconds since 1970, when it was switched on.
    pub fn set_epoch(&mut self, t: i64) {
        if let Some(c) = &mut self.board.clock {
            c.epoch = t;
        }
        self.board.ikbd.epoch = t;
    }

    #[inline]
    pub fn step(&mut self) {
        self.board.pc = self.cpu.pc;
        self.cpu.step(&mut self.board);
        if self.board.reset_line {
            self.board.reset_line = false;
            self.board.reset_chips();
        }
    }
    /// Runs until a time, or a frame's been finished.
    pub fn run(&mut self, target: u64, frame: bool) -> Stop {
        let n = self.board.video.frame_number;
        while self.board.now < target {
            self.step();
            if self.board.video.frame_number != n && frame {
                return Stop::Frame;
            }
        }
        Stop::Time
    }
    pub fn seconds(&self) -> f64 {
        self.board.now as f64 / HZ as f64
    }

    pub fn insert(&mut self, drive: usize, d: Option<Arc<Disc>>) {
        self.board.fdc.insert(drive, d, self.board.now);
    }
    pub fn hard_discs(&self) -> Vec<&HardDisc> {
        self.board.fdc.hard.iter().collect()
    }
    pub fn hard_discs_mut(&mut self) -> Vec<&mut HardDisc> {
        self.board.fdc.hard.iter_mut().collect()
    }

    /// Everything but memory and discs.
    pub fn sync_chips(&mut self, s: &mut State) {
        self.cpu.sync(s);
        self.board.sync_chips(s);
    }
}
