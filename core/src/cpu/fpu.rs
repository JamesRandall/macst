//! The 68881 and 68882, and the FPUs inside the 68040 and 68060.
//!
//! Arithmetic is exact to 80 bits. The functions (sines, logs and so on)
//! are worked out in double precision, so their last few bits can differ.
//! The 68040 and 68060 left those functions to a library: here they just work.

use super::extended::{self as x, Context, Ext, Round};
use super::*;

#[derive(Clone)]
pub struct Fpu {
    pub fp: [Ext; 8],
    pub control: u32,
    pub status: u32,
    pub address: u32,
    /// Something's been done since it was reset.
    pub used: bool,
}

impl Fpu {
    pub fn new() -> Fpu {
        Fpu { fp: [Ext::NAN; 8], control: 0, status: 0, address: 0, used: false }
    }
    fn context(&self) -> Context {
        let round = match self.control >> 4 & 3 {
            0 => Round::Nearest,
            1 => Round::Zero,
            2 => Round::Down,
            _ => Round::Up,
        };
        let bits = match self.control >> 6 & 3 {
            1 => 24,
            2 => 53,
            _ => 64,
        };
        Context { round, bits, narrow: true, flags: 0 }
    }
    fn flags(&mut self, f: u32) {
        self.status = self.status & 0xFFFF_00FF | f;
        // And the ones that add up.
        let mut a = 0;
        if f & (x::SNAN | x::OPERR | x::BSUN) != 0 {
            a |= 0x80;
        }
        if f & x::OVFL != 0 {
            a |= 0x40;
        }
        if f & x::UNFL != 0 && f & x::INEX2 != 0 {
            a |= 0x20;
        }
        if f & x::DZ != 0 {
            a |= 0x10;
        }
        if f & (x::INEX1 | x::INEX2 | x::OVFL) != 0 {
            a |= 8;
        }
        self.status |= a;
    }
    fn codes(&mut self, v: Ext) {
        let c = (v.negative as u32) << 27 | (v.is_zero() as u32) << 26 | (v.is_infinite() as u32) << 25 | (v.is_nan() as u32) << 24;
        self.status = self.status & 0x00FF_FFFF | c;
    }
    fn condition(&mut self, c: u16) -> bool {
        let (n, z, nan) = (self.status >> 27 & 1 != 0, self.status >> 26 & 1 != 0, self.status >> 24 & 1 != 0);
        if c & 0x10 != 0 && nan {
            self.flags(x::BSUN);
        }
        match c & 15 {
            0 => false,
            1 => z,
            2 => !(nan || z || n),
            3 => z || !(nan || n),
            4 => n && !(nan || z),
            5 => z || n && !nan,
            6 => !(nan || z),
            7 => !nan,
            8 => nan,
            9 => nan || z,
            10 => nan || !(n || z),
            11 => nan || z || !n,
            12 => nan || n && !z,
            13 => nan || z || n,
            14 => !z,
            _ => true,
        }
    }
}

impl Sync for Fpu {
    fn sync(&mut self, s: &mut State) {
        for f in self.fp.iter_mut() {
            f.negative.sync(s);
            f.exponent.sync(s);
            f.mantissa.sync(s);
        }
        self.control.sync(s);
        self.status.sync(s);
        self.address.sync(s);
        self.used.sync(s);
    }
}

const SIZES: [u32; 8] = [4, 4, 12, 12, 2, 8, 1, 12];

/// The constants in the chip's own ROM.
fn constant(n: u16) -> Ext {
    let e = |h: u16, m: u64| Ext { negative: false, exponent: h, mantissa: m };
    match n {
        0x00 => e(0x4000, 0xC90F_DAA2_2168_C235),
        0x0B => e(0x3FFD, 0x9A20_9A84_FBCF_F798),
        0x0C => e(0x4000, 0xADF8_5458_A2BB_4A9A),
        0x0D => e(0x3FFF, 0xB8AA_3B29_5C17_F0BC),
        0x0E => e(0x3FFD, 0xDE5B_D8A9_3728_7195),
        0x30 => e(0x3FFE, 0xB172_17F7_D1CF_79AC),
        0x31 => e(0x4000, 0x935D_8DDD_AAA8_AC17),
        0x32 => Ext::ONE,
        0x33..=0x3F => {
            let mut c = Context { round: Round::Nearest, bits: 64, narrow: false, flags: 0 };
            x::from_decimal(false, 1, 1 << (n - 0x33), &mut c)
        }
        _ => Ext::ZERO,
    }
}

/// Functions by way of doubles.
fn function(op: u16, a: Ext, c: &mut Context) -> Option<Ext> {
    let v = a.to_f64();
    let r = match op {
        0x02 => v.sinh(),
        0x06 => v.ln_1p(),
        0x08 => v.exp_m1(),
        0x09 => v.tanh(),
        0x0A => v.atan(),
        0x0C => v.asin(),
        0x0D => v.atanh(),
        0x0E => v.sin(),
        0x0F => v.tan(),
        0x10 => v.exp(),
        0x11 => v.exp2(),
        0x12 => 10f64.powf(v),
        0x14 => v.ln(),
        0x15 => v.log10(),
        0x16 => v.log2(),
        0x19 => v.cosh(),
        0x1C => v.acos(),
        0x1D => v.cos(),
        _ => return None,
    };
    if a.is_nan() {
        if a.is_signalling() {
            c.flags |= x::SNAN;
        }
        return Some(a);
    }
    if r.is_nan() {
        return Some(x::invalid(c));
    }
    if r.is_infinite() && !a.is_infinite() {
        if matches!(op, 0x06 | 0x0D | 0x14..=0x16) {
            c.flags |= x::DZ;
        } else {
            c.flags |= x::OVFL | x::INEX2;
        }
    } else if r != 0.0 && r != 1.0 {
        c.flags |= x::INEX2;
    }
    // (The sign of a zero that went in, sin and the like keep.)
    Some(if r == 0.0 && a.is_zero() { Ext { negative: a.negative, ..Ext::ZERO } } else { Ext::from_f64(r).rounded(c) })
}

impl Cpu {
    pub(super) fn fpu_op<B: Bus>(&mut self, b: &mut B) -> Res<()> {
        let op = self.ir;
        let (mode, y) = (op >> 3 & 7, (op & 7) as usize);
        match op >> 6 & 7 {
            0 => self.fpu_general(b),
            1 => {
                let w = self.ext(b)?;
                if mode == 1 {
                    // FDBcc
                    let base = self.pc.wrapping_add(2);
                    let yes = self.fpu.as_mut().unwrap().condition(w);
                    let d = self.irc as i16 as u32;
                    if !yes {
                        let n = (self.d[y] as u16).wrapping_sub(1);
                        self.d[y] = self.d[y] & 0xFFFF_0000 | n as u32;
                        if n != 0xFFFF {
                            return self.jump(b, base.wrapping_add(d));
                        }
                    }
                    self.ext(b)?;
                    return self.prefetch(b);
                }
                let yes = self.fpu.as_mut().unwrap().condition(w);
                if mode == 7 && (2..=4).contains(&y) {
                    if y == 2 {
                        self.ext(b)?;
                    } else if y == 3 {
                        self.ext32(b)?;
                    }
                    self.prefetch(b)?;
                    return if yes { self.trap(b, 7, true) } else { Ok(()) };
                }
                let v = if yes { 0xFF } else { 0 };
                if mode == 0 {
                    self.d[y] = self.d[y] & !0xFF | v;
                } else {
                    let a = self.address(b, mode, y, 1)?;
                    self.write(b, a, 1, v)?;
                }
                self.prefetch(b)
            }
            2 | 3 => {
                // FBcc
                let base = self.pc.wrapping_add(2);
                let yes = self.fpu.as_mut().unwrap().condition(op & 63);
                let d = if op & 0x40 != 0 { self.ext32(b)? } else { self.ext(b)? as i16 as u32 };
                if yes {
                    return self.jump(b, base.wrapping_add(d));
                }
                self.prefetch(b)
            }
            4 => {
                // FSAVE
                if !self.s {
                    return self.privileged(b);
                }
                let used = self.fpu.as_ref().unwrap().used;
                let (head, size) = match self.model {
                    Model::M68040 => (0x4100_0000, 4),
                    Model::M68060 => (0x6000, 12),
                    _ => (0x1F38_0000, 0x3C),
                };
                let (head, size) = if used { (head, size) } else { (0, if self.model == Model::M68060 { 12 } else { 4 }) };
                let a = if mode == 4 {
                    self.a[y] = self.a[y].wrapping_sub(size);
                    self.a[y]
                } else {
                    self.address(b, mode, y, size)?
                };
                for i in 1..size / 4 {
                    self.write(b, a.wrapping_add(i * 4), 4, 0)?;
                }
                self.write(b, a, 4, head)?;
                self.prefetch(b)
            }
            5 => {
                // FRESTORE
                if !self.s {
                    return self.privileged(b);
                }
                let up = mode == 3;
                let a = if up { self.a[y] } else { self.address(b, mode, y, 4)? };
                let head = self.read(b, a, 4)?;
                let null = if self.model == Model::M68060 { head & 0xFF00 == 0 } else { head >> 24 == 0 };
                let size = match self.model {
                    Model::M68060 => 12,
                    _ if null => 4,
                    _ => (head >> 16 & 0xFF) + 4,
                };
                if up {
                    self.a[y] = a.wrapping_add(size);
                }
                let f = self.fpu.as_mut().unwrap();
                if null {
                    **f = Fpu::new();
                } else {
                    f.used = true;
                }
                self.prefetch(b)
            }
            _ => self.illegal(b),
        }
    }

    fn fpu_general<B: Bus>(&mut self, b: &mut B) -> Res<()> {
        let start = self.start;
        let w = self.ext(b)?;
        self.fpu.as_mut().unwrap().used = true;
        let (mode, y) = (self.ir >> 3 & 7, (self.ir & 7) as usize);
        let (src, dst, op) = ((w >> 10 & 7) as usize, (w >> 7 & 7) as usize, w & 0x7F);
        match w >> 13 {
            0 | 2 => {
                self.fpu.as_mut().unwrap().address = start;
                if w >> 13 == 2 && src == 7 {
                    // FMOVECR
                    let f = self.fpu.as_mut().unwrap();
                    let mut c = f.context();
                    let v = constant(op).rounded(&mut c);
                    f.fp[dst] = v;
                    f.flags(c.flags);
                    f.codes(v);
                    self.n20(b, 29);
                    return self.prefetch(b);
                }
                let mut c = self.fpu.as_ref().unwrap().context();
                let v = if w >> 13 == 0 { self.fpu.as_ref().unwrap().fp[src] } else { self.fpu_load(b, mode, y, src, &mut c)? };
                self.fpu_operate(b, op, v, dst, c)?;
                self.prefetch(b)
            }
            3 => {
                // FMOVE to memory or a data register.
                self.fpu.as_mut().unwrap().address = start;
                let v = self.fpu.as_ref().unwrap().fp[dst];
                let mut c = self.fpu.as_ref().unwrap().context();
                let k = if src == 7 { self.d[(w >> 4 & 7) as usize] as i32 } else { op as i32 };
                self.fpu_store(b, mode, y, src, v, &mut c, k << 25 >> 25)?;
                self.fpu.as_mut().unwrap().flags(c.flags);
                self.n20(b, 30);
                self.prefetch(b)
            }
            4 | 5 => {
                // The control registers.
                let list = w >> 10 & 7;
                let n = list.count_ones();
                let store = w >> 13 == 5;
                if mode <= 1 || mode == 7 && y == 4 {
                    for i in [4, 2, 1] {
                        if list & i == 0 {
                            continue;
                        }
                        if store {
                            let v = self.fpu_control(i);
                            if mode == 0 { self.d[y] = v } else { self.a[y] = v }
                        } else {
                            let v = match mode {
                                0 => self.d[y],
                                1 => self.a[y],
                                _ => self.ext32(b)?,
                            };
                            self.set_fpu_control(i, v);
                        }
                    }
                    return self.prefetch(b);
                }
                let mut a = match mode {
                    4 => {
                        self.a[y] = self.a[y].wrapping_sub(4 * n);
                        self.a[y]
                    }
                    3 => {
                        let a = self.a[y];
                        self.a[y] = a.wrapping_add(4 * n);
                        a
                    }
                    _ => self.address(b, mode, y, 4)?,
                };
                for i in [4, 2, 1] {
                    if list & i == 0 {
                        continue;
                    }
                    if store {
                        let v = self.fpu_control(i);
                        self.write(b, a, 4, v)?;
                    } else {
                        let v = self.read(b, a, 4)?;
                        self.set_fpu_control(i, v);
                    }
                    a = a.wrapping_add(4);
                }
                self.prefetch(b)
            }
            6 | 7 => {
                // FMOVEM
                let store = w >> 13 == 7;
                let list = if w & 0x800 != 0 { self.d[(w >> 4 & 7) as usize] as u8 } else { w as u8 };
                let n = list.count_ones();
                let mut a = match mode {
                    4 => {
                        self.a[y] = self.a[y].wrapping_sub(12 * n);
                        self.a[y]
                    }
                    3 => {
                        let a = self.a[y];
                        self.a[y] = a.wrapping_add(12 * n);
                        a
                    }
                    _ => self.address(b, mode, y, 4)?,
                };
                for i in 0..8 {
                    // (For -(An) the list's the other way up.)
                    let bit = if mode == 4 { i } else { 7 - i };
                    if list >> bit & 1 == 0 {
                        continue;
                    }
                    if store {
                        let v = self.fpu.as_ref().unwrap().fp[i].to_words();
                        for (k, w) in v.iter().enumerate() {
                            self.write(b, a.wrapping_add(k as u32 * 4), 4, *w)?;
                        }
                    } else {
                        let mut v = [0; 3];
                        for (k, w) in v.iter_mut().enumerate() {
                            *w = self.read(b, a.wrapping_add(k as u32 * 4), 4)?;
                        }
                        self.fpu.as_mut().unwrap().fp[i] = Ext::from_words(v[0], v[1], v[2]);
                    }
                    a = a.wrapping_add(12);
                }
                self.prefetch(b)
            }
            _ => self.illegal(b),
        }
    }

    fn fpu_control(&self, i: u16) -> u32 {
        let f = self.fpu.as_ref().unwrap();
        match i {
            4 => f.control,
            2 => f.status,
            _ => f.address,
        }
    }
    fn set_fpu_control(&mut self, i: u16, v: u32) {
        let f = self.fpu.as_mut().unwrap();
        match i {
            4 => f.control = v & 0xFFF0,
            2 => f.status = v & 0x0FFF_FFF8,
            _ => f.address = v,
        }
    }

    fn fpu_load<B: Bus>(&mut self, b: &mut B, mode: u16, y: usize, kind: usize, c: &mut Context) -> Res<Ext> {
        let size = SIZES[kind];
        let mut v = [0u32; 3];
        let words = size.div_ceil(4) as usize;
        if mode == 0 {
            if size > 4 {
                return self.illegal(b).and(Err(Fault));
            }
            v[0] = self.d[y];
        } else if mode == 7 && y == 4 {
            if size < 4 {
                v[0] = self.ext(b)? as u32;
            } else {
                for w in v.iter_mut().take(words) {
                    *w = self.ext32(b)?;
                }
            }
        } else {
            let a = match mode {
                1 => return self.illegal(b).and(Err(Fault)),
                3 | 4 => {
                    let n = step_size(size, y);
                    if mode == 3 {
                        let a = self.a[y];
                        self.a[y] = a.wrapping_add(n);
                        a
                    } else {
                        self.a[y] = self.a[y].wrapping_sub(n);
                        self.a[y]
                    }
                }
                _ => self.address(b, mode, y, size)?,
            };
            if size < 4 {
                v[0] = self.read(b, a, size)?;
            } else {
                for (i, w) in v.iter_mut().enumerate().take(words) {
                    *w = self.read(b, a.wrapping_add(i as u32 * 4), 4)?;
                }
            }
        }
        Ok(match kind {
            0 => Ext::from_i32(v[0] as i32),
            1 => Ext::from_f32_bits(v[0]),
            2 => Ext::from_words(v[0], v[1], v[2]),
            3 => unpack(v, c),
            4 => Ext::from_i32(v[0] as i16 as i32),
            5 => Ext::from_f64(f64::from_bits((v[0] as u64) << 32 | v[1] as u64)),
            6 => Ext::from_i32(v[0] as i8 as i32),
            _ => Ext::ZERO,
        })
    }

    #[allow(clippy::too_many_arguments)]
    fn fpu_store<B: Bus>(&mut self, b: &mut B, mode: u16, y: usize, kind: usize, v: Ext, c: &mut Context, k: i32) -> Res<()> {
        let size = SIZES[kind];
        if v.is_signalling() {
            c.flags |= x::SNAN;
        }
        let w: [u32; 3] = match kind {
            0 => [v.to_int(c, 32) as u32, 0, 0],
            1 => [v.to_f32_bits(c), 0, 0],
            2 => v.to_words(),
            3 | 7 => pack(v, k, c),
            4 => [v.to_int(c, 16) as u32 & 0xFFFF, 0, 0],
            5 => {
                let d = v.to_f64_bits(c);
                [(d >> 32) as u32, d as u32, 0]
            }
            _ => [v.to_int(c, 8) as u32 & 0xFF, 0, 0],
        };
        if mode == 0 {
            if size > 4 {
                return self.illegal(b).and(Err(Fault));
            }
            let m = u32::MAX >> (32 - size * 8);
            self.d[y] = self.d[y] & !m | w[0] & m;
            return Ok(());
        }
        let a = match mode {
            3 => {
                let a = self.a[y];
                self.a[y] = a.wrapping_add(step_size(size, y));
                a
            }
            4 => {
                self.a[y] = self.a[y].wrapping_sub(step_size(size, y));
                self.a[y]
            }
            _ => self.address(b, mode, y, size)?,
        };
        if size < 4 {
            return self.write(b, a, size, w[0]);
        }
        for (i, w) in w.iter().enumerate().take(size as usize / 4) {
            self.write(b, a.wrapping_add(i as u32 * 4), 4, *w)?;
        }
        Ok(())
    }

    fn fpu_operate<B: Bus>(&mut self, b: &mut B, op: u16, v: Ext, dst: usize, mut c: Context) -> Res<()> {
        let f = self.fpu.as_mut().unwrap();
        // The 68040's forms that round to single or double whatever the control register says.
        let mut op = op;
        if op & 0x40 != 0 && self.model >= Model::M68040 {
            c.bits = if op & 4 != 0 { 53 } else { 24 };
            op = match op & !4 {
                0x40 => 0,
                0x41 => 4,
                0x58 => 0x18,
                0x5A => 0x1A,
                0x60 => 0x20,
                0x62 => 0x22,
                0x63 => 0x23,
                0x68 => 0x28,
                _ => op & !4 & 0x3F,
            };
        }
        let d = f.fp[dst];
        let mut clocks = 40;
        let quiet = |c: &mut Context, v: Ext| {
            if v.is_signalling() {
                c.flags |= x::SNAN;
                return Ext { mantissa: v.mantissa | 1 << 62, ..v };
            }
            v
        };
        let r = match op {
            0x00 => quiet(&mut c, v).rounded(&mut c),
            0x01 => quiet(&mut c, v).round_int(&mut c, { f.context().round }),
            0x03 => quiet(&mut c, v).round_int(&mut c, Round::Zero),
            0x04 | 0x05 => {
                clocks = 105;
                x::sqrt(v, &mut c)
            }
            0x18 => quiet(&mut c, v).abs().rounded(&mut c),
            0x1A => quiet(&mut c, v).neg().rounded(&mut c),
            0x1E => {
                if v.is_infinite() {
                    x::invalid(&mut c)
                } else if v.is_zero() || v.is_nan() {
                    quiet(&mut c, v)
                } else {
                    Ext::from_i32(x::exponent_of(v))
                }
            }
            0x1F => {
                if v.is_infinite() {
                    x::invalid(&mut c)
                } else if v.is_zero() || v.is_nan() {
                    quiet(&mut c, v)
                } else {
                    x::mantissa_of(v)
                }
            }
            0x20 | 0x24 => {
                clocks = 100;
                if op == 0x24 {
                    c.bits = 24;
                }
                x::div(d, v, &mut c)
            }
            0x21 | 0x25 => {
                clocks = 90;
                let (r, q) = x::remainder(d, v, op == 0x25, &mut c);
                f.status = f.status & 0xFF00_FFFF | q << 16;
                r
            }
            0x22 => x::add(d, v, &mut c),
            0x23 | 0x27 => {
                clocks = 60;
                if op == 0x27 {
                    c.bits = 24;
                }
                x::mul(d, v, &mut c)
            }
            0x26 => {
                let by = v.to_int(&mut Context { round: Round::Zero, flags: 0, ..c }, 32);
                if d.is_nan() || v.is_nan() {
                    x::add(d, v, &mut c)
                } else if v.is_infinite() {
                    x::invalid(&mut c)
                } else {
                    x::scale(d, by, &mut c)
                }
            }
            0x28 => x::sub(d, v, &mut c),
            0x30..=0x37 => {
                // FSINCOS: the cosine goes in another register.
                clocks = 400;
                let cos = function(0x1D, v, &mut c).unwrap();
                f.fp[(op & 7) as usize] = cos;
                function(0x0E, v, &mut c).unwrap()
            }
            0x38 => {
                // FCMP
                if d.is_signalling() || v.is_signalling() {
                    c.flags |= x::SNAN;
                }
                f.flags(c.flags);
                let codes = match x::compare(d, v) {
                    None => 1 << 24,
                    Some(0) => 1 << 26 | (d.negative as u32) << 27,
                    Some(-1) => 1 << 27,
                    _ => 0,
                };
                f.status = f.status & 0x00FF_FFFF | codes;
                self.n20(b, 30);
                return Ok(());
            }
            0x3A => {
                // FTST
                let v = quiet(&mut c, v);
                f.flags(c.flags);
                f.codes(v);
                self.n20(b, 30);
                return Ok(());
            }
            _ => match function(op, v, &mut c) {
                Some(r) => {
                    clocks = 400;
                    r
                }
                None => return self.illegal(b).and(Err(Fault)),
            },
        };
        f.fp[dst] = r;
        f.flags(c.flags);
        f.codes(r);
        self.n20(b, clocks);
        Ok(())
    }
}

fn step_size(size: u32, r: usize) -> u32 {
    if size == 1 && r == 7 { 2 } else { size }
}

/// Packed decimal: a sign, three digits of exponent, and seventeen of mantissa.
fn unpack(w: [u32; 3], c: &mut Context) -> Ext {
    let negative = w[0] >> 31 != 0;
    if w[0] >> 16 & 0x7FFF == 0x7FFF {
        return Ext { negative, exponent: 0x7FFF, mantissa: (w[1] as u64) << 32 | w[2] as u64 };
    }
    let mut digits = (w[0] & 15) as u64;
    for v in [w[1], w[2]] {
        for i in (0..8).rev() {
            digits = digits * 10 + (v >> (4 * i) & 15) as u64;
        }
    }
    let e = ((w[0] >> 24 & 15) * 100 + (w[0] >> 20 & 15) * 10 + (w[0] >> 16 & 15)) as i32;
    let e = if w[0] >> 30 & 1 != 0 { -e } else { e };
    let at = c.flags;
    let v = x::from_decimal(negative, digits, e - 16, c);
    if c.flags & x::INEX2 != 0 {
        c.flags = at | x::INEX1;
    }
    v
}
fn pack(v: Ext, k: i32, c: &mut Context) -> [u32; 3] {
    let sign = (v.negative as u32) << 31;
    if v.exponent == 0x7FFF {
        let w = v.to_words();
        return [sign | 0x7FFF_0000, w[1], w[2]];
    }
    if v.is_zero() {
        return [sign, 0, 0];
    }
    // `k` is how many digits; or if it's not positive, how many after the point.
    let digits = if k > 0 {
        if k > 17 {
            c.flags |= x::OPERR | x::INEX2;
        }
        k.min(17)
    } else {
        let (_, power) = x::to_decimal(v, 17, &mut Context { flags: 0, ..*c });
        (power + 1 - k).clamp(1, 17)
    };
    let (mut n, mut e) = x::to_decimal(v, digits as u32, c);
    n *= 10u64.pow(17 - digits as u32);
    let e_negative = e < 0;
    e = e.abs();
    if e > 999 {
        c.flags |= x::OPERR;
    }
    let mut w = [0u32; 3];
    for i in 0..8 {
        w[2] |= ((n % 10) as u32) << (4 * i);
        n /= 10;
    }
    for i in 0..8 {
        w[1] |= ((n % 10) as u32) << (4 * i);
        n /= 10;
    }
    let e = e as u32;
    w[0] = sign | (e_negative as u32) << 30 | (e / 100 % 10) << 24 | (e / 10 % 10) << 20 | (e % 10) << 16 | (e / 1000) << 12 | n as u32;
    w
}
