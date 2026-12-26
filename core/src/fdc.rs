//! The floppy controller, a WD1772, its drives, and Atari's DMA chip, which
//! moves what it reads to memory, and does the same for hard discs on the
//! ACSI port.

use crate::floppy::{Disc, Odd, Track};
use crate::hd::HardDisc;
use crate::state::{State, Sync};
use crate::sync_fields;
use std::sync::Arc;

/// The processor's clocks for a byte to go by, and for a turn of the disc.
const BYTE: u64 = 256;
const TURN: u64 = 6250 * BYTE;
const MS: u64 = 8021;

const BUSY: u8 = 1;
const DRQ: u8 = 2;
const LOST: u8 = 4;
const CRC: u8 = 8;
const MISSING: u8 = 16;
const DELETED: u8 = 32;
const PROTECTED: u8 = 64;
const MOTOR: u8 = 128;

#[derive(Clone, Default)]
pub struct Drive {
    pub disc: Option<Arc<Disc>>,
    pub present: bool,
    pub high: bool,
    pub cylinder: u8,
    pub motor: bool,
    /// Until when it looks write protected, as it does while a disc's going in or out.
    changing: u64,
    /// For drive noises: every step.
    pub steps: u32,
}
sync_fields!(Drive { present, high, cylinder, motor, changing, steps });

#[derive(Clone, Copy, PartialEq, Debug, Default)]
#[repr(u8)]
enum Phase {
    #[default]
    Idle,
    /// Going up to speed.
    Spin,
    Step,
    /// After a seek, checking it's on the right track.
    Verify,
    /// Looking for a sector.
    Find,
    Data,
    End,
}
const PHASES: [Phase; 7] = [Phase::Idle, Phase::Spin, Phase::Step, Phase::Verify, Phase::Find, Phase::Data, Phase::End];

pub struct Fdc {
    pub drives: [Drive; 2],
    /// Don't wait for the disc to turn.
    pub fast: bool,
    /// From the sound chip's port: which drive, and which side.
    pub selected: Option<usize>,
    pub side: usize,

    pub status: u8,
    pub track: u8,
    pub sector: u8,
    pub data: u8,
    pub command: u8,
    phase: Phase,
    inward: bool,
    pub irq: bool,
    next: u64,
    motor_off: u64,
    /// What's being moved, and how much of it has been.
    buffer: Vec<u8>,
    done: usize,
    each: u64,
    found: u8,

    // The DMA chip.
    pub mode: u16,
    pub address: u32,
    pub count: u16,
    fifo: Vec<u8>,
    /// Bytes of the sector the count's on.
    moved: u16,
    error: bool,

    // The ACSI port.
    pub hard: Vec<HardDisc>,
    packet: Vec<u8>,
    acsi_status: u8,
    pub acsi_irq: bool,
    sense: u8,
    pub activity: u32,
    noise: u32,
}

impl Default for Fdc {
    fn default() -> Self {
        Fdc {
            drives: Default::default(), fast: false, selected: None, side: 0, status: 0, track: 0, sector: 1, data: 0, command: 0, phase: Phase::Idle, inward: false, irq: false, next: u64::MAX, motor_off: 0, buffer: vec![], done: 0, each: BYTE, found: 0,
            mode: 0, address: 0, count: 0, moved: 0, fifo: vec![], error: false, hard: vec![], packet: vec![], acsi_status: 0, acsi_irq: false, sense: 0, activity: 0, noise: 1,
        }
    }
}

/// What the controller needs of the machine: its memory.
pub trait Memory {
    fn get(&self, a: u32) -> u8;
    fn put(&mut self, a: u32, b: &[u8]);
}

impl Fdc {
    pub fn reset(&mut self) {
        (self.status, self.track, self.sector, self.data, self.phase, self.irq, self.next) = (0, 0, 1, 0, Phase::Idle, false, u64::MAX);
        (self.mode, self.count, self.error) = (0, 0, false);
        (self.acsi_irq, self.acsi_status) = (false, 0);
        self.fifo.clear();
        self.packet.clear();
        for d in &mut self.drives {
            d.motor = false;
        }
    }
    pub fn insert(&mut self, n: usize, d: Option<Arc<Disc>>, now: u64) {
        let Some(x) = self.drives.get_mut(n) else { return };
        // (Taking one out covers the hole, and so does putting one in.)
        x.changing = now + 300 * MS;
        x.disc = d;
    }
    pub fn writing(&self) -> bool {
        self.phase == Phase::Data && self.command & 0xA0 == 0xA0 && self.command & 0xF0 != 0xE0
    }
    /// Which drive and side, from the sound chip's port A.
    pub fn select(&mut self, port: u8) {
        self.side = (port & 1 == 0) as usize;
        self.selected = if port & 2 == 0 { Some(0) } else if port & 4 == 0 { Some(1) } else { None };
        self.motors();
    }
    fn motors(&mut self) {
        for (i, d) in self.drives.iter_mut().enumerate() {
            d.motor = d.present && self.selected == Some(i) && self.status & MOTOR != 0;
        }
    }
    fn drive(&self) -> Option<&Drive> {
        self.selected.map(|n| &self.drives[n]).filter(|d| d.present)
    }
    fn disc(&self) -> Option<&Arc<Disc>> {
        // (An ordinary drive can't read a high density disc.)
        self.drive().and_then(|d| d.disc.as_ref().filter(|x| d.high || !x.high_density()))
    }
    fn protected(&self, now: u64) -> bool {
        self.drive().is_some_and(|d| now < d.changing || d.disc.as_ref().is_none_or(|x| x.protected))
    }
    fn wait(&mut self, now: u64, clocks: u64) {
        self.next = now + if self.fast { clocks.min(2000).max(clocks / 40) } else { clocks };
    }

    // MARK: Its registers

    fn read_register(&mut self, now: u64) -> u8 {
        match self.mode >> 1 & 3 {
            0 => {
                self.irq = false;
                self.status_now(now)
            }
            1 => self.track,
            2 => self.sector,
            _ => self.data,
        }
    }
    pub fn status_now(&self, now: u64) -> u8 {
        let mut s = self.status;
        if self.command & 0x80 == 0 || self.command & 0xF0 == 0xD0 {
            // After a seek: where the head is, and the index hole going by.
            s &= !(LOST | DRQ | PROTECTED);
            if self.drive().is_some_and(|d| d.cylinder == 0) {
                s |= LOST;
            }
            if self.protected(now) {
                s |= PROTECTED;
            }
            if self.status & MOTOR != 0 && self.disc().is_some() && now % TURN < 4 * MS {
                s |= DRQ;
            }
        }
        s
    }
    fn write_register(&mut self, v: u8, now: u64) {
        match self.mode >> 1 & 3 {
            0 => self.start(v, now),
            1 => self.track = v,
            2 => self.sector = v,
            _ => self.data = v,
        }
    }
    fn start(&mut self, c: u8, now: u64) {
        if c & 0xF0 == 0xD0 {
            // Stop.
            if self.status & BUSY != 0 {
                self.status &= !BUSY;
            } else {
                self.command = c;
            }
            (self.phase, self.next) = (Phase::Idle, u64::MAX);
            if c & 8 != 0 {
                self.irq = true;
            }
            self.rest(now);
            return;
        }
        if self.status & BUSY != 0 {
            return;
        }
        self.command = c;
        self.irq = false;
        let spinning = self.status & MOTOR != 0;
        self.status = BUSY | MOTOR;
        self.motors();
        self.found = 0;
        self.phase = Phase::Spin;
        // Six turns to get going, unless it's told not to wait.
        self.wait(now, if spinning || c & 8 != 0 { 200 } else if self.disc().is_some() { 6 * TURN } else { TURN });
    }

    /// When something next happens.
    #[inline(always)]
    pub fn due(&self, now: u64) -> bool {
        now >= self.next
    }
    fn rest(&mut self, now: u64) {
        self.phase = Phase::Idle;
        self.motor_off = now + 9 * TURN;
        self.next = self.motor_off;
    }
    fn finish(&mut self, now: u64, flags: u8) {
        self.status = self.status & !BUSY | flags;
        self.irq = true;
        self.rest(now);
    }
    fn step_time(&self) -> u64 {
        [6, 12, 2, 3][self.command as usize & 3] * MS
    }
    fn here(&self) -> Track {
        match (self.disc(), self.drive()) {
            (Some(d), Some(v)) => d.track(v.cylinder as usize, self.side),
            _ => Track { length: 6250, ..Default::default() },
        }
    }
    fn random(&mut self) -> u8 {
        self.noise = self.noise.wrapping_mul(1_103_515_245).wrapping_add(12345);
        (self.noise >> 16) as u8
    }

    pub fn run(&mut self, now: u64, m: &mut impl Memory) {
        self.next = u64::MAX;
        let kind = self.command >> 5;
        match self.phase {
            Phase::Idle => {
                self.status &= !MOTOR;
                self.motors();
            }
            Phase::Spin => match kind {
                0..=3 => {
                    if self.command & 0xF0 == 0 {
                        (self.track, self.data) = (0xFF, 0);
                    }
                    self.phase = Phase::Step;
                    self.step(now);
                }
                4 | 5 | 6 if self.command & 0xF0 != 0xE0 => {
                    if kind == 5 && self.protected(now) {
                        return self.finish(now, PROTECTED);
                    }
                    self.phase = Phase::Find;
                    self.find(now, true);
                }
                _ => self.whole_track(now),
            },
            Phase::Step => self.step(now),
            Phase::Verify => {
                let ok = self.here().sectors.iter().any(|s| s.id[0] == self.track);
                self.finish(now, if ok { 0 } else { MISSING });
            }
            Phase::Find => self.found(now),
            Phase::Data => self.transfer(now, m),
            Phase::End => self.finish(now, MISSING),
        }
    }

    fn step(&mut self, now: u64) {
        let single = self.command & 0xE0 != 0;
        let home = self.command & 0xF0 == 0;
        let inward = match self.command >> 5 {
            0 if home => false,
            0 => {
                if self.track == self.data {
                    return self.arrive(now);
                }
                self.data > self.track
            }
            1 => self.inward,
            2 => true,
            _ => false,
        };
        self.inward = inward;
        if home && self.drive().is_some_and(|d| d.cylinder == 0) {
            self.track = 0;
            return self.arrive(now);
        }
        if single && self.found == 1 {
            return self.arrive(now);
        }
        if home && self.found > 90 {
            return self.finish(now, MISSING);
        }
        if !single && !home || single && self.command & 16 != 0 {
            self.track = if inward { self.track.wrapping_add(1) } else { self.track.wrapping_sub(1) };
        }
        self.found = self.found.saturating_add(1);
        if let Some(n) = self.selected.filter(|n| self.drives[*n].present) {
            let d = &mut self.drives[n];
            d.cylinder = if inward { (d.cylinder + 1).min(85) } else { d.cylinder.saturating_sub(1) };
            d.steps = d.steps.wrapping_add(1);
        }
        self.wait(now, self.step_time());
    }
    fn arrive(&mut self, now: u64) {
        if self.command & 4 == 0 {
            return self.finish(now, 0);
        }
        if self.here().sectors.is_empty() {
            self.phase = Phase::End;
            self.wait(now, if self.disc().is_some() { 5 * TURN } else { TURN / 2 });
        } else {
            self.phase = Phase::Verify;
            self.wait(now, 15 * MS + 600 * BYTE);
        }
    }

    /// Waits for the sector that's wanted to come round.
    fn find(&mut self, now: u64, settle: bool) {
        let t = self.here();
        let from = now + if settle && self.command & 4 != 0 { 15 * MS } else { 0 };
        let turn = t.length as u64;
        let speed = self.speed(&t);
        let at = from / speed % turn;
        let any = self.command & 0xF0 == 0xC0;
        let best = t.sectors.iter().enumerate().filter(|(_, s)| any || s.id[0] == self.track && s.id[2] == self.sector && s.status & MISSING == 0).min_by_key(|(_, s)| (s.at as u64 + turn - at) % turn);
        match best {
            Some((i, s)) => {
                self.found = i as u8;
                self.phase = Phase::Find;
                let away = (s.at as u64 + turn - at) % turn + if any { 6 } else { 44 };
                self.wait(now, from - now + away * speed);
            }
            None => {
                // (It gives up after five turns. With no disc there's nothing to count them by, and it's TOS that
                // gives up, much later: but nobody wants to wait for that.)
                self.phase = Phase::End;
                self.wait(now, if self.disc().is_some() { 5 * TURN } else { TURN / 2 });
            }
        }
    }
    fn speed(&self, t: &Track) -> u64 {
        if t.length > 9000 { BYTE / 2 } else { BYTE }
    }
    fn found(&mut self, now: u64) {
        let t = self.here();
        let Some(s) = t.sectors.get(self.found as usize) else { return self.finish(now, MISSING) };
        self.each = self.speed(&t);
        self.done = 0;
        if self.command & 0xF0 == 0xC0 {
            let c = crc(&[&[0xA1, 0xA1, 0xA1, 0xFE], &s.id[..]].concat());
            self.buffer = [&s.id[..], &c.to_be_bytes()].concat();
            self.sector = s.id[0];
        } else if self.command & 0x20 != 0 {
            self.buffer = vec![0; 128 << (s.id[3] & 3)];
        } else {
            self.buffer = s.data.clone();
            if s.time > 0 && !s.data.is_empty() {
                self.each = s.time as u64 * 8021 / 1000 / s.data.len() as u64;
            }
            let fuzzy = s.fuzzy.clone();
            for (i, m) in fuzzy.iter().enumerate().filter(|(_, m)| **m != 0xFF) {
                let r = self.random();
                self.buffer[i] = self.buffer[i] & m | r & !m;
            }
        }
        self.phase = Phase::Data;
        self.wait(now, self.each * 16);
    }
    fn whole_track(&mut self, now: u64) {
        if self.command & 0xF0 == 0xF0 && self.protected(now) {
            return self.finish(now, PROTECTED);
        }
        let t = self.here();
        self.each = self.speed(&t);
        self.buffer = if self.command & 0xF0 == 0xF0 { vec![0; if self.drive().is_some_and(|d| d.high && self.disc_is_high(d)) { 12500 } else { 6250 }] } else if t.image.is_empty() { layout(&t) } else { t.image.clone() };
        self.done = 0;
        self.phase = Phase::Data;
        // From the index hole.
        self.wait(now, TURN - now % TURN);
    }
    fn disc_is_high(&self, d: &Drive) -> bool {
        d.disc.as_ref().is_some_and(|x| x.high_density())
    }

    /// Sixteen bytes, which is what the DMA chip moves at once.
    fn transfer(&mut self, now: u64, m: &mut impl Memory) {
        let writes = self.command & 0xF0 == 0xF0 || self.command & 0xE0 == 0xA0;
        let n = 16.min(self.buffer.len() - self.done);
        let on = self.mode & 0xC0 == 0x80;
        if writes {
            for i in 0..n {
                self.buffer[self.done + i] = if on && self.count > 0 { m.get(self.address + i as u32) } else { 0 };
            }
            if on && self.count > 0 {
                self.advance(n);
            }
        } else if on {
            self.fifo.extend(&self.buffer[self.done..self.done + n]);
            while self.fifo.len() >= 16 {
                let b: Vec<u8> = self.fifo.drain(..16).collect();
                if self.count > 0 {
                    m.put(self.address, &b);
                    self.advance(16);
                } else {
                    self.error = true;
                }
            }
        }
        self.done += n;
        if self.done < self.buffer.len() {
            return self.wait(now, self.each * 16.min(self.buffer.len() - self.done) as u64);
        }
        self.complete(now);
    }
    /// The count's of sectors, so it goes down every 512 bytes.
    fn advance(&mut self, n: usize) {
        let was = self.moved;
        self.address = self.address.wrapping_add(n as u32) & 0xFF_FFFF;
        self.moved = (was + n as u16) % 512;
        if self.moved < was || n >= 512 {
            self.count -= 1;
        }
    }
    fn complete(&mut self, now: u64) {
        let Some((n, cylinder)) = self.selected.map(|n| (n, self.drives[n].cylinder as usize)) else { return self.finish(now, MISSING) };
        let side = self.side;
        match self.command >> 4 {
            8..=11 => {
                let write = self.command & 0x20 != 0;
                let t = self.here();
                let Some(s) = t.sectors.get(self.found as usize) else { return self.finish(now, MISSING) };
                let status = if write { 0 } else { s.status };
                if write {
                    let number = s.id[2] as usize;
                    if let Some(d) = &mut self.drives[n].disc {
                        Arc::make_mut(d).write(cylinder, side, number, &self.buffer);
                    }
                }
                if status & CRC != 0 {
                    return self.finish(now, status);
                }
                self.status |= status & DELETED;
                if self.command & 16 != 0 {
                    // And the next, until there isn't one.
                    self.sector = self.sector.wrapping_add(1);
                    return self.find(now, false);
                }
                self.finish(now, 0);
            }
            15 => {
                let s = written(&self.buffer);
                if let Some(d) = &mut self.drives[n].disc {
                    Arc::make_mut(d).format(cylinder, side, &s);
                }
                self.finish(now, 0);
            }
            _ => self.finish(now, 0),
        }
    }

    // MARK: The DMA chip

    pub fn read(&mut self, r: u32, now: u64) -> u16 {
        match r & 0xE {
            4 => {
                if self.mode & 0x10 != 0 {
                    self.count
                } else if self.mode & 8 != 0 {
                    self.acsi_irq = false;
                    self.acsi_status as u16
                } else {
                    0xFF00 | self.read_register(now) as u16
                }
            }
            6 => !self.error as u16 | ((self.count != 0) as u16) << 1 | (self.status & DRQ != 0 && self.command & 0x80 != 0) as u16 * 4,
            8 => 0xFF00 | (self.address >> 16 & 0xFF) as u16,
            0xA => 0xFF00 | (self.address >> 8 & 0xFF) as u16,
            0xC => 0xFF00 | (self.address & 0xFF) as u16,
            _ => 0xFFFF,
        }
    }
    pub fn write(&mut self, r: u32, v: u16, now: u64, m: &mut impl Memory) {
        match r & 0xE {
            4 => {
                if self.mode & 0x10 != 0 {
                    self.count = v & 0xFF;
                    self.moved = 0;
                } else if self.mode & 8 != 0 {
                    self.acsi(v as u8, m);
                } else {
                    self.write_register(v as u8, now);
                }
            }
            6 => {
                // Changing its direction empties it.
                if (self.mode ^ v) & 0x100 != 0 {
                    self.fifo.clear();
                    (self.count, self.moved, self.error) = (0, 0, false);
                }
                self.mode = v;
            }
            8 => self.address = self.address & 0xFFFF | (v as u32 & 0x3F) << 16,
            0xA => self.address = self.address & 0xFF_00FF | (v as u32 & 0xFF) << 8,
            0xC => self.address = self.address & 0xFF_FF00 | v as u32 & 0xFE,
            _ => {}
        }
    }

    // MARK: Hard discs

    /// A byte of a command, for whichever disc its top three bits say.
    fn acsi(&mut self, v: u8, m: &mut impl Memory) {
        if self.mode & 2 == 0 {
            self.packet.clear();
        }
        self.packet.push(v);
        let unit = (self.packet[0] >> 5) as usize;
        if unit >= self.hard.len() {
            // Nobody answers.
            return;
        }
        self.acsi_irq = true;
        // ICD's way of saying a longer SCSI command's coming.
        let long = self.packet[0] & 0x1F == 0x1F;
        let p = &self.packet[long as usize..];
        let need = match p.first() { None => 6, Some(c) if !long => { let _ = c; 6 } Some(c) => match c >> 5 { 0 => 6, 1 | 2 => 10, 5 => 12, 4 => 16, _ => 6 } };
        if p.len() < need {
            return;
        }
        let p = p.to_vec();
        self.packet.clear();
        self.activity = self.activity.wrapping_add(1);
        self.acsi_status = match self.obey(unit, &p, m) {
            Ok(()) => 0,
            Err(e) => {
                self.sense = e;
                2
            }
        };
    }
    fn obey(&mut self, unit: usize, p: &[u8], m: &mut impl Memory) -> Result<(), u8> {
        let op = p[0] & if p.len() == 6 { 0x1F } else { 0xFF };
        let lun = if p.len() == 6 { p[1] >> 5 } else { 0 };
        let blocks = self.hard[unit].blocks();
        let long = |i: usize| p[i..i + 4].iter().fold(0u64, |v, b| v << 8 | *b as u64);
        let reply = |s: &mut Fdc, m: &mut dyn FnMut(u32, &[u8]), d: &[u8], most: usize| {
            m(s.address, &d[..d.len().min(most)]);
            s.address += d.len().min(most) as u32;
            s.count = 0;
        };
        let sense = std::mem::take(&mut self.sense);
        if lun != 0 && op != 0x12 && op != 3 {
            return Err(0x25);
        }
        match op {
            // Ready, format, seek and the like.
            0 | 4 | 0xB | 0x15 | 0x1B | 0x35 => Ok(()),
            3 => {
                let n = if p[4] == 0 { 4 } else { p[4] as usize };
                let mut d = vec![0x70, 0, if sense == 0 { 0 } else { 5 }, 0, 0, 0, 0, 10, 0, 0, 0, 0, sense, 0, 0, 0];
                if n <= 4 {
                    d = vec![sense, 0, 0, 0];
                }
                reply(self, &mut |a, b| m.put(a, b), &d, n);
                Ok(())
            }
            8 | 0x0A | 0x28 | 0x2A => {
                let (from, n) = if p.len() == 6 { (((p[1] & 31) as u64) << 16 | (p[2] as u64) << 8 | p[3] as u64, if p[4] == 0 { 256 } else { p[4] as u64 }) } else { (long(2), (p[7] as u64) << 8 | p[8] as u64) };
                if from + n > blocks {
                    return Err(0x21);
                }
                let mut b = [0; 512];
                for i in from..from + n {
                    if op & 2 != 0 {
                        for (k, b) in b.iter_mut().enumerate() {
                            *b = m.get(self.address + k as u32);
                        }
                        self.hard[unit].write(i, &b);
                    } else {
                        self.hard[unit].read(i, &mut b);
                        self.hard[unit].reads += 1;
                        m.put(self.address, &b);
                    }
                    self.address += 512;
                }
                self.count = 0;
                Ok(())
            }
            0x12 => {
                let mut d = vec![if lun == 0 { 0 } else { 0x7F }, 0, 1, 0, 31, 0, 0, 0];
                d.extend(b"MacST   Hard disc       1.0 ");
                d.resize(36, 0);
                reply(self, &mut |a, b| m.put(a, b), &d, p[4] as usize);
                Ok(())
            }
            0x1A => {
                let n = blocks.min(0xFF_FFFF) as u32;
                let d = [&[11, 0, 0, 8, 0][..], &n.to_be_bytes()[1..], &[0, 0, 2, 0]].concat();
                reply(self, &mut |a, b| m.put(a, b), &d, p[4] as usize);
                Ok(())
            }
            0x25 => {
                let d = [((blocks - 1) as u32).to_be_bytes(), 512u32.to_be_bytes()].concat();
                reply(self, &mut |a, b| m.put(a, b), &d, 8);
                Ok(())
            }
            _ => Err(0x20),
        }
    }
}

fn crc(b: &[u8]) -> u16 {
    b.iter().fold(0xFFFF, |c, b| (0..8).fold(c ^ (*b as u16) << 8, |c: u16, _| if c & 0x8000 != 0 { c << 1 ^ 0x1021 } else { c << 1 }))
}

/// A track's bytes, as Read Track sees them.
fn layout(t: &Track) -> Vec<u8> {
    let mut out: Vec<u8> = vec![];
    for s in &t.sectors {
        out.resize((s.at as usize).max(out.len()), 0x4E);
        let head = [&[0xA1, 0xA1, 0xA1, 0xFE], &s.id[..]].concat();
        let body = [&[0xA1, 0xA1, 0xA1, 0xFB], &s.data[..]].concat();
        out.extend([0; 12]);
        out.extend(&head);
        out.extend(crc(&head).to_be_bytes());
        out.extend([0x4E; 22]);
        out.extend([0; 12]);
        out.extend(&body);
        out.extend(crc(&body).to_be_bytes());
    }
    out.resize(t.length as usize, 0x4E);
    out
}
/// The sectors in what Write Track's given, where F5 is a sync mark and F7 the sum.
fn written(b: &[u8]) -> Vec<Odd> {
    let mut out: Vec<Odd> = vec![];
    let mut i = 0;
    while i + 4 < b.len() {
        if b[i] == 0xF5 && b[i + 1] == 0xFE && i + 6 <= b.len() {
            out.push(Odd { id: b[i + 2..i + 6].try_into().unwrap(), ..Default::default() });
            i += 6;
        } else if b[i] == 0xF5 && matches!(b[i + 1], 0xFB | 0xF8) {
            if let Some(o) = out.last_mut() {
                let n = 128 << (o.id[3] & 3);
                o.data = b[i + 2..].iter().take(n).copied().collect();
                i += n;
            }
            i += 2;
        } else {
            i += 1;
        }
    }
    out
}

impl Sync for Fdc {
    fn sync(&mut self, s: &mut State) {
        self.drives.sync(s);
        let mut sel = self.selected.map_or(9u8, |n| n as u8);
        sel.sync(s);
        self.selected = (sel < 2).then_some(sel as usize);
        self.side.sync(s);
        self.status.sync(s);
        self.track.sync(s);
        self.sector.sync(s);
        self.data.sync(s);
        self.command.sync(s);
        let mut p = self.phase as u8;
        p.sync(s);
        self.phase = PHASES[p as usize % 7];
        self.inward.sync(s);
        self.irq.sync(s);
        self.next.sync(s);
        self.motor_off.sync(s);
        s.vec(&mut self.buffer, 1 << 16);
        self.done.sync(s);
        self.done = self.done.min(self.buffer.len());
        self.each.sync(s);
        self.found.sync(s);
        self.mode.sync(s);
        self.address.sync(s);
        self.count.sync(s);
        self.moved.sync(s);
        s.vec(&mut self.fifo, 64);
        self.error.sync(s);
        s.vec(&mut self.packet, 64);
        self.acsi_status.sync(s);
        self.acsi_irq.sync(s);
        self.sense.sync(s);
        self.activity.sync(s);
        self.noise.sync(s);
    }
}
