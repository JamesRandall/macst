//! Everything the processor's plugged into: memory, the chips and what's
//! around them. It goes four clocks at a time (`tick`), and the processor's
//! accesses fall in with that, as the ST's do.

use crate::blitter::Blitter;
use crate::cpu;
use crate::fdc::{Fdc, Memory};
use crate::ikbd::Ikbd;
use crate::mfp::{self, Mfp};
use crate::sound::Sound;
use crate::state::{State, Sync};
use crate::video::Video;
use std::sync::Arc;

/// Memory that knows which of its pages have been written to since last asked.
#[derive(Clone, Default)]
pub struct Ram {
    pub data: Vec<u8>,
    pub dirty: Vec<bool>,
}
pub const PAGE: usize = 4096;

impl Ram {
    pub fn new(size: usize) -> Ram {
        Ram { data: vec![0; size], dirty: vec![true; size.div_ceil(PAGE)] }
    }
    #[inline(always)]
    pub fn r8(&self, a: usize) -> u8 {
        self.data[a]
    }
    #[inline(always)]
    pub fn r16(&self, a: usize) -> u16 {
        u16::from_be_bytes(self.data[a..a + 2].try_into().unwrap())
    }
    #[inline(always)]
    pub fn w8(&mut self, a: usize, v: u8) {
        self.data[a] = v;
        self.dirty[a / PAGE] = true;
    }
    #[inline(always)]
    pub fn w16(&mut self, a: usize, v: u16) {
        self.data[a..a + 2].copy_from_slice(&v.to_be_bytes());
        self.dirty[a / PAGE] = true;
    }
    pub fn len(&self) -> usize {
        self.data.len()
    }
    pub fn is_empty(&self) -> bool {
        self.data.is_empty()
    }
}
impl Memory for Ram {
    fn get(&self, a: u32) -> u8 {
        self.data.get(a as usize).copied().unwrap_or(0xFF)
    }
    fn put(&mut self, a: u32, b: &[u8]) {
        for (i, v) in b.iter().enumerate() {
            let a = a as usize + i;
            if a >= 8 && a < self.data.len() {
                self.w8(a, *v);
            }
        }
    }
}

/// What's at an address.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Region {
    Nothing,
    Ram,
    /// Where there could be memory, but isn't.
    Empty,
    Rom,
    Cartridge,
    Io,
}

/// Someone wants to know about these addresses.
#[derive(Clone, Copy, PartialEq, Debug)]
pub struct Watch {
    pub from: u32,
    pub length: u32,
    pub kinds: u8,
}
pub const WATCH_READ: u8 = 1;
pub const WATCH_WRITE: u8 = 2;
#[derive(Clone, Copy, Debug, Default)]
pub struct Access {
    pub address: u32,
    pub value: u32,
    pub size: u8,
    pub write: bool,
    /// The blitter did it.
    pub blitter: bool,
}

/// The Mega ST's clock, which keeps the time in halves of bytes.
#[derive(Clone, Default)]
pub struct Clock {
    pub epoch: i64,
    bank: u8,
    alarm: [u8; 16],
}
crate::sync_fields!(Clock { epoch, bank, alarm });
impl Clock {
    fn read(&self, r: usize, now: i64) -> u8 {
        if r == 13 {
            return self.bank;
        }
        if self.bank & 1 != 0 {
            return if r == 10 { 1 } else { self.alarm[r] };
        }
        let [y, m, d, h, n, s] = crate::fs::when(now);
        let y = (y - 1980).rem_euclid(100);
        [s % 10, s / 10, n % 10, n / 10, h % 10, h / 10, (now.div_euclid(86400) + 4).rem_euclid(7), d % 10, d / 10, m % 10, m / 10, y % 10, y / 10].get(r).map_or(0, |v| *v as u8)
    }
    fn write(&mut self, r: usize, v: u8) {
        if r == 13 {
            self.bank = v & 15;
        } else if self.bank & 1 != 0 {
            self.alarm[r] = v & 15;
        }
    }
}

pub const HZ: u64 = 8_021_248;

pub struct Board {
    /// The processor's clocks, at the ST's own speed, since it was switched on.
    pub now: u64,
    ticked: u64,
    pub video: Video,
    pub mfp: Mfp,
    pub sound: Sound,
    pub blitter: Blitter,
    pub fdc: Fdc,
    pub ikbd: Ikbd,
    pub has_blitter: bool,
    pub clock: Option<Clock>,

    pub ram: Ram,
    pub rom: Arc<Vec<u8>>,
    pub rom_at: u32,
    /// How the MMU's been told the memory's arranged.
    pub memory_config: u8,
    banks: [usize; 2],
    /// It's been told the truth, so addresses are what they seem.
    plain: bool,

    hbl: bool,
    vbl: bool,
    enable: bool,
    /// The Mega STE's speed and cache register, if it has one.
    pub speed: Option<u8>,
    /// Our clocks for each of the processor's, times 65536; and what's left over.
    ratio: u64,
    fraction: u64,
    full: u64,
    quick: bool,

    pub printer_on: bool,
    pub printed: Vec<u8>,
    pub printed_total: u64,
    busy_until: u64,
    pub power: bool,

    pub reset_line: bool,
    pub bus_error: bool,
    /// The instruction that's running, for what notes who did things.
    pub pc: u32,
    pub watches: Vec<Watch>,
    pub watch_any: bool,
    pub hit: Option<Access>,
}

const SIZES: [usize; 4] = [128 << 10, 512 << 10, 2048 << 10, 2048 << 10];

impl Board {
    pub fn new(kilobytes: usize, rom: Arc<Vec<u8>>, rom_at: u32) -> Board {
        let k = 1 << 10;
        let banks = match kilobytes {
            0..=256 => [128 * k, 128 * k],
            257..=512 => [512 * k, 0],
            513..=1024 => [512 * k, 512 * k],
            1025..=2048 => [2048 * k, 0],
            2049..=2560 => [512 * k, 2048 * k],
            _ => [2048 * k, 2048 * k],
        };
        Board {
            now: 0, ticked: 0, video: Video::default(), mfp: Mfp::default(), sound: Sound::default(), blitter: Blitter::default(), fdc: Fdc::default(), ikbd: Ikbd::default(), has_blitter: false, clock: None, ram: Ram::new(banks[0] + banks[1]), rom, rom_at, memory_config: 0, banks,
            plain: false, hbl: false, vbl: false, enable: false, speed: None, ratio: 65536, fraction: 0, full: 65536, quick: false, printer_on: true, printed: vec![], printed_total: 0, busy_until: 0, power: true, reset_line: false, bus_error: false, pc: 0, watches: vec![], watch_any: false, hit: None,
        }
    }
    pub fn set_speed(&mut self, mhz: f64) {
        self.full = if (mhz - 8.0).abs() < 0.1 { 65536 } else { (HZ as f64 / (mhz * 1e6) * 65536.0) as u64 }.max(1);
        self.regulate();
    }
    fn regulate(&mut self) {
        self.ratio = if self.speed.is_some_and(|s| s & 2 == 0) { 65536 } else { self.full };
        self.quick = self.ratio < 60000;
    }

    /// What the RESET line does.
    pub fn reset_chips(&mut self) {
        self.video.reset();
        self.mfp.reset();
        self.sound.run_to(self.now);
        self.sound.reset();
        self.fdc.reset();
        self.fdc.select(0xFF);
        self.ikbd.reset();
        self.blitter = Blitter { blits: self.blitter.blits, words: self.blitter.words, ..Default::default() };
        (self.hbl, self.vbl) = (false, false);
        if let Some(s) = &mut self.speed {
            *s = 3;
        }
        self.regulate();
        self.pins();
    }
    fn pins(&mut self) {
        // (The other end of the serial line's always there, and nobody's ringing.)
        self.mfp.pins = self.mfp.pins & !0x06 | 0x40;
        self.monitor_pin();
    }
    fn monitor_pin(&mut self) {
        let playing = self.sound.dma.ste && self.sound.dma.playing();
        self.mfp.pin(7, self.video.mono == playing);
    }

    // MARK: Time

    /// So many of the processor's clocks.
    #[inline(always)]
    pub fn pass(&mut self, clocks: u32) {
        if self.ratio == 65536 {
            self.advance(clocks as u64);
        } else {
            self.fraction += clocks as u64 * self.ratio;
            let n = self.fraction >> 16;
            self.fraction &= 0xFFFF;
            self.advance(n);
        }
    }
    #[inline(always)]
    fn advance(&mut self, n: u64) {
        self.now += n;
        while self.ticked + 4 <= self.now {
            self.tick();
        }
    }
    fn tick(&mut self) {
        self.ticked += 4;
        let t = self.ticked;
        let ram = &self.ram;
        let s = self.video.tick(|a| if (a as usize) < ram.data.len() { ram.r16(a as usize) } else { 0 });
        if s.hbl {
            self.hbl = true;
            self.vbl |= s.vbl;
            self.sound.run_to(t);
        }
        if s.enable != self.enable {
            self.enable = s.enable;
            if s.enable == (self.mfp.edge & 8 != 0) {
                self.mfp.event(1);
            }
        }
        self.mfp.tick(t);
        self.ikbd.tick(t);
        if self.fdc.due(t) {
            self.fdc.run(t, &mut self.ram);
        }
        while self.sound.dma.due(t) {
            self.sound.run_to(t);
            let (ram, dma) = (&self.ram, &mut self.sound.dma);
            if dma.play(|a| ram.get(a)) {
                self.mfp.event(0);
                // (The line goes for a moment, even if it's going round again.)
                self.mfp.pin(7, !self.video.mono);
                self.monitor_pin();
            }
        }
        self.mfp.pin(4, !self.ikbd.irq(t));
        self.mfp.pin(5, !(self.fdc.irq || self.fdc.acsi_irq));
        self.mfp.pin(0, !self.printer_on || t < self.busy_until);
    }

    /// The blitter has the bus: all of it until it's done, or turn and turn about.
    fn blit(&mut self) {
        if !self.blitter.hog() && self.blitter.turn > 64 {
            // The processor's go.
            self.blitter.turn -= 1;
            if self.blitter.turn == 64 {
                self.blitter.turn = 64;
            }
            return;
        }
        let mut b = std::mem::take(&mut self.blitter);
        let mut used = 0;
        while b.busy() && (b.hog() || used < 64) {
            used += b.step(|a, w| {
                self.advance(4);
                match w {
                    None => self.blitter_read(a),
                    Some(v) => {
                        self.blitter_write(a, v);
                        0
                    }
                }
            });
        }
        b.turn = 128;
        self.blitter = b;
        if !self.blitter.busy() {
            self.mfp.request(mfp::BLITTER);
        }
    }
    fn blitter_read(&mut self, a: u32) -> u16 {
        match self.region(a) {
            Region::Io => self.io_read16(a),
            _ => self.peek16(a),
        }
    }
    fn blitter_write(&mut self, a: u32, v: u16) {
        match self.region(a) {
            Region::Ram => self.ram.w16(a as usize, v),
            Region::Io if self.exists(a) => self.io_write(a, v, 0xFFFF),
            _ => {}
        }
        if self.watch_any {
            self.watched(a, 2, true, v as u32, true);
        }
    }

    // MARK: Memory

    pub fn region(&self, a: u32) -> Region {
        let a = a & 0xFF_FFFF;
        match a {
            0..=7 => Region::Rom,
            _ if (a as usize) < self.ram.len() => Region::Ram,
            0..=0x3F_FFFF => Region::Empty,
            _ if a.wrapping_sub(self.rom_at) < self.rom.len() as u32 => Region::Rom,
            0xFA_0000..=0xFB_FFFF => Region::Cartridge,
            0xFF_8000..=0xFF_FFFF => Region::Io,
            _ => Region::Nothing,
        }
    }
    pub fn is_memory(&self, a: u32) -> bool {
        matches!(self.region(a), Region::Ram | Region::Rom)
    }
    #[inline(always)]
    fn rom16(&self, a: u32) -> u16 {
        let i = if a < 8 { a } else { a - self.rom_at } as usize;
        self.rom.get(i..i + 2).map_or(0xFFFF, |b| u16::from_be_bytes([b[0], b[1]]))
    }
    /// Where in memory an address leads, if the MMU's been told something that isn't so: its rows and
    /// columns are split for the size it was told, and the chips take as much of each as they have lines for.
    fn translate(&self, a: u32) -> Option<usize> {
        let a = a as usize;
        let told = [SIZES[self.memory_config as usize >> 2 & 3], SIZES[self.memory_config as usize & 3]];
        let (bank, offset) = if a < told[0] { (0, a) } else if a < told[0] + told[1] { (1, a - told[0]) } else { return None };
        let real = self.banks[bank];
        if real == 0 {
            return None;
        }
        let lines = |size: usize| (size.trailing_zeros() - 1) / 2;
        let (n, m) = (lines(told[bank]), lines(real));
        let part = |shift: u32| offset >> shift & ((1 << n) - 1) & ((1 << m) - 1);
        let at = (part(1 + n) << m | part(1)) << 1 | a & 1;
        Some(if bank == 0 { at } else { self.banks[0] + at })
    }
    fn set_memory(&mut self, v: u8) {
        self.memory_config = v & 15;
        let told = [SIZES[v as usize >> 2 & 3], SIZES[v as usize & 3]];
        self.plain = told[0] == self.banks[0] && (told[1] == self.banks[1] || self.banks[1] == 0);
    }

    #[inline(always)]
    fn align(&mut self) {
        let w = self.now & 3;
        if w != 0 {
            self.advance(4 - w);
        }
    }
    /// A word or byte, taking as long as it does.
    #[inline(always)]
    fn get(&mut self, a: u32, size: u32) -> u32 {
        if self.blitter.busy() {
            self.blit();
        }
        let a = a & 0xFF_FFFF;
        if self.quick {
            self.pass(4);
        } else {
            self.align();
            self.advance(4);
        }
        if self.plain && a >= 8 && (a as usize) + 1 < self.ram.len() {
            return if size == 2 { self.ram.r16(a as usize) as u32 } else { self.ram.r8(a as usize) as u32 };
        }
        self.get_other(a, size)
    }
    fn get_other(&mut self, a: u32, size: u32) -> u32 {
        let byte = |w: u16| if size == 2 { w as u32 } else if a & 1 == 0 { (w >> 8) as u32 } else { (w & 0xFF) as u32 };
        match self.region(a) {
            Region::Rom => byte(self.rom16(a & !1)),
            Region::Ram | Region::Empty => byte(self.translate(a & !1).map_or(0xFFFF, |i| self.ram.r16(i))),
            Region::Cartridge => byte(0xFFFF),
            Region::Io if self.exists(a) => {
                if self.quick {
                    self.align();
                    self.advance(4);
                }
                if size == 2 { self.io_read16(a) as u32 } else { self.io_read8(a) as u32 }
            }
            _ => {
                self.bus_error = true;
                0xFFFF
            }
        }
    }
    #[inline(always)]
    fn put(&mut self, a: u32, size: u32, v: u32) {
        if self.blitter.busy() {
            self.blit();
        }
        let a = a & 0xFF_FFFF;
        if self.quick {
            self.pass(4);
        } else {
            self.align();
            self.advance(4);
        }
        if self.plain && a >= 8 && (a as usize) + 1 < self.ram.len() {
            return if size == 2 { self.ram.w16(a as usize, v as u16) } else { self.ram.w8(a as usize, v as u8) };
        }
        self.put_other(a, size, v)
    }
    fn put_other(&mut self, a: u32, size: u32, v: u32) {
        match self.region(a) {
            Region::Ram | Region::Empty => {
                if let Some(i) = self.translate(a) {
                    if size == 2 { self.ram.w16(i, v as u16) } else { self.ram.w8(i, v as u8) }
                }
            }
            Region::Io if self.exists(a) => {
                if self.quick {
                    self.align();
                    self.advance(4);
                }
                // (A byte goes out on both halves of the bus.)
                let mask = if size == 2 { 0xFFFF } else if a & 1 == 0 { 0xFF00 } else { 0xFF };
                let v = if size == 2 { v as u16 } else { v as u8 as u16 * 0x101 };
                self.io_write(a & !1, v, mask);
            }
            _ => self.bus_error = true,
        }
    }
    fn watched(&mut self, a: u32, size: u8, write: bool, value: u32, blitter: bool) {
        let a = a & 0xFF_FFFF;
        let kind = if write { WATCH_WRITE } else { WATCH_READ };
        if self.hit.is_none() && self.watches.iter().any(|w| w.kinds & kind != 0 && a < w.from.saturating_add(w.length) && w.from < a + size as u32) {
            self.hit = Some(Access { address: a, value, size, write, blitter });
        }
    }

    // MARK: Hardware

    /// Whether anything answers there: if not, it's a bus error.
    fn exists(&self, a: u32) -> bool {
        let ste = self.video.ste;
        match a & 0xFFFF {
            0x8000..=0x800F | 0x8200..=0x820F | 0x8240..=0x827F | 0x8604..=0x860F | 0x8800..=0x88FF | 0xFA00..=0xFA3F | 0xFC00..=0xFC07 => true,
            0x8900..=0x893F | 0x9200..=0x9223 => ste,
            0x8A00..=0x8A3F => self.has_blitter,
            0x8E20..=0x8E21 => self.speed.is_some(),
            0xFC20..=0xFC3F => self.clock.is_some(),
            _ => false,
        }
    }
    fn wall(&self) -> i64 {
        self.clock.as_ref().map_or(0, |c| c.epoch) + (self.now / HZ) as i64
    }
    /// What a register would read as, without anything happening because of it.
    pub fn io_peek(&self, a: u32) -> u8 {
        let r = a & 0xFFFF;
        let odd = a & 1 != 0;
        let half = |w: u16| if odd { w as u8 } else { (w >> 8) as u8 };
        let v = &self.video;
        match r {
            0x8001 => self.memory_config,
            0x8201 => (v.base >> 16) as u8,
            0x8203 => (v.base >> 8) as u8,
            0x820D if v.ste => v.base as u8,
            0x8205 => (v.counter >> 16) as u8,
            0x8207 => (v.counter >> 8) as u8,
            0x8209 => v.counter as u8,
            0x820A => v.sync | 0xFC,
            0x820F if v.ste => v.line_offset,
            0x8240..=0x825F => half(v.palette[(r as usize - 0x8240) / 2]),
            0x8260 => v.resolution | if v.ste { 0 } else { 0xFC },
            0x8265 if v.ste => v.hscroll,
            0x8264 if v.ste => 0,
            0x8609 => (self.fdc.address >> 16) as u8,
            0x860B => (self.fdc.address >> 8) as u8,
            0x860D => self.fdc.address as u8,
            0x8607 => 1 | ((self.fdc.count != 0) as u8) << 1,
            0x8605 => self.fdc.status_now(self.now),
            0x8800..=0x88FF => if r & 3 == 0 { self.sound.read() } else { 0xFF },
            0x8900..=0x893F => half(self.sound_read(r & !1)),
            0x8A00..=0x8A3F => half(self.blitter.read(r)),
            0x8E21 => self.speed.unwrap_or(0xFF),
            // The STE's extra joystick ports, with nothing in them.
            0x9200..=0x9223 => 0xFF,
            0xFA00..=0xFA3F if odd => self.mfp.peek(((r - 0xFA00) / 2) as u8, self.now),
            0xFC00..=0xFC07 if !odd => self.ikbd.peek(r, self.now),
            0xFC20..=0xFC3F if odd => self.clock.as_ref().map_or(0xFF, |c| 0xF0 | c.read((r as usize - 0xFC20) / 2, self.wall())),
            _ => 0xFF,
        }
    }
    fn sound_read(&self, r: u32) -> u16 {
        let d = &self.sound.dma;
        let part = |v: u32, r: u32| (v >> [16, 8, 0][(r / 2) as usize] & 0xFF) as u16;
        match r {
            0x8900 => d.control as u16,
            0x8902..=0x8906 => part(d.start, r - 0x8902),
            0x8908..=0x890C => part(d.counter, r - 0x8908),
            0x890E..=0x8912 => part(d.end, r - 0x890E),
            0x8920 => d.mode as u16,
            0x8922 => d.wire_data_now(self.now),
            0x8924 => d.wire_mask_now(self.now),
            _ => 0,
        }
    }
    fn io_read8(&mut self, a: u32) -> u8 {
        let r = a & 0xFFFF;
        match r {
            0x8604..=0x8607 => {
                let w = self.fdc.read(r & 0xE, self.now);
                if a & 1 != 0 { w as u8 } else { (w >> 8) as u8 }
            }
            0xFA00..=0xFA3F if a & 1 != 0 => self.mfp.read(((r - 0xFA00) / 2) as u8, self.now),
            0xFC00..=0xFC07 if a & 1 == 0 => {
                // (These are slow, and keep their own time.)
                self.advance(6);
                self.ikbd.read(r, self.now)
            }
            _ => self.io_peek(a),
        }
    }
    fn io_read16(&mut self, a: u32) -> u16 {
        match a & 0xFFFE {
            r @ (0x8604 | 0x8606) => self.fdc.read(r & 0xE, self.now),
            _ => (self.io_read8(a) as u16) << 8 | self.io_read8(a | 1) as u16,
        }
    }
    /// A word, or half of one, by `mask`.
    pub fn io_write(&mut self, a: u32, v: u16, mask: u16) {
        let r = a & 0xFFFE;
        let (high, low) = (mask & 0xFF00 != 0, mask & 0xFF != 0);
        let (h, l) = ((v >> 8) as u8, v as u8);
        let (now, pc) = (self.now, self.pc);
        let ste = self.video.ste;
        if matches!(r, 0x8200..=0x820F | 0x8240..=0x8265) {
            self.video.note(0xFF_0000 | r | !high as u32, if mask == 0xFFFF { v } else { l as u16 }, pc);
        }
        let set = |x: &mut u32, shift: u32| *x = *x & !(0xFF << shift) | (l as u32) << shift;
        match r {
            0x8000 if low => self.set_memory(l),
            // (Its low byte's cleared, so that what doesn't know of it needn't.)
            0x8200 if low => {
                set(&mut self.video.base, 16);
                self.video.base &= 0x3F_FF00;
            }
            0x8202 if low => {
                set(&mut self.video.base, 8);
                self.video.base &= 0x3F_FF00;
            }
            0x820C if low && ste => set(&mut self.video.base, 0),
            0x8204 if low && ste => set(&mut self.video.counter, 16),
            0x8206 if low && ste => set(&mut self.video.counter, 8),
            0x8208 if low && ste => self.video.counter = self.video.counter & !0xFF | (l & 0xFE) as u32,
            0x820A if high => self.video.sync = h & 3,
            0x820E if low && ste => self.video.line_offset = l,
            0x8240..=0x825E => self.video.set_colour((r as usize - 0x8240) / 2, v),
            0x8260 if high => self.video.resolution = h & 3,
            0x8264 if ste => self.video.hscroll = if low { l } else { h } & 15,
            0x8604..=0x860C => self.fdc.write(r & 0xE, v, now, &mut self.ram),
            0x8800..=0x88FE if high => {
                if r & 2 == 0 {
                    self.sound.selected = h;
                } else {
                    self.psg_write(h);
                }
            }
            0x8900..=0x893E => self.sound_write(r, v, low),
            0x8A00..=0x8A3E => {
                self.blitter.write(r, v, mask);
            }
            0x8E20 if low => {
                if let Some(s) = &mut self.speed {
                    *s = l;
                    self.regulate();
                }
            }
            0xFA00..=0xFA3E if low => self.mfp.write(((r - 0xFA00) / 2) as u8, l, now),
            0xFC00..=0xFC06 if high => {
                self.advance(6);
                self.ikbd.write(r, h, now);
            }
            0xFC20..=0xFC3E if low => {
                if let Some(c) = &mut self.clock {
                    c.write((r as usize - 0xFC20) / 2, l);
                }
            }
            _ => {}
        }
    }
    fn psg_write(&mut self, v: u8) {
        let was = self.sound.registers[14];
        self.sound.write(v, self.now);
        if self.sound.selected == 14 {
            self.fdc.select(v);
            // The printer takes what's on port B when its strobe goes low.
            if self.printer_on && was & 0x20 != 0 && v & 0x20 == 0 {
                self.printed.push(self.sound.registers[15]);
                self.printed_total += 1;
                if self.printed.len() > 16 << 20 {
                    self.printed.drain(..8 << 20);
                }
                self.busy_until = self.now + 800;
            }
        }
    }
    fn sound_write(&mut self, r: u32, v: u16, low: bool) {
        self.sound.run_to(self.now);
        let d = &mut self.sound.dma;
        let l = v as u32 & 0xFF;
        let set = |x: &mut u32, r: u32| {
            let shift = [16, 8, 0][(r / 2) as usize];
            *x = (*x & !(0xFF << shift) | l << shift) & 0x3F_FFFE;
        };
        match r {
            0x8900 if low => {
                d.set_control(l as u8, self.now);
                self.monitor_pin();
            }
            0x8902..=0x8906 if low => set(&mut d.start, r - 0x8902),
            0x890E..=0x8912 if low => set(&mut d.end, r - 0x890E),
            0x8920 if low => d.mode = l as u8 & 0x8F,
            0x8922 => {
                d.wire_data = v;
                d.send(self.now);
            }
            0x8924 => d.wire_mask = v,
            _ => {}
        }
    }

    // MARK: For debuggers

    pub fn peek8(&self, a: u32) -> u8 {
        let a = a & 0xFF_FFFF;
        match self.region(a) {
            Region::Ram => self.ram.r8(a as usize),
            Region::Rom => {
                let w = self.rom16(a & !1);
                if a & 1 == 0 { (w >> 8) as u8 } else { w as u8 }
            }
            Region::Io if self.exists(a) => self.io_peek(a),
            _ => 0xFF,
        }
    }
    pub fn peek16(&self, a: u32) -> u16 {
        (self.peek8(a) as u16) << 8 | self.peek8(a.wrapping_add(1)) as u16
    }
    pub fn peek32(&self, a: u32) -> u32 {
        (self.peek16(a) as u32) << 16 | self.peek16(a.wrapping_add(2)) as u32
    }
    pub fn poke8(&mut self, a: u32, v: u8) {
        if self.region(a) == Region::Ram {
            self.ram.w8((a & 0xFF_FFFF) as usize, v);
        }
    }
    pub fn poke_io(&mut self, a: u32, b: &[u8]) {
        let mut a = a & 0xFF_FFFF;
        let mut b = b;
        while !b.is_empty() {
            if !self.exists(a) {
                return;
            }
            if a & 1 == 0 && b.len() > 1 {
                self.io_write(a, u16::from_be_bytes([b[0], b[1]]), 0xFFFF);
                (a, b) = (a + 2, &b[2..]);
            } else {
                self.io_write(a & !1, b[0] as u16 * 0x101, if a & 1 == 0 { 0xFF00 } else { 0xFF });
                (a, b) = (a + 1, &b[1..]);
            }
        }
    }
    pub fn memories(&mut self) -> Vec<&mut Ram> {
        vec![&mut self.ram]
    }

    /// Everything but the memory, which rewinding keeps by the page.
    pub fn sync_chips(&mut self, s: &mut State) {
        self.now.sync(s);
        self.ticked.sync(s);
        self.video.sync(s);
        self.mfp.sync(s);
        self.sound.sync(s);
        self.blitter.sync(s);
        self.fdc.sync(s);
        self.ikbd.sync(s);
        self.clock.sync(s);
        self.memory_config.sync(s);
        self.hbl.sync(s);
        self.vbl.sync(s);
        self.enable.sync(s);
        self.speed.sync(s);
        self.fraction.sync(s);
        self.busy_until.sync(s);
        if s.loading() {
            self.set_memory(self.memory_config);
            self.regulate();
        }
    }
}

impl cpu::Bus for Board {
    #[inline]
    fn read8(&mut self, a: u32) -> u8 {
        let v = self.get(a, 1);
        if self.watch_any {
            self.watched(a, 1, false, v, false);
        }
        v as u8
    }
    #[inline]
    fn read16(&mut self, a: u32) -> u16 {
        let v = if a & 1 == 0 { self.get(a, 2) } else { self.get(a, 1) << 8 | self.get(a.wrapping_add(1), 1) };
        if self.watch_any {
            self.watched(a, 2, false, v, false);
        }
        v as u16
    }
    #[inline]
    fn read32(&mut self, a: u32) -> u32 {
        let v = if a & 1 == 0 { self.get(a, 2) << 16 | self.get(a.wrapping_add(2), 2) } else { self.get(a, 1) << 24 | self.get(a.wrapping_add(1), 2) << 8 | self.get(a.wrapping_add(3), 1) };
        if self.watch_any {
            self.watched(a, 4, false, v, false);
        }
        v
    }
    #[inline]
    fn write8(&mut self, a: u32, v: u8) {
        if self.watch_any {
            self.watched(a, 1, true, v as u32, false);
        }
        self.put(a, 1, v as u32);
    }
    #[inline]
    fn write16(&mut self, a: u32, v: u16) {
        if self.watch_any {
            self.watched(a, 2, true, v as u32, false);
        }
        if a & 1 == 0 {
            self.put(a, 2, v as u32);
        } else {
            self.put(a, 1, v as u32 >> 8);
            self.put(a.wrapping_add(1), 1, v as u32 & 0xFF);
        }
    }
    #[inline]
    fn write32(&mut self, a: u32, v: u32) {
        if self.watch_any {
            self.watched(a, 4, true, v, false);
        }
        if a & 1 == 0 {
            self.put(a, 2, v >> 16);
            self.put(a.wrapping_add(2), 2, v & 0xFFFF);
        } else {
            self.put(a, 1, v >> 24);
            self.put(a.wrapping_add(1), 2, v >> 8 & 0xFFFF);
            self.put(a.wrapping_add(3), 1, v & 0xFF);
        }
    }
    #[inline]
    fn fetch(&mut self, a: u32, timed: bool) -> u16 {
        if timed {
            return self.get(a, 2) as u16;
        }
        let a = a & 0xFF_FFFE;
        if self.plain && a >= 8 && (a as usize) + 1 < self.ram.len() { self.ram.r16(a as usize) } else { self.peek16(a) }
    }
    #[inline]
    fn idle(&mut self, clocks: u32) {
        self.pass(clocks);
    }
    #[inline]
    fn ipl(&self) -> u8 {
        if self.mfp.interrupting() { 6 } else if self.vbl { 4 } else if self.hbl { 2 } else { 0 }
    }
    fn acknowledge(&mut self, level: u8) -> u8 {
        match level {
            6 => self.mfp.acknowledge().unwrap_or(24),
            4 => {
                self.vbl = false;
                28
            }
            2 => {
                self.hbl = false;
                26
            }
            n => 24 + n,
        }
    }
    fn reset(&mut self) {
        self.reset_line = true;
    }
    #[inline]
    fn take_bus_error(&mut self) -> bool {
        std::mem::take(&mut self.bus_error)
    }
}
