//! The 68000 family: 68000, 68010, 68EC020, 68020, 68030, 68040 and 68060.
//!
//! One interpreter runs them all, in the 68000's order of bus accesses,
//! which for that processor is exact. The later ones take the same steps
//! with their own instructions, frames and an approximation of their timing.

mod fpu;
mod mmu;
mod ops;
pub mod extended;

pub use fpu::Fpu;
pub use mmu::Mmu;

use crate::state::{State, Sync};

/// What the processor's plugged into. Each access takes the time it takes.
pub trait Bus {
    fn read8(&mut self, a: u32) -> u8;
    fn read16(&mut self, a: u32) -> u16;
    fn read32(&mut self, a: u32) -> u32;
    fn write8(&mut self, a: u32, v: u8);
    fn write16(&mut self, a: u32, v: u16);
    fn write32(&mut self, a: u32, v: u32);
    /// An instruction word: from memory if `timed`, or from the cache.
    fn fetch(&mut self, a: u32, timed: bool) -> u16;
    /// So many of the processor's clocks go by.
    fn idle(&mut self, clocks: u32);
    /// The level of interrupt being asked for.
    fn ipl(&self) -> u8;
    fn acknowledge(&mut self, level: u8) -> u8 {
        24 + level
    }
    /// The RESET instruction.
    fn reset(&mut self) {}
    /// Whether the last access met with nothing at all, and so a bus error.
    fn take_bus_error(&mut self) -> bool {
        false
    }
}

#[derive(Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Debug, Default)]
pub enum Model {
    #[default]
    M68000,
    M68010,
    M68EC020,
    M68020,
    M68030,
    M68040,
    M68060,
}
pub const MODELS: [(&str, Model); 7] = [
    ("68000", Model::M68000), ("68010", Model::M68010), ("68EC020", Model::M68EC020), ("68020", Model::M68020), ("68030", Model::M68030), ("68040", Model::M68040), ("68060", Model::M68060),
];

/// Something went wrong part way through an instruction, and an exception's been taken for it.
pub struct Fault;
pub type Res<T> = Result<T, Fault>;

#[derive(Clone, Default)]
pub struct Cpu {
    pub model: Model,
    pub d: [u32; 8],
    /// `a[7]` is whichever stack pointer's in use.
    pub a: [u32; 8],
    pub usp: u32,
    pub isp: u32,
    pub msp: u32,
    /// Where the instruction is, or as much as has been read of it.
    pub pc: u32,
    /// Its first word, and the one read ahead after it.
    pub ir: u16,
    pub irc: u16,
    pub x: bool,
    pub n: bool,
    pub z: bool,
    pub v: bool,
    pub c: bool,
    pub s: bool,
    pub m: bool,
    /// Trace: T1, and T0 for the 68020's trace on changes of flow.
    pub t1: bool,
    pub t0: bool,
    pub mask: u8,
    pub vbr: u32,
    pub sfc: u8,
    pub dfc: u8,
    pub cacr: u32,
    pub caar: u32,
    pub stopped: bool,
    /// Two bus errors at once: only a reset helps.
    pub halted: bool,
    pub fpu: Option<Box<Fpu>>,
    pub mmu: Mmu,
    /// The interrupt level as it was at the last fetch.
    ipl: u8,
    last_ipl: u8,
    /// Where the instruction started.
    pub start: u32,
    /// Exceptions taken: interrupts, and all of them.
    pub interrupts: u64,
    pub exceptions: u64,
    /// The last vector taken.
    pub vector: u8,
    /// Which lines are in the instruction cache, for its timing.
    cached: Box<Lines>,
    /// A flow change, for T0.
    flowed: bool,
    in_exception: bool,
    /// Registers changed by (An)+ and -(An), to put back if there's a bus error.
    undo: [(u8, u32); 2],
    undone: u8,
    /// The instruction's first word, once `ir` has moved on.
    op: u16,
    /// Set while the frame for an address error's being decided.
    fault_status: u16,
    pub instructions: u64,
}

#[derive(Clone)]
struct Lines([u32; 256]);
impl Default for Lines {
    fn default() -> Self {
        Lines([u32::MAX; 256])
    }
}

const PROGRAM: u8 = 2;
const DATA: u8 = 1;

impl Cpu {
    pub fn new(model: Model, fpu: bool) -> Cpu {
        let mut c = Cpu { model, ..Default::default() };
        c.fpu = fpu.then(|| Box::new(Fpu::new()));
        c.s = true;
        c.mask = 7;
        c
    }
    #[inline(always)]
    pub fn is_020(&self) -> bool {
        self.model >= Model::M68EC020
    }
    #[inline(always)]
    fn is_010(&self) -> bool {
        self.model >= Model::M68010
    }

    pub fn ccr(&self) -> u16 {
        (self.x as u16) << 4 | (self.n as u16) << 3 | (self.z as u16) << 2 | (self.v as u16) << 1 | self.c as u16
    }
    pub fn set_ccr(&mut self, v: u16) {
        (self.x, self.n, self.z, self.v, self.c) = (v & 16 != 0, v & 8 != 0, v & 4 != 0, v & 2 != 0, v & 1 != 0);
    }
    pub fn sr(&self) -> u16 {
        (self.t1 as u16) << 15 | (self.t0 as u16) << 14 | (self.s as u16) << 13 | (self.m as u16) << 12 | (self.mask as u16) << 8 | self.ccr()
    }
    pub fn set_sr(&mut self, v: u16) {
        self.set_ccr(v);
        self.mask = (v >> 8 & 7) as u8;
        self.t1 = v & 0x8000 != 0;
        self.bank_out();
        self.s = v & 0x2000 != 0;
        if self.is_020() {
            self.t0 = v & 0x4000 != 0 && self.model != Model::M68060;
            self.m = v & 0x1000 != 0;
        }
        self.bank_in();
    }
    fn bank_out(&mut self) {
        match (self.s, self.m) {
            (false, _) => self.usp = self.a[7],
            (true, false) => self.isp = self.a[7],
            (true, true) => self.msp = self.a[7],
        }
    }
    fn bank_in(&mut self) {
        self.a[7] = match (self.s, self.m) {
            (false, _) => self.usp,
            (true, false) => self.isp,
            (true, true) => self.msp,
        };
    }
    /// The stack pointers as they'd be read, whichever's in use.
    pub fn stacks(&self) -> (u32, u32, u32) {
        let mut c = (self.usp, self.isp, self.msp);
        match (self.s, self.m) {
            (false, _) => c.0 = self.a[7],
            (true, false) => c.1 = self.a[7],
            (true, true) => c.2 = self.a[7],
        }
        c
    }
    pub fn set_stack(&mut self, which: u8, v: u32) {
        match which {
            0 => self.usp = v,
            1 => self.isp = v,
            _ => self.msp = v,
        }
        let now = if !self.s { 0 } else if !self.m { 1 } else { 2 };
        if now == which {
            self.a[7] = v;
        }
    }

    pub fn reset<B: Bus>(&mut self, b: &mut B) {
        let (model, fpu) = (self.model, self.fpu.is_some());
        let keep = (self.d, self.a);
        *self = Cpu::new(model, fpu);
        (self.d, self.a) = keep;
        b.idle(if model == Model::M68000 { 16 } else { 8 });
        self.a[7] = b.read32(0);
        self.isp = self.a[7];
        let pc = b.read32(4);
        self.jump_to(pc);
        let _ = self.refill(b);
    }

    /// For debuggers: goes somewhere, and reads what's there.
    pub fn set_pc<B: Bus>(&mut self, b: &mut B, pc: u32) {
        self.stopped = false;
        self.pc = pc & !1;
        self.ir = b.fetch(self.pc, false);
        self.irc = b.fetch(self.pc.wrapping_add(2), false);
    }

    fn jump_to(&mut self, pc: u32) {
        self.pc = pc;
        self.flowed = true;
    }

    // MARK: The bus

    #[inline(always)]
    fn n<B: Bus>(&mut self, b: &mut B, clocks: u32) {
        if !self.is_020() {
            b.idle(clocks);
        }
    }
    /// Clocks for the 68020 and up only: as they'd be on a 68020, which its successors do in fewer.
    fn n20<B: Bus>(&mut self, b: &mut B, clocks: u32) {
        if self.is_020() {
            b.idle(match self.model {
                Model::M68040 => clocks.div_ceil(3),
                Model::M68060 => clocks.div_ceil(8),
                _ => clocks,
            });
        }
    }

    #[inline(always)]
    fn translate<B: Bus>(&mut self, b: &mut B, a: u32, fc: u8, write: bool) -> Res<u32> {
        if self.mmu.on {
            return self.mmu_translate(b, a, fc, write);
        }
        Ok(a)
    }

    #[inline(always)]
    fn data(&self) -> u8 {
        DATA | (self.s as u8) << 2
    }

    pub(crate) fn read<B: Bus>(&mut self, b: &mut B, a: u32, size: u32) -> Res<u32> {
        self.read_as(b, a, size, self.data())
    }
    fn read_as<B: Bus>(&mut self, b: &mut B, a: u32, size: u32, fc: u8) -> Res<u32> {
        if size > 1 && a & 1 != 0 && !self.is_020() {
            // (Relative to PC or not, it's said to be data.)
            return Err(self.address_error(b, a, false, self.data()));
        }
        if self.mmu.on && size > 1 && (a & 0xFF) + size > 0x100 && a & (size - 1) != 0 {
            // Across a page, perhaps.
            let mut v = 0;
            for i in 0..size {
                v = v << 8 | self.read_as(b, a.wrapping_add(i), 1, fc)?;
            }
            return Ok(v);
        }
        let at = self.translate(b, a, fc, false)?;
        let v = match size {
            1 => b.read8(at) as u32,
            2 => b.read16(at) as u32,
            _ if self.is_020() => b.read32(at),
            _ => {
                let h = b.read16(at) as u32;
                h << 16 | b.read16(at.wrapping_add(2)) as u32
            }
        };
        if b.take_bus_error() {
            return Err(self.bus_error(b, a, false, fc, size));
        }
        Ok(v)
    }
    pub(crate) fn write<B: Bus>(&mut self, b: &mut B, a: u32, size: u32, v: u32) -> Res<()> {
        self.write_as(b, a, size, v, self.data())
    }
    fn write_as<B: Bus>(&mut self, b: &mut B, a: u32, size: u32, v: u32, fc: u8) -> Res<()> {
        if size > 1 && a & 1 != 0 && !self.is_020() {
            return Err(self.address_error(b, a, true, fc));
        }
        if self.mmu.on && size > 1 && (a & 0xFF) + size > 0x100 && a & (size - 1) != 0 {
            for i in 0..size {
                self.write_as(b, a.wrapping_add(i), 1, v >> (8 * (size - 1 - i)) & 0xFF, fc)?;
            }
            return Ok(());
        }
        let at = self.translate(b, a, fc, true)?;
        match size {
            1 => b.write8(at, v as u8),
            2 => b.write16(at, v as u16),
            _ if self.is_020() => b.write32(at, v),
            _ => {
                b.write16(at, (v >> 16) as u16);
                b.write16(at.wrapping_add(2), v as u16);
            }
        }
        if b.take_bus_error() {
            return Err(self.bus_error(b, a, true, fc, size));
        }
        Ok(())
    }
    /// A long, its low word first: how the 68000 does it when it's finished with a read-modify-write.
    fn write_back<B: Bus>(&mut self, b: &mut B, a: u32, size: u32, v: u32) -> Res<()> {
        if size == 4 && !self.is_020() {
            if a & 1 != 0 {
                return Err(self.address_error(b, a, true, self.data()));
            }
            let at = self.translate(b, a, self.data(), true)?;
            b.write16(at.wrapping_add(2), v as u16);
            b.write16(at, (v >> 16) as u16);
            return Ok(());
        }
        self.write(b, a, size, v)
    }

    fn fetch<B: Bus>(&mut self, b: &mut B, a: u32) -> Res<u16> {
        if a & 1 != 0 {
            let fc = PROGRAM | (self.s as u8) << 2;
            return Err(self.address_error(b, a, false, fc));
        }
        self.ipl = b.ipl();
        let at = self.translate(b, a, PROGRAM | (self.s as u8) << 2, false)?;
        let timed = if self.is_020() { self.miss(at) } else { true };
        let v = b.fetch(at, timed);
        if b.take_bus_error() {
            let fc = PROGRAM | (self.s as u8) << 2;
            return Err(self.bus_error(b, a, false, fc, 2));
        }
        Ok(v)
    }
    /// Whether a word isn't in the instruction cache, and has to be read: a long word at a time.
    #[inline(always)]
    fn miss(&mut self, a: u32) -> bool {
        let on = if self.model >= Model::M68040 { self.cacr & 0x8000 != 0 } else { self.cacr & 1 != 0 };
        let tag = a >> 2;
        // (The 68040 has 4K and the 68060 8K, which this makes 1K.)
        let n = if self.model >= Model::M68040 { 256 } else { 64 };
        let line = &mut self.cached.0[tag as usize % n];
        if *line == tag && (on || a & 2 != 0) {
            return false;
        }
        *line = tag;
        true
    }
    pub(crate) fn flush_cache(&mut self) {
        self.cached.0.fill(u32::MAX);
    }

    /// The next word of the instruction.
    #[inline(always)]
    fn ext<B: Bus>(&mut self, b: &mut B) -> Res<u16> {
        let v = self.irc;
        self.pc = self.pc.wrapping_add(2);
        self.irc = self.fetch(b, self.pc.wrapping_add(2))?;
        Ok(v)
    }
    fn ext32<B: Bus>(&mut self, b: &mut B) -> Res<u32> {
        let h = self.ext(b)? as u32;
        Ok(h << 16 | self.ext(b)? as u32)
    }
    /// On to the next instruction.
    #[inline(always)]
    fn prefetch<B: Bus>(&mut self, b: &mut B) -> Res<()> {
        self.pc = self.pc.wrapping_add(2);
        self.ir = self.irc;
        self.irc = self.fetch(b, self.pc.wrapping_add(2))?;
        Ok(())
    }
    /// Reads both words at PC, after a jump.
    fn refill<B: Bus>(&mut self, b: &mut B) -> Res<()> {
        self.ir = self.fetch(b, self.pc)?;
        self.irc = self.fetch(b, self.pc.wrapping_add(2))?;
        Ok(())
    }
    fn jump<B: Bus>(&mut self, b: &mut B, to: u32) -> Res<()> {
        self.flowed = true;
        if to & 1 != 0 {
            let fc = PROGRAM | (self.s as u8) << 2;
            // (Not data, says the 68000's frame; and it's got ahead of itself.)
            self.fault_status = 8;
            self.pc = if self.is_020() { to } else { to.wrapping_sub(4) };
            return Err(self.address_error(b, to, false, fc));
        }
        self.pc = to;
        self.refill(b)
    }

    fn push32<B: Bus>(&mut self, b: &mut B, v: u32) -> Res<()> {
        let a = self.a[7].wrapping_sub(4);
        self.write(b, a, 4, v)?;
        self.a[7] = a;
        Ok(())
    }
    fn push16<B: Bus>(&mut self, b: &mut B, v: u16) -> Res<()> {
        let a = self.a[7].wrapping_sub(2);
        self.write(b, a, 2, v as u32)?;
        self.a[7] = a;
        Ok(())
    }

    // MARK: Exceptions

    fn enter(&mut self) -> u16 {
        let sr = self.sr();
        self.bank_out();
        self.s = true;
        self.bank_in();
        (self.t1, self.t0) = (false, false);
        self.stopped = false;
        self.exceptions += 1;
        sr
    }

    /// Reads the vector and goes there.
    fn vector_to<B: Bus>(&mut self, b: &mut B, vector: u8) -> Res<()> {
        self.vector = vector;
        let at = self.vbr.wrapping_add(vector as u32 * 4);
        let to = self.read(b, at, 4)?;
        self.flowed = true;
        if to & 1 != 0 {
            if self.is_020() {
                self.pc = to;
            }
            let fc = PROGRAM | 4;
            return Err(self.address_error(b, to, false, fc));
        }
        self.pc = to;
        self.ir = self.fetch(b, to)?;
        self.n(b, 2);
        self.irc = self.fetch(b, to.wrapping_add(2))?;
        self.n20(b, 12);
        Ok(())
    }

    /// The plain sort of exception: format 0, or 2 with another address in it.
    fn exception<B: Bus>(&mut self, b: &mut B, vector: u8, pc: u32, second: Option<u32>) -> Res<()> {
        let sr = self.enter();
        self.frame(b, vector, pc, sr, second)?;
        self.vector_to(b, vector)
    }
    fn frame<B: Bus>(&mut self, b: &mut B, vector: u8, pc: u32, sr: u16, second: Option<u32>) -> Res<()> {
        if self.is_010() {
            let format = match second {
                Some(a) if self.is_020() => {
                    self.push32(b, a)?;
                    0x2000
                }
                _ => 0,
            };
            self.push16(b, format | (vector as u16) << 2)?;
            self.push32(b, pc)?;
            self.push16(b, sr)
        } else {
            // The low word of PC, SR, then the high word.
            let sp = self.a[7].wrapping_sub(6);
            self.a[7] = sp;
            self.write(b, sp.wrapping_add(4), 2, pc & 0xFFFF)?;
            self.write(b, sp, 2, sr as u32)?;
            self.write(b, sp.wrapping_add(2), 2, pc >> 16)
        }
    }

    /// An exception for this instruction, which never happened.
    fn refuse<B: Bus>(&mut self, b: &mut B, vector: u8) -> Res<()> {
        self.n(b, 4);
        self.exception(b, vector, self.start, None)
    }
    fn illegal<B: Bus>(&mut self, b: &mut B) -> Res<()> {
        let vector = match self.ir >> 12 {
            10 => 10,
            15 => 11,
            _ => 4,
        };
        self.refuse(b, vector)
    }
    fn privileged<B: Bus>(&mut self, b: &mut B) -> Res<()> {
        self.refuse(b, 8)
    }
    /// An exception on the way out of an instruction: TRAP, CHK and so on.
    fn trap<B: Bus>(&mut self, b: &mut B, vector: u8, second: bool) -> Res<()> {
        let second = second.then_some(self.start);
        self.exception(b, vector, self.pc, second)
    }

    fn address_error<B: Bus>(&mut self, b: &mut B, a: u32, write: bool, fc: u8) -> Fault {
        self.group0(b, 3, a, write, fc, 2)
    }
    pub(crate) fn bus_error<B: Bus>(&mut self, b: &mut B, a: u32, write: bool, fc: u8, size: u32) -> Fault {
        self.group0(b, 2, a, write, fc, size)
    }

    /// A bus or address error.
    fn group0<B: Bus>(&mut self, b: &mut B, vector: u8, a: u32, write: bool, fc: u8, size: u32) -> Fault {
        if self.in_exception {
            // Another while taking one: that's the end.
            self.halted = true;
            return Fault;
        }
        self.in_exception = true;
        if self.is_020() {
            // It's all to be done again.
            for i in 0..self.undone as usize {
                let (r, v) = self.undo[i];
                self.a[r as usize] = v;
            }
        }
        let ir = self.op;
        let sr = self.enter();
        self.n(b, 4);
        let r = self.group0_frame(b, vector, a, write, fc, size, sr, ir);
        if r.is_ok() {
            let _ = self.vector_to(b, vector);
        }
        self.in_exception = false;
        Fault
    }
    #[allow(clippy::too_many_arguments)]
    fn group0_frame<B: Bus>(&mut self, b: &mut B, vector: u8, a: u32, write: bool, fc: u8, size: u32, sr: u16, ir: u16) -> Res<()> {
        let v = (vector as u16) << 2;
        match self.model {
            Model::M68000 => {
                let status = ir & 0xFFE0 | (!write as u16) << 4 | fc as u16 | self.fault_status;
                let sp = self.a[7].wrapping_sub(14);
                self.a[7] = sp;
                self.write(b, sp + 12, 2, self.pc & 0xFFFF)?;
                self.write(b, sp + 8, 2, sr as u32)?;
                self.write(b, sp + 10, 2, self.pc >> 16)?;
                self.write(b, sp + 6, 2, ir as u32)?;
                self.write(b, sp + 4, 2, a & 0xFFFF)?;
                self.write(b, sp, 2, status as u32)?;
                self.write(b, sp + 2, 2, a >> 16)
            }
            Model::M68010 => {
                for _ in 0..16 {
                    self.push16(b, 0)?;
                }
                self.push16(b, 0)?;
                self.push16(b, ir)?;
                self.push16(b, 0)?;
                self.push16(b, 0)?;
                self.push16(b, 0)?;
                self.push32(b, a)?;
                self.push16(b, (!write as u16) << 8 | fc as u16)?;
                self.push16(b, 0x8000 | v)?;
                self.push32(b, self.start)?;
                self.push16(b, sr)
            }
            _ if vector == 3 => {
                self.push32(b, a)?;
                self.push16(b, 0x2000 | v)?;
                self.push32(b, self.pc)?;
                self.push16(b, sr)
            }
            Model::M68040 => {
                for _ in 0..13 {
                    self.push16(b, 0)?;
                    self.push16(b, 0)?;
                }
                self.push32(b, a)?;
                self.push32(b, 0)?;
                let size = match size {
                    1 => 1,
                    2 => 2,
                    _ => 0,
                };
                let atc = self.mmu.missed as u16;
                self.push16(b, atc << 10 | (!write as u16) << 8 | size << 5 | fc as u16)?;
                self.push32(b, a)?;
                self.push16(b, 0x7000 | v)?;
                self.push32(b, self.start)?;
                self.push16(b, sr)
            }
            Model::M68060 => {
                let w = if write { 1 << 23 } else { 1 << 24 };
                self.push32(b, w | (fc as u32) << 16 | 1 << 4)?;
                self.push32(b, a)?;
                self.push16(b, 0x4000 | v)?;
                self.push32(b, self.start)?;
                self.push16(b, sr)
            }
            _ => {
                // The long one: RTE from it does the instruction again.
                for _ in 0..30 {
                    self.push16(b, 0)?;
                }
                let sp = self.a[7].wrapping_sub(24);
                for i in 0..12 {
                    self.write(b, sp + i * 2, 2, 0)?;
                }
                self.a[7] = sp;
                self.push32(b, 0)?;
                self.write(b, sp.wrapping_sub(4), 4, a)?;
                let ssw = if fc & 3 == 2 { 0x4000 | 0x1000 } else { 0x100 } | (!write as u16) << 6 | (size as u16 & 3) << 4 | fc as u16;
                self.a[7] = sp.wrapping_sub(4);
                self.push16(b, 0)?;
                self.push16(b, 0)?;
                self.push16(b, ssw)?;
                self.push16(b, 0)?;
                self.push16(b, 0xB000 | v)?;
                self.push32(b, self.start)?;
                self.push16(b, sr)
            }
        }
    }

    fn interrupt<B: Bus>(&mut self, b: &mut B, level: u8) -> Res<()> {
        self.start = self.pc;
        self.interrupts += 1;
        let pc = self.pc;
        if self.is_010() {
            self.n(b, 6);
            let sr = self.enter();
            self.mask = level;
            let vector = b.acknowledge(level);
            self.n(b, 4);
            let master = self.m;
            self.frame(b, vector, pc, sr, None)?;
            if master {
                // And a throwaway one, on the interrupt stack.
                self.bank_out();
                self.m = false;
                self.bank_in();
                self.push16(b, 0x1000 | (vector as u16) << 2)?;
                self.push32(b, pc)?;
                self.push16(b, sr | 0x2000)?;
            }
            return self.vector_to(b, vector);
        }
        b.idle(6);
        let sr = self.enter();
        self.mask = level;
        let sp = self.a[7].wrapping_sub(6);
        self.a[7] = sp;
        self.write(b, sp.wrapping_add(4), 2, pc & 0xFFFF)?;
        let vector = b.acknowledge(level);
        b.idle(8);
        self.write(b, sp, 2, sr as u32)?;
        self.write(b, sp.wrapping_add(2), 2, pc >> 16)?;
        self.vector_to(b, vector)
    }

    /// One instruction, or an interrupt.
    #[inline]
    pub fn step<B: Bus>(&mut self, b: &mut B) {
        if self.halted {
            b.idle(8);
            return;
        }
        self.undone = 0;
        self.fault_status = 0;
        let level = self.ipl;
        if level > self.mask || level == 7 && self.last_ipl != 7 {
            self.last_ipl = level;
            let _ = self.interrupt(b, level);
            return;
        }
        self.last_ipl = level;
        if self.stopped {
            self.ipl = b.ipl();
            b.idle(4);
            return;
        }
        self.start = self.pc;
        self.op = self.ir;
        self.instructions += 1;
        self.flowed = false;
        let (t1, t0) = (self.t1, self.t0);
        if self.is_020() {
            b.idle(match self.model {
                Model::M68040 | Model::M68060 => 1,
                _ => 2,
            });
        }
        let _ = self.execute(b);
        if (t1 || t0 && self.flowed) && !self.halted {
            self.stopped = false;
            let _ = self.exception(b, 9, self.pc, Some(self.start));
        }
    }
}

impl Sync for Cpu {
    fn sync(&mut self, s: &mut State) {
        let mut model = self.model as u8;
        model.sync(s);
        self.model = MODELS[(model as usize).min(MODELS.len() - 1)].1;
        let mut sr = self.sr();
        self.bank_out();
        sr.sync(s);
        self.usp.sync(s);
        self.isp.sync(s);
        self.msp.sync(s);
        self.d.sync(s);
        self.a.sync(s);
        self.pc.sync(s);
        self.ir.sync(s);
        self.irc.sync(s);
        self.vbr.sync(s);
        self.sfc.sync(s);
        self.dfc.sync(s);
        self.cacr.sync(s);
        self.caar.sync(s);
        self.stopped.sync(s);
        self.halted.sync(s);
        self.ipl.sync(s);
        self.last_ipl.sync(s);
        self.start.sync(s);
        self.interrupts.sync(s);
        self.exceptions.sync(s);
        self.vector.sync(s);
        self.instructions.sync(s);
        self.cached.0.sync(s);
        if s.loading() {
            (self.s, self.m) = (sr & 0x2000 != 0, sr & 0x1000 != 0);
            let a7 = self.a[7];
            self.set_ccr(sr);
            self.mask = (sr >> 8 & 7) as u8;
            (self.t1, self.t0) = (sr & 0x8000 != 0, sr & 0x4000 != 0);
            self.a[7] = a7;
        }
        let mut fpu = self.fpu.is_some();
        fpu.sync(s);
        if s.loading() && fpu != self.fpu.is_some() {
            self.fpu = fpu.then(|| Box::new(Fpu::new()));
        }
        if let Some(f) = &mut self.fpu {
            f.sync(s);
        }
        self.mmu.sync(s);
    }
}
