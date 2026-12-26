//! What each instruction does.

use super::*;

/// An operand's size in bits, as a mask.
#[inline(always)]
fn mask(size: u32) -> u32 {
    match size {
        1 => 0xFF,
        2 => 0xFFFF,
        _ => 0xFFFF_FFFF,
    }
}
#[inline(always)]
fn top(size: u32) -> u32 {
    1 << (size * 8 - 1)
}
#[inline(always)]
fn extend(v: u32, size: u32) -> u32 {
    match size {
        1 => v as u8 as i8 as u32,
        2 => v as u16 as i16 as u32,
        _ => v,
    }
}
fn step_of(size: u32, r: usize) -> u32 {
    if size == 1 && r == 7 { 2 } else { size }
}

/// Where an operand is.
#[derive(Clone, Copy, PartialEq)]
enum At {
    D(usize),
    A(usize),
    Memory(u32),
    Immediate,
}

impl Cpu {
    // MARK: Flags

    #[inline(always)]
    fn logic(&mut self, v: u32, size: u32) {
        self.n = v & top(size) != 0;
        self.z = v & mask(size) == 0;
        (self.v, self.c) = (false, false);
    }
    #[inline(always)]
    fn add(&mut self, s: u32, d: u32, size: u32) -> u32 {
        let r = d.wrapping_add(s) & mask(size);
        let (s, d) = (s & mask(size), d & mask(size));
        self.c = r < d;
        self.x = self.c;
        self.v = (s ^ r) & (d ^ r) & top(size) != 0;
        self.n = r & top(size) != 0;
        self.z = r == 0;
        r
    }
    #[inline(always)]
    fn compare(&mut self, s: u32, d: u32, size: u32) -> u32 {
        let (s, d) = (s & mask(size), d & mask(size));
        let r = d.wrapping_sub(s) & mask(size);
        self.c = s > d;
        self.v = (s ^ d) & (r ^ d) & top(size) != 0;
        self.n = r & top(size) != 0;
        self.z = r == 0;
        r
    }
    #[inline(always)]
    fn sub(&mut self, s: u32, d: u32, size: u32) -> u32 {
        let r = self.compare(s, d, size);
        self.x = self.c;
        r
    }
    fn addx(&mut self, s: u32, d: u32, size: u32) -> u32 {
        let (s, d) = (s & mask(size), d & mask(size));
        let r = d as u64 + s as u64 + self.x as u64;
        let v = r as u32 & mask(size);
        self.c = r > mask(size) as u64;
        self.x = self.c;
        self.v = (s ^ v) & (d ^ v) & top(size) != 0;
        self.n = v & top(size) != 0;
        self.z &= v == 0;
        v
    }
    fn subx(&mut self, s: u32, d: u32, size: u32) -> u32 {
        let (s, d) = (s & mask(size), d & mask(size));
        let r = (d as u64).wrapping_sub(s as u64).wrapping_sub(self.x as u64);
        let v = r as u32 & mask(size);
        self.c = r >> 63 != 0;
        self.x = self.c;
        self.v = (s ^ d) & (v ^ d) & top(size) != 0;
        self.n = v & top(size) != 0;
        self.z &= v == 0;
        v
    }
    fn abcd(&mut self, s: u32, d: u32) -> u32 {
        let lo = (s & 15) + (d & 15) + self.x as u32;
        let hi = (s & 0xF0) + (d & 0xF0);
        let plain = hi + lo;
        let mut r = plain + if lo > 9 { 6 } else { 0 };
        self.c = r & 0x3F0 > 0x90;
        if self.c {
            r += 0x60;
        }
        self.x = self.c;
        self.v = plain & 0x80 == 0 && r & 0x80 != 0;
        self.n = r & 0x80 != 0;
        self.z &= r & 0xFF == 0;
        r & 0xFF
    }
    fn sbcd(&mut self, s: u32, d: u32) -> u32 {
        let x = self.x as u32;
        let lo = (d & 15).wrapping_sub(s & 15).wrapping_sub(x);
        let hi = (d & 0xF0).wrapping_sub(s & 0xF0);
        let plain = hi.wrapping_add(lo);
        let mut r = plain;
        let mut six = 0;
        if lo & 0xF0 != 0 {
            r = r.wrapping_sub(6);
            six = 6;
        }
        if d.wrapping_sub(s).wrapping_sub(x) & 0x100 != 0 {
            r = r.wrapping_sub(0x60);
        }
        self.c = d.wrapping_sub(s).wrapping_sub(six).wrapping_sub(x) & 0x300 > 0xFF;
        self.x = self.c;
        self.v = plain & 0x80 != 0 && r & 0x80 == 0;
        self.n = r & 0x80 != 0;
        self.z &= r & 0xFF == 0;
        r & 0xFF
    }

    #[inline(always)]
    fn condition(&self, c: u16) -> bool {
        match c & 15 {
            0 => true,
            1 => false,
            2 => !self.c && !self.z,
            3 => self.c || self.z,
            4 => !self.c,
            5 => self.c,
            6 => !self.z,
            7 => self.z,
            8 => !self.v,
            9 => self.v,
            10 => !self.n,
            11 => self.n,
            12 => self.n == self.v,
            13 => self.n != self.v,
            14 => !self.z && self.n == self.v,
            _ => self.z || self.n != self.v,
        }
    }

    // MARK: Addresses

    fn change(&mut self, r: usize, v: u32) {
        if self.undone < 2 {
            self.undo[self.undone as usize] = (r as u8, self.a[r]);
            self.undone += 1;
        }
        self.a[r] = v;
    }

    /// The address with an index, from its extension word (or several, on a 68020).
    fn indexed<B: Bus>(&mut self, b: &mut B, base: u32) -> Res<u32> {
        let w = self.ext(b)?;
        self.index(b, base, w)
    }
    fn index<B: Bus>(&mut self, b: &mut B, base: u32, w: u16) -> Res<u32> {
        let r = (w >> 12 & 7) as usize;
        let i = if w & 0x8000 != 0 { self.a[r] } else { self.d[r] };
        let i = if w & 0x800 != 0 { i } else { i as u16 as i16 as u32 };
        if !self.is_020() {
            return Ok(base.wrapping_add(w as u8 as i8 as u32).wrapping_add(i));
        }
        let i = i << (w >> 9 & 3);
        if w & 0x100 == 0 {
            self.n20(b, 2);
            return Ok(base.wrapping_add(w as u8 as i8 as u32).wrapping_add(i));
        }
        self.n20(b, 5);
        let base = if w & 0x80 != 0 { 0 } else { base };
        let i = if w & 0x40 != 0 { 0 } else { i };
        let displacement = match w >> 4 & 3 {
            2 => self.ext(b)? as i16 as u32,
            3 => self.ext32(b)?,
            _ => 0,
        };
        let which = w & 7;
        if which == 0 {
            return Ok(base.wrapping_add(displacement).wrapping_add(i));
        }
        let after = which & 4 != 0;
        let at = base.wrapping_add(displacement).wrapping_add(if after { 0 } else { i });
        let v = self.read(b, at, 4)?;
        let outer = match which & 3 {
            2 => self.ext(b)? as i16 as u32,
            3 => self.ext32(b)?,
            _ => 0,
        };
        Ok(v.wrapping_add(if after { i } else { 0 }).wrapping_add(outer))
    }

    /// The address of an operand in memory. `-(An)` takes two clocks, unless it's a MOVE's destination.
    pub(super) fn address<B: Bus>(&mut self, b: &mut B, mode: u16, r: usize, size: u32) -> Res<u32> {
        Ok(match mode {
            2 => self.a[r],
            3 => {
                let a = self.a[r];
                self.change(r, a.wrapping_add(step_of(size, r)));
                a
            }
            4 => {
                self.n(b, 2);
                let a = self.a[r].wrapping_sub(step_of(size, r));
                self.change(r, a);
                a
            }
            5 => {
                let d = self.ext(b)? as i16 as u32;
                self.a[r].wrapping_add(d)
            }
            6 => {
                self.n(b, 2);
                self.indexed(b, self.a[r])?
            }
            _ => match r {
                0 => self.ext(b)? as i16 as u32,
                1 => self.ext32(b)?,
                2 => {
                    let base = self.pc.wrapping_add(2);
                    base.wrapping_add(self.ext(b)? as i16 as u32)
                }
                3 => {
                    self.n(b, 2);
                    let base = self.pc.wrapping_add(2);
                    self.indexed(b, base)?
                }
                _ => return self.illegal(b).and(Err(Fault)),
            },
        })
    }

    /// Finds an operand and reads it.
    #[inline]
    fn operand<B: Bus>(&mut self, b: &mut B, mode: u16, r: usize, size: u32) -> Res<(At, u32)> {
        Ok(match mode {
            0 => (At::D(r), self.d[r] & mask(size)),
            1 => (At::A(r), self.a[r] & mask(size)),
            7 if r == 4 => {
                let v = if size == 4 { self.ext32(b)? } else { self.ext(b)? as u32 & mask(size) };
                (At::Immediate, v)
            }
            _ => {
                let a = self.address(b, mode, r, size)?;
                let v = self.read_operand(b, a, size, mode, r)?;
                (At::Memory(a), v)
            }
        })
    }
    #[inline(always)]
    fn read_operand<B: Bus>(&mut self, b: &mut B, a: u32, size: u32, mode: u16, r: usize) -> Res<u32> {
        if mode == 7 && r >= 2 {
            // Relative to PC, it's read as part of the program.
            return self.read_as(b, a, size, PROGRAM | (self.s as u8) << 2);
        }
        self.read(b, a, size)
    }
    fn source<B: Bus>(&mut self, b: &mut B, size: u32) -> Res<u32> {
        let (mode, r) = (self.ir >> 3 & 7, (self.ir & 7) as usize);
        Ok(self.operand(b, mode, r, size)?.1)
    }

    /// Puts an operand's new value back: in memory, after the next instruction's been fetched.
    #[inline]
    fn finish<B: Bus>(&mut self, b: &mut B, at: At, size: u32, v: u32) -> Res<()> {
        self.prefetch(b)?;
        self.put(b, at, size, v)
    }
    #[inline(always)]
    fn put<B: Bus>(&mut self, b: &mut B, at: At, size: u32, v: u32) -> Res<()> {
        match at {
            At::D(r) => self.set_d(r, size, v),
            At::A(r) => self.a[r] = v,
            At::Memory(a) => self.write_back(b, a, size, v)?,
            At::Immediate => {}
        }
        Ok(())
    }
    #[inline(always)]
    fn set_d(&mut self, r: usize, size: u32, v: u32) {
        self.d[r] = self.d[r] & !mask(size) | v & mask(size);
    }

    /// Whether an addressing mode's one of these: a bit for each of the twelve, Dn first.
    fn allowed(&self, modes: u16) -> bool {
        let (m, r) = (self.ir >> 3 & 7, self.ir & 7);
        let i = if m < 7 { m } else { 7 + r };
        i < 12 && modes >> i & 1 != 0
    }

    // MARK: Decoding

    pub(super) fn execute<B: Bus>(&mut self, b: &mut B) -> Res<()> {
        let op = self.ir;
        let y = (op & 7) as usize;
        let x = (op >> 9 & 7) as usize;
        match op >> 12 {
            0 => self.group_0(b),
            1..=3 => self.move_(b),
            4 => self.group_4(b),
            5 => self.group_5(b),
            6 => self.branch(b),
            7 => {
                if op & 0x100 != 0 {
                    return self.illegal(b);
                }
                let v = op as u8 as i8 as u32;
                self.d[x] = v;
                self.logic(v, 4);
                self.prefetch(b)
            }
            8 => match op >> 6 & 7 {
                3 => self.divide_word(b, false),
                7 => self.divide_word(b, true),
                4 if op >> 4 & 3 == 0 => self.decimal(b, true),
                5 | 6 if op >> 4 & 3 == 0 && self.is_020() => self.pack(b),
                _ => self.logical(b, |d, s| d | s),
            },
            9 | 13 => {
                let add = op >> 12 == 13;
                match op >> 6 & 7 {
                    3 | 7 => {
                        let size = if op & 0x100 != 0 { 4 } else { 2 };
                        let v = extend(self.source(b, size)?, size);
                        let short = size == 2 || self.short_long();
                        self.prefetch(b)?;
                        self.n(b, if short { 4 } else { 2 });
                        self.a[x] = if add { self.a[x].wrapping_add(v) } else { self.a[x].wrapping_sub(v) };
                        Ok(())
                    }
                    4..=6 if op >> 4 & 3 == 0 => {
                        let size = 1 << (op >> 6 & 3);
                        let f = if add { Self::addx } else { Self::subx };
                        if op & 8 == 0 {
                            let r = f(self, self.d[y], self.d[x], size);
                            self.prefetch(b)?;
                            if size == 4 {
                                self.n(b, 4);
                            }
                            self.set_d(x, size, r);
                            return Ok(());
                        }
                        self.n(b, 2);
                        let (s, _) = self.down(b, y, size)?;
                        let (d, a) = self.down(b, x, size)?;
                        let r = f(self, s, d, size);
                        if size == 4 && !self.is_020() {
                            self.write(b, a.wrapping_add(2), 2, r & 0xFFFF)?;
                            self.prefetch(b)?;
                            return self.write(b, a, 2, r >> 16);
                        }
                        self.prefetch(b)?;
                        self.write(b, a, size, r)
                    }
                    _ => self.arithmetic(b, add),
                }
            }
            11 => match op >> 6 & 7 {
                3 | 7 => {
                    let size = if op & 0x100 != 0 { 4 } else { 2 };
                    let v = extend(self.source(b, size)?, size);
                    self.compare(v, self.a[x], 4);
                    self.prefetch(b)?;
                    self.n(b, 2);
                    Ok(())
                }
                0..=2 => {
                    let size = 1 << (op >> 6 & 3);
                    if size == 1 && op >> 3 & 7 == 1 {
                        return self.illegal(b);
                    }
                    let v = self.source(b, size)?;
                    self.compare(v, self.d[x], size);
                    self.prefetch(b)?;
                    if size == 4 {
                        self.n(b, 2);
                    }
                    Ok(())
                }
                _ => {
                    let size = 1 << (op >> 6 & 3);
                    if op >> 3 & 7 == 1 {
                        // CMPM
                        let s = self.up(b, y, size)?;
                        let d = self.up(b, x, size)?;
                        self.compare(s, d, size);
                        return self.prefetch(b);
                    }
                    if !self.allowed(0x1FD) {
                        return self.illegal(b);
                    }
                    let (at, d) = self.operand(b, op >> 3 & 7, y, size)?;
                    let r = d ^ self.d[x] & mask(size);
                    self.logic(r, size);
                    self.finish(b, at, size, r)?;
                    if size == 4 && matches!(at, At::D(_)) {
                        self.n(b, 4);
                    }
                    Ok(())
                }
            },
            12 => match op >> 6 & 7 {
                3 | 7 => {
                    if !self.allowed(0xFFD) {
                        return self.illegal(b);
                    }
                    let signed = op & 0x100 != 0;
                    let s = self.source(b, 2)?;
                    let d = self.d[x] & 0xFFFF;
                    let r = if signed { extend(s, 2).wrapping_mul(extend(d, 2)) } else { s * d };
                    let ones = if signed { (s << 1 ^ s) & 0xFFFF } else { s }.count_ones();
                    self.logic(r, 4);
                    self.prefetch(b)?;
                    self.n(b, 34 + 2 * ones);
                    self.n20(b, 25);
                    self.d[x] = r;
                    Ok(())
                }
                4 if op >> 4 & 3 == 0 => self.decimal(b, false),
                5 | 6 if op >> 3 & 7 <= 1 && !(op >> 6 & 7 == 6 && op >> 3 & 7 == 0) => {
                    // EXG
                    match op >> 3 & 31 {
                        0b01000 => self.d.swap(x, y),
                        0b01001 => self.a.swap(x, y),
                        _ => std::mem::swap(&mut self.d[x], &mut self.a[y]),
                    }
                    self.prefetch(b)?;
                    self.n(b, 2);
                    Ok(())
                }
                _ => self.logical(b, |d, s| d & s),
            },
            14 => self.shift(b),
            15 => self.group_f(b),
            _ => self.illegal(b),
        }
    }

    /// Whether the source of a long operation is a register or immediate, which take two clocks more.
    fn short_long(&self) -> bool {
        matches!(self.ir >> 3 & 7, 0 | 1) || self.ir & 0x3F == 0x3C
    }

    fn down<B: Bus>(&mut self, b: &mut B, r: usize, size: u32) -> Res<(u32, u32)> {
        let a = self.a[r].wrapping_sub(step_of(size, r));
        if size == 4 && !self.is_020() {
            // The low word first.
            self.a[r] = self.a[r].wrapping_sub(2);
            let lo = self.read(b, a.wrapping_add(2), 2)?;
            self.a[r] = a;
            return Ok((self.read(b, a, 2)? << 16 | lo, a));
        }
        self.change(r, a);
        Ok((self.read(b, a, size)?, a))
    }
    fn up<B: Bus>(&mut self, b: &mut B, r: usize, size: u32) -> Res<u32> {
        let a = self.a[r];
        self.change(r, a.wrapping_add(step_of(size, r)));
        self.read(b, a, size)
    }

    /// ADD and SUB.
    fn arithmetic<B: Bus>(&mut self, b: &mut B, add: bool) -> Res<()> {
        let op = self.ir;
        let (x, y) = ((op >> 9 & 7) as usize, (op & 7) as usize);
        let size = 1 << (op >> 6 & 3);
        let f = if add { Self::add } else { Self::sub };
        if op & 0x100 == 0 {
            if size == 1 && op >> 3 & 7 == 1 || !self.allowed(0xFFF) {
                return self.illegal(b);
            }
            let s = self.source(b, size)?;
            let r = f(self, s, self.d[x], size);
            let short = self.short_long();
            self.prefetch(b)?;
            if size == 4 {
                self.n(b, if short { 4 } else { 2 });
            }
            self.set_d(x, size, r);
            return Ok(());
        }
        if !self.allowed(0x1FC) {
            return self.illegal(b);
        }
        let (at, d) = self.operand(b, op >> 3 & 7, y, size)?;
        let r = f(self, self.d[x], d, size);
        self.finish(b, at, size, r)
    }

    /// AND and OR.
    fn logical<B: Bus>(&mut self, b: &mut B, f: fn(u32, u32) -> u32) -> Res<()> {
        let op = self.ir;
        let (x, y) = ((op >> 9 & 7) as usize, (op & 7) as usize);
        let size = 1 << (op >> 6 & 3);
        if op & 0x100 == 0 {
            if !self.allowed(0xFFD) {
                return self.illegal(b);
            }
            let s = self.source(b, size)?;
            let r = f(self.d[x], s) & mask(size);
            self.logic(r, size);
            let short = self.short_long();
            self.prefetch(b)?;
            if size == 4 {
                self.n(b, if short { 4 } else { 2 });
            }
            self.set_d(x, size, r);
            return Ok(());
        }
        if !self.allowed(0x1FC) {
            return self.illegal(b);
        }
        let (at, d) = self.operand(b, op >> 3 & 7, y, size)?;
        let r = f(d, self.d[x]) & mask(size);
        self.logic(r, size);
        self.finish(b, at, size, r)
    }

    /// ABCD and SBCD.
    fn decimal<B: Bus>(&mut self, b: &mut B, sub: bool) -> Res<()> {
        let (x, y) = ((self.ir >> 9 & 7) as usize, (self.ir & 7) as usize);
        let f = if sub { Self::sbcd } else { Self::abcd };
        if self.ir & 8 == 0 {
            let r = f(self, self.d[y] & 0xFF, self.d[x] & 0xFF);
            self.prefetch(b)?;
            self.n(b, 2);
            self.n20(b, 2);
            self.set_d(x, 1, r);
            return Ok(());
        }
        self.n(b, 2);
        let (s, _) = self.down(b, y, 1)?;
        let (d, a) = self.down(b, x, 1)?;
        let r = f(self, s, d);
        self.prefetch(b)?;
        self.write(b, a, 1, r)
    }

    fn pack<B: Bus>(&mut self, b: &mut B) -> Res<()> {
        let op = self.ir;
        let (x, y) = ((op >> 9 & 7) as usize, (op & 7) as usize);
        let pack = op >> 6 & 7 == 5;
        let adjust = self.ext(b)?;
        let memory = op & 8 != 0;
        let s = match (memory, pack) {
            (false, _) => self.d[y],
            (true, true) => {
                let lo = self.down(b, y, 1)?.0;
                self.down(b, y, 1)?.0 << 8 | lo
            }
            (true, false) => self.down(b, y, 1)?.0,
        } as u16;
        if pack {
            let v = s.wrapping_add(adjust);
            let v = (v >> 4 & 0xF0 | v & 15) as u32;
            if memory {
                let a = self.a[x].wrapping_sub(step_of(1, x));
                self.change(x, a);
                self.write(b, a, 1, v)?;
            } else {
                self.set_d(x, 1, v);
            }
        } else {
            let v = ((s << 4 & 0xF00 | s & 15).wrapping_add(adjust)) as u32;
            if memory {
                let a = self.a[x].wrapping_sub(2);
                self.change(x, a);
                self.write(b, a, 2, v)?;
            } else {
                self.set_d(x, 2, v);
            }
        }
        self.n20(b, 4);
        self.prefetch(b)
    }

    // MARK: MOVE

    fn move_<B: Bus>(&mut self, b: &mut B) -> Res<()> {
        let op = self.ir;
        let size = match op >> 12 {
            1 => 1,
            2 => 4,
            _ => 2,
        };
        let (mode, r) = (op >> 6 & 7, (op >> 9 & 7) as usize);
        if op >> 3 & 7 == 7 && op & 7 > 4 || mode == 7 && r > 1 || size == 1 && (op >> 3 & 7 == 1 || mode == 1) {
            return self.illegal(b);
        }
        let v = self.source(b, size)?;
        match mode {
            0 => {
                self.set_d(r, size, v);
                self.logic(v, size);
                self.prefetch(b)
            }
            1 => {
                self.a[r] = extend(v, size);
                self.prefetch(b)
            }
            2 | 3 => {
                let a = self.a[r];
                self.logic(v, size);
                self.write(b, a, size, v)?;
                if mode == 3 {
                    self.change(r, a.wrapping_add(step_of(size, r)));
                }
                self.prefetch(b)
            }
            4 => {
                self.logic(v, size);
                self.prefetch(b)?;
                let a = self.a[r].wrapping_sub(step_of(size, r));
                if size == 4 && !self.is_020() {
                    // (The low word first.)
                    self.a[r] = self.a[r].wrapping_sub(2);
                    self.write(b, self.a[r], 2, v & 0xFFFF)?;
                    self.a[r] = a;
                    return self.write(b, a, 2, v >> 16);
                }
                self.change(r, a);
                self.write(b, a, size, v)
            }
            7 if r == 1 && !self.short_long() && !self.is_020() => {
                // The address's second half is taken without waiting for what follows it.
                let h = self.ext(b)? as u32;
                let a = h << 16 | self.irc as u32;
                self.logic(v, size);
                self.write(b, a, size, v)?;
                self.ext(b)?;
                self.prefetch(b)
            }
            _ => {
                let a = self.address(b, mode, r, size)?;
                self.logic(v, size);
                self.write(b, a, size, v)?;
                self.prefetch(b)
            }
        }
    }

    // MARK: 0xxx: immediates, bits, MOVEP

    fn group_0<B: Bus>(&mut self, b: &mut B) -> Res<()> {
        let op = self.ir;
        let (mode, y) = (op >> 3 & 7, (op & 7) as usize);
        let kind = op >> 9 & 7;
        if op & 0x100 != 0 {
            if mode == 1 {
                return self.movep(b);
            }
            let n = self.d[kind as usize];
            return self.bit(b, op >> 6 & 3, n);
        }
        if kind == 4 {
            let n = self.ext(b)? as u32;
            return self.bit(b, op >> 6 & 3, n);
        }
        let s = op >> 6 & 3;
        if s == 3 {
            if !self.is_020() {
                return self.illegal(b);
            }
            return match kind {
                0..=2 => self.cmp2(b, 1 << kind),
                3 if self.model <= Model::M68020 => self.callm(b),
                5..=7 => self.cas(b, 1 << (kind - 5)),
                _ => self.illegal(b),
            };
        }
        let size = 1u32 << s;
        if kind == 7 {
            return if self.is_010() { self.moves(b, size) } else { self.illegal(b) };
        }
        if op & 0x3F == 0x3C && matches!(kind, 0 | 1 | 5) && size < 4 {
            if size == 2 && !self.s {
                return self.privileged(b);
            }
            let v = self.ext(b)?;
            self.n(b, 8);
            let now = if size == 1 { self.ccr() } else { self.sr() };
            let r = match kind {
                0 => now | v,
                1 => now & v,
                _ => now ^ v,
            };
            if size == 1 {
                self.set_ccr(r);
            } else {
                self.set_sr(r);
            }
            // What was read ahead is read again.
            self.irc = self.fetch(b, self.pc.wrapping_add(2))?;
            return self.prefetch(b);
        }
        // CMPI can be relative to PC on a 68020.
        if !self.allowed(if kind == 6 && self.is_020() { 0x7FD } else { 0x1FD }) {
            return self.illegal(b);
        }
        let v = if size == 4 { self.ext32(b)? } else { self.ext(b)? as u32 & mask(size) };
        let (at, d) = self.operand(b, mode, y, size)?;
        let long = size == 4 && matches!(at, At::D(_));
        let r = match kind {
            0 => d | v,
            1 => d & v,
            2 => self.sub(v, d, size),
            3 => self.add(v, d, size),
            5 => d ^ v,
            _ => {
                self.compare(v, d, size);
                self.prefetch(b)?;
                if long {
                    self.n(b, 2);
                }
                return Ok(());
            }
        };
        if matches!(kind, 0 | 1 | 5) {
            self.logic(r, size);
        }
        self.finish(b, at, size, r)?;
        if long {
            self.n(b, 4);
        }
        Ok(())
    }

    /// BTST, BCHG, BCLR and BSET.
    fn bit<B: Bus>(&mut self, b: &mut B, kind: u16, n: u32) -> Res<()> {
        let (mode, y) = (self.ir >> 3 & 7, (self.ir & 7) as usize);
        let dynamic = self.ir & 0x100 != 0;
        let modes = match (kind, dynamic) {
            (0, true) => 0xFFD,
            (0, false) => 0x7FD,
            _ => 0x1FD,
        };
        if !self.allowed(modes) {
            return self.illegal(b);
        }
        if mode == 0 {
            let bit = 1u32 << (n & 31);
            let v = self.d[y];
            self.z = v & bit == 0;
            self.prefetch(b)?;
            let high = (n & 31 > 15) as u32 * 2;
            match kind {
                0 => self.n(b, 2),
                1 => {
                    self.n(b, 2 + high);
                    self.d[y] = v ^ bit;
                }
                2 => {
                    self.n(b, 4 + high);
                    self.d[y] = v & !bit;
                }
                _ => {
                    self.n(b, 2 + high);
                    self.d[y] = v | bit;
                }
            }
            return Ok(());
        }
        let bit = 1u32 << (n & 7);
        let (at, v) = self.operand(b, mode, y, 1)?;
        self.z = v & bit == 0;
        if kind == 0 {
            self.prefetch(b)?;
            if at == At::Immediate {
                self.n(b, 2);
            }
            return Ok(());
        }
        let r = match kind {
            1 => v ^ bit,
            2 => v & !bit,
            _ => v | bit,
        };
        self.finish(b, at, 1, r)
    }

    fn movep<B: Bus>(&mut self, b: &mut B) -> Res<()> {
        if self.model == Model::M68060 {
            return self.unimplemented_integer(b);
        }
        let op = self.ir;
        let (x, y) = ((op >> 9 & 7) as usize, (op & 7) as usize);
        let a = self.a[y].wrapping_add(self.ext(b)? as i16 as u32);
        let n = if op & 0x40 != 0 { 4 } else { 2 };
        if op & 0x80 != 0 {
            for i in 0..n {
                self.write(b, a.wrapping_add(i * 2), 1, self.d[x] >> (8 * (n - 1 - i)) & 0xFF)?;
            }
        } else {
            let mut v = 0;
            for i in 0..n {
                v = v << 8 | self.read(b, a.wrapping_add(i * 2), 1)?;
            }
            self.set_d(x, n, v);
        }
        self.prefetch(b)
    }

    fn moves<B: Bus>(&mut self, b: &mut B, size: u32) -> Res<()> {
        if !self.allowed(0x1FC) {
            return self.illegal(b);
        }
        if !self.s {
            return self.privileged(b);
        }
        let w = self.ext(b)?;
        let r = (w >> 12 & 7) as usize;
        let (mode, y) = (self.ir >> 3 & 7, (self.ir & 7) as usize);
        let a = self.address(b, mode, y, size)?;
        if w & 0x800 != 0 {
            let v = if w & 0x8000 != 0 { self.a[r] } else { self.d[r] };
            let fc = self.dfc;
            self.write_as(b, a, size, v & mask(size), fc)?;
        } else {
            let v = self.read_as(b, a, size, self.sfc)?;
            if w & 0x8000 != 0 {
                self.a[r] = extend(v, size);
            } else {
                self.set_d(r, size, v);
            }
        }
        self.prefetch(b)
    }

    /// CMP2 and CHK2.
    fn cmp2<B: Bus>(&mut self, b: &mut B, size: u32) -> Res<()> {
        if !self.allowed(0x7E4) {
            return self.illegal(b);
        }
        if self.model == Model::M68060 {
            return self.unimplemented_integer(b);
        }
        let w = self.ext(b)?;
        let (mode, y) = (self.ir >> 3 & 7, (self.ir & 7) as usize);
        let a = self.address(b, mode, y, size)?;
        let lo = self.read_operand(b, a, size, mode, y)?;
        let hi = self.read_operand(b, a.wrapping_add(size), size, mode, y)?;
        let r = (w >> 12 & 7) as usize;
        let (v, lo, hi) = if w & 0x8000 != 0 { (self.a[r], extend(lo, size), extend(hi, size)) } else { (self.d[r] & mask(size), lo, hi) };
        self.z = v == lo || v == hi;
        // (Right for signed bounds and unsigned: it's a range that can wrap.)
        self.c = v.wrapping_sub(lo) & if w & 0x8000 != 0 { u32::MAX } else { mask(size) } > hi.wrapping_sub(lo) & if w & 0x8000 != 0 { u32::MAX } else { mask(size) };
        self.n20(b, 12);
        self.prefetch(b)?;
        if w & 0x800 != 0 && self.c {
            return self.trap(b, 6, true);
        }
        Ok(())
    }

    fn cas<B: Bus>(&mut self, b: &mut B, size: u32) -> Res<()> {
        if self.ir & 0x3F == 0x3C && size > 1 {
            if self.model == Model::M68060 {
                return self.unimplemented_integer(b);
            }
            // CAS2
            let (w1, w2) = (self.ext(b)?, self.ext(b)?);
            let at = |c: &Cpu, w: u16| if w & 0x8000 != 0 { c.a[(w >> 12 & 7) as usize] } else { c.d[(w >> 12 & 7) as usize] };
            let (a1, a2) = (at(self, w1), at(self, w2));
            let v1 = self.read(b, a1, size)?;
            let v2 = self.read(b, a2, size)?;
            let (c1, c2) = ((w1 & 7) as usize, (w2 & 7) as usize);
            self.compare(self.d[c1], v1, size);
            if self.z {
                self.compare(self.d[c2], v2, size);
            }
            if self.z {
                self.write(b, a1, size, self.d[(w1 >> 6 & 7) as usize] & mask(size))?;
                self.write(b, a2, size, self.d[(w2 >> 6 & 7) as usize] & mask(size))?;
            } else {
                self.set_d(c2, size, v2);
                self.set_d(c1, size, v1);
            }
            self.n20(b, 12);
            return self.prefetch(b);
        }
        if !self.allowed(0x1FC) {
            return self.illegal(b);
        }
        let w = self.ext(b)?;
        let (mode, y) = (self.ir >> 3 & 7, (self.ir & 7) as usize);
        let (at, v) = self.operand(b, mode, y, size)?;
        let c = (w & 7) as usize;
        self.compare(self.d[c], v, size);
        if self.z {
            self.put(b, at, size, self.d[(w >> 6 & 7) as usize] & mask(size))?;
        } else {
            self.set_d(c, size, v);
        }
        self.n20(b, 8);
        self.prefetch(b)
    }

    /// CALLM and RTM, which only the 68020 had: the simple sort, without access levels.
    fn callm<B: Bus>(&mut self, b: &mut B) -> Res<()> {
        self.illegal(b)
    }

    /// Instructions the 68060 leaves to software.
    fn unimplemented_integer<B: Bus>(&mut self, b: &mut B) -> Res<()> {
        self.exception(b, 61, self.start, None)
    }

    // MARK: 4xxx

    fn group_4<B: Bus>(&mut self, b: &mut B) -> Res<()> {
        let op = self.ir;
        let (mode, y) = (op >> 3 & 7, (op & 7) as usize);
        let x = (op >> 9 & 7) as usize;
        if op & 0x1C0 == 0x1C0 {
            if op & 0x38 == 0 && self.is_020() && x == 4 {
                // EXTB.L
                self.d[y] = self.d[y] as u8 as i8 as u32;
                self.logic(self.d[y], 4);
                return self.prefetch(b);
            }
            // LEA
            if !self.allowed(0x7E4) {
                return self.illegal(b);
            }
            let a = self.address(b, mode, y, 4)?;
            if mode == 6 || mode == 7 && y == 3 {
                self.n(b, 2);
            }
            self.a[x] = a;
            return self.prefetch(b);
        }
        if op & 0x140 == 0x100 {
            // CHK
            let size = match op >> 7 & 3 {
                3 => 2,
                2 if self.is_020() => 4,
                _ => return self.illegal(b),
            };
            if !self.allowed(0xFFD) {
                return self.illegal(b);
            }
            let s = extend(self.source(b, size)?, size) as i32;
            let d = extend(self.d[x], size) as i32;
            self.prefetch(b)?;
            self.z = d == 0;
            (self.v, self.c) = (false, false);
            self.n20(b, 6);
            if d > s {
                self.n(b, 4);
                self.n = d < 0;
                return self.trap(b, 6, true);
            }
            self.n(b, 6);
            if d < 0 {
                self.n = true;
                return self.trap(b, 6, true);
            }
            return Ok(());
        }
        if op & 0x100 != 0 {
            return self.illegal(b);
        }
        let size = 1u32 << (op >> 6 & 3);
        match op >> 8 & 15 {
            0 | 2 | 4 | 6 if op >> 6 & 3 != 3 => {
                // NEGX, CLR, NEG and NOT
                if !self.allowed(0x1FD) {
                    return self.illegal(b);
                }
                let kind = op >> 9 & 3;
                if kind == 1 && self.is_010() && mode != 0 {
                    // (Later ones don't read what they're about to clear.)
                    let a = self.address(b, mode, y, size)?;
                    self.logic(0, 4);
                    return self.finish(b, At::Memory(a), size, 0);
                }
                let (at, d) = self.operand(b, mode, y, size)?;
                let r = match kind {
                    0 => self.subx(d, 0, size),
                    1 => 0,
                    2 => self.sub(d, 0, size),
                    _ => !d & mask(size),
                };
                if kind & 1 != 0 {
                    self.logic(r, size);
                }
                self.finish(b, at, size, r)?;
                if size == 4 && matches!(at, At::D(_)) {
                    self.n(b, 2);
                }
                Ok(())
            }
            0 | 2 => {
                // MOVE from SR, and from CCR.
                let whole = op >> 8 & 15 == 0;
                if !self.allowed(0x1FD) || !whole && !self.is_010() {
                    return self.illegal(b);
                }
                if whole && self.is_010() && !self.s {
                    return self.privileged(b);
                }
                let v = if whole { self.sr() } else { self.ccr() } as u32;
                if mode == 0 {
                    self.prefetch(b)?;
                    self.n(b, 2);
                    self.set_d(y, 2, v);
                    return Ok(());
                }
                let at = if self.is_010() { At::Memory(self.address(b, mode, y, 2)?) } else { self.operand(b, mode, y, 2)?.0 };
                self.finish(b, at, 2, v)
            }
            4 | 6 => {
                // MOVE to CCR and to SR.
                if !self.allowed(0xFFD) {
                    return self.illegal(b);
                }
                let whole = op >> 8 & 15 == 6;
                if whole && !self.s {
                    return self.privileged(b);
                }
                let v = self.source(b, 2)? as u16;
                self.n(b, 4);
                if whole {
                    self.set_sr(v);
                    self.flowed = true;
                } else {
                    self.set_ccr(v);
                }
                self.irc = self.fetch(b, self.pc.wrapping_add(2))?;
                self.prefetch(b)
            }
            8 => match op >> 6 & 3 {
                0 if mode == 1 && self.is_020() => {
                    // LINK.L
                    let d = self.ext32(b)?;
                    self.link(b, y, d)
                }
                0 => {
                    // NBCD
                    if !self.allowed(0x1FD) {
                        return self.illegal(b);
                    }
                    let (at, d) = self.operand(b, mode, y, 1)?;
                    let r = self.sbcd(d, 0);
                    self.finish(b, at, 1, r)?;
                    if mode == 0 {
                        self.n(b, 2);
                    }
                    Ok(())
                }
                1 if mode == 0 => {
                    // SWAP
                    self.d[y] = self.d[y].rotate_left(16);
                    self.logic(self.d[y], 4);
                    self.prefetch(b)
                }
                1 if mode == 1 => {
                    if self.is_010() {
                        // BKPT: nothing answers it.
                        return self.illegal(b);
                    }
                    self.illegal(b)
                }
                1 => {
                    // PEA
                    if !self.allowed(0x7E4) {
                        return self.illegal(b);
                    }
                    let a = self.address(b, mode, y, 4)?;
                    if mode == 7 && y < 2 {
                        self.push32(b, a)?;
                        return self.prefetch(b);
                    }
                    if mode == 6 || mode == 7 && y == 3 {
                        self.n(b, 2);
                    }
                    self.prefetch(b)?;
                    self.push32(b, a)
                }
                s if mode == 0 => {
                    // EXT
                    if s == 2 {
                        self.set_d(y, 2, self.d[y] as u8 as i8 as u32);
                        self.logic(self.d[y], 2);
                    } else {
                        self.d[y] = self.d[y] as u16 as i16 as u32;
                        self.logic(self.d[y], 4);
                    }
                    self.prefetch(b)
                }
                _ => self.movem(b, false),
            },
            10 => {
                if op & 0xFF == 0xFC {
                    return self.illegal(b);
                }
                if op >> 6 & 3 == 3 {
                    // TAS
                    if !self.allowed(0x1FD) {
                        return self.illegal(b);
                    }
                    if mode == 0 {
                        let v = self.d[y];
                        self.logic(v, 1);
                        self.d[y] = v | 0x80;
                        return self.prefetch(b);
                    }
                    let (at, v) = self.operand(b, mode, y, 1)?;
                    self.logic(v, 1);
                    self.n(b, 2);
                    self.put(b, at, 1, v | 0x80)?;
                    return self.prefetch(b);
                }
                // TST
                if !self.allowed(if self.is_020() { 0xFFF } else { 0x1FD }) || size == 1 && mode == 1 {
                    return self.illegal(b);
                }
                let v = self.source(b, size)?;
                self.logic(v, size);
                self.prefetch(b)
            }
            12 => match op >> 6 & 3 {
                0 | 1 if self.is_020() => self.long_multiply(b),
                2 | 3 => self.movem(b, true),
                _ => self.illegal(b),
            },
            14 => match op >> 6 & 3 {
                1 => self.group_4e(b),
                2 => {
                    // JSR
                    if !self.allowed(0x7E4) {
                        return self.illegal(b);
                    }
                    let (to, back) = self.jump_target(b)?;
                    self.flowed = true;
                    if to & 1 != 0 {
                        return self.jump(b, to);
                    }
                    self.pc = to;
                    self.ir = self.fetch(b, to)?;
                    self.push32(b, back)?;
                    self.irc = self.fetch(b, to.wrapping_add(2))?;
                    Ok(())
                }
                3 => {
                    if !self.allowed(0x7E4) {
                        return self.illegal(b);
                    }
                    let (to, _) = self.jump_target(b)?;
                    self.jump(b, to)
                }
                _ => self.illegal(b),
            },
            _ => self.illegal(b),
        }
    }

    /// Where JMP or JSR goes, and what's after it. The words after it aren't fetched.
    fn jump_target<B: Bus>(&mut self, b: &mut B) -> Res<(u32, u32)> {
        let (mode, y) = (self.ir >> 3 & 7, (self.ir & 7) as usize);
        let after = self.pc.wrapping_add(4);
        Ok(match mode {
            2 => (self.a[y], self.pc.wrapping_add(2)),
            5 => {
                self.n(b, 2);
                (self.a[y].wrapping_add(self.irc as i16 as u32), after)
            }
            7 if y == 0 => {
                self.n(b, 2);
                (self.irc as i16 as u32, after)
            }
            7 if y == 1 => {
                let a = self.ext32_last(b)?;
                (a, self.pc.wrapping_add(4))
            }
            7 if y == 2 => {
                self.n(b, 2);
                (self.pc.wrapping_add(2).wrapping_add(self.irc as i16 as u32), after)
            }
            _ => {
                let base = if mode == 6 { self.a[y] } else { self.pc.wrapping_add(2) };
                if self.is_020() {
                    let a = self.indexed(b, base)?;
                    return Ok((a, self.pc.wrapping_add(2)));
                }
                self.n(b, 6);
                (self.index(b, base, self.irc)?, after)
            }
        })
    }
    fn ext32_last<B: Bus>(&mut self, b: &mut B) -> Res<u32> {
        let h = self.ext(b)? as u32;
        Ok(h << 16 | self.irc as u32)
    }

    fn link<B: Bus>(&mut self, b: &mut B, y: usize, d: u32) -> Res<()> {
        let v = if y == 7 && !self.is_020() { self.a[7].wrapping_sub(4) } else { self.a[y] };
        self.push32(b, v)?;
        self.a[y] = self.a[7];
        self.a[7] = self.a[7].wrapping_add(d);
        self.prefetch(b)
    }

    fn group_4e<B: Bus>(&mut self, b: &mut B) -> Res<()> {
        let op = self.ir;
        let y = (op & 7) as usize;
        match op >> 3 & 7 {
            0 | 1 => {
                self.n(b, 4);
                self.pc = self.pc.wrapping_add(2);
                self.exception(b, 32 + (op & 15) as u8, self.pc, None)
            }
            2 => {
                let d = self.ext(b)? as i16 as u32;
                self.link(b, y, d)
            }
            3 => {
                // UNLK
                let sp = self.a[y];
                let v = self.read(b, sp, 4)?;
                self.a[7] = sp.wrapping_add(4);
                self.a[y] = v;
                self.prefetch(b)
            }
            4 | 5 => {
                if !self.s {
                    return self.privileged(b);
                }
                if op & 8 != 0 {
                    self.a[y] = self.usp;
                } else {
                    self.usp = self.a[y];
                }
                self.prefetch(b)
            }
            6 => match y {
                0 => {
                    if !self.s {
                        return self.privileged(b);
                    }
                    b.reset();
                    self.n(b, 128);
                    self.n20(b, 512);
                    self.prefetch(b)
                }
                1 => self.prefetch(b),
                2 => {
                    // STOP
                    if !self.s {
                        return self.privileged(b);
                    }
                    let v = self.irc;
                    self.set_sr(v);
                    self.stopped = true;
                    self.pc = self.pc.wrapping_add(4);
                    b.idle(4);
                    self.ir = b.fetch(self.pc, false);
                    self.irc = b.fetch(self.pc.wrapping_add(2), false);
                    self.ipl = b.ipl();
                    Ok(())
                }
                3 => self.rte(b),
                4 if self.is_010() => {
                    // RTD
                    let d = self.irc as i16 as u32;
                    let to = self.read(b, self.a[7], 4)?;
                    self.a[7] = self.a[7].wrapping_add(4).wrapping_add(d);
                    self.jump(b, to)
                }
                5 => {
                    let to = self.read(b, self.a[7], 4)?;
                    self.a[7] = self.a[7].wrapping_add(4);
                    self.jump(b, to)
                }
                6 => {
                    self.prefetch(b)?;
                    if self.v {
                        return self.trap(b, 7, true);
                    }
                    Ok(())
                }
                7 => {
                    // RTR
                    let sp = self.a[7];
                    let (ccr, to) = self.pull(b, sp)?;
                    self.a[7] = sp.wrapping_add(6);
                    self.set_ccr(ccr);
                    self.jump(b, to)
                }
                _ => self.illegal(b),
            },
            7 if self.is_010() && y & 6 == 2 => {
                // MOVEC
                if !self.s {
                    return self.privileged(b);
                }
                let w = self.irc;
                let r = (w >> 12 & 7) as usize;
                if y == 2 {
                    let Some(v) = self.control(w & 0xFFF) else { return self.illegal(b) };
                    if w & 0x8000 != 0 {
                        self.a[r] = v;
                    } else {
                        self.d[r] = v;
                    }
                } else {
                    let v = if w & 0x8000 != 0 { self.a[r] } else { self.d[r] };
                    if !self.set_control(w & 0xFFF, v) {
                        return self.illegal(b);
                    }
                }
                self.ext(b)?;
                self.n(b, 4);
                self.n20(b, 4);
                self.prefetch(b)
            }
            _ => self.illegal(b),
        }
    }

    /// A control register, if this processor has it.
    pub fn control(&self, n: u16) -> Option<u32> {
        let m = self.model;
        let full = matches!(m, Model::M68020 | Model::M68EC020 | Model::M68030 | Model::M68040);
        let late = m >= Model::M68040;
        Some(match n {
            0x000 => self.sfc as u32,
            0x001 => self.dfc as u32,
            0x800 => self.stacks().0,
            0x801 => self.vbr,
            0x002 if self.is_020() => self.cacr,
            0x802 if full && !late => self.caar,
            0x803 if full => self.stacks().2,
            0x804 if full => self.stacks().1,
            0x003 if late => self.mmu.tc,
            0x004 if late => self.mmu.itt[0],
            0x005 if late => self.mmu.itt[1],
            0x006 if late => self.mmu.dtt[0],
            0x007 if late => self.mmu.dtt[1],
            0x008 if m == Model::M68060 => self.mmu.buscr,
            0x805 if m == Model::M68040 => self.mmu.status,
            0x806 if late => self.mmu.urp as u32,
            0x807 if late => self.mmu.srp as u32,
            // (Revision 6, with an FPU or without.)
            0x808 if m == Model::M68060 => 0x0430_0600 | if self.fpu.is_some() { 0 } else { 0x10000 } | self.mmu.pcr & 0x83,
            _ => return None,
        })
    }
    pub fn set_control(&mut self, n: u16, v: u32) -> bool {
        if self.control(n).is_none() {
            return false;
        }
        match n {
            0x000 => self.sfc = v as u8 & 7,
            0x001 => self.dfc = v as u8 & 7,
            0x800 => self.set_stack(0, v),
            0x801 => self.vbr = v,
            0x002 => {
                let clear = if self.model >= Model::M68040 { 0 } else { 8 | 4 };
                if v & clear != 0 {
                    self.flush_cache();
                }
                self.cacr = v & match self.model {
                    Model::M68EC020 | Model::M68020 => 3,
                    Model::M68030 => 0x3313,
                    Model::M68040 => 0x8000_8000,
                    _ => 0xF880_E000,
                };
            }
            0x802 => self.caar = v,
            0x803 => self.set_stack(2, v),
            0x804 => self.set_stack(1, v),
            _ => self.mmu.control(n, v),
        }
        true
    }

    /// SR and PC off the stack, in the 68000's order.
    fn pull<B: Bus>(&mut self, b: &mut B, sp: u32) -> Res<(u16, u32)> {
        if self.is_020() {
            return Ok((self.read(b, sp, 2)? as u16, self.read(b, sp.wrapping_add(2), 4)?));
        }
        let h = self.read(b, sp.wrapping_add(2), 2)?;
        let sr = self.read(b, sp, 2)? as u16;
        Ok((sr, h << 16 | self.read(b, sp.wrapping_add(4), 2)?))
    }

    fn rte<B: Bus>(&mut self, b: &mut B) -> Res<()> {
        if !self.s {
            return self.privileged(b);
        }
        loop {
            let sp = self.a[7];
            let (sr, to) = self.pull(b, sp)?;
            if !self.is_010() {
                self.a[7] = sp.wrapping_add(6);
                self.set_sr(sr);
                return self.jump(b, to);
            }
            let format = self.read(b, sp.wrapping_add(6), 2)? >> 12;
            let more = match format {
                0 | 1 => 0,
                2 | 3 => 4,
                4 if self.model >= Model::M68040 => 8,
                7 if self.model == Model::M68040 => 52,
                8 if self.model == Model::M68010 => 50,
                9 if self.is_020() => 12,
                10 if self.is_020() => 24,
                11 if self.is_020() => 84,
                _ => return self.trap_format(b),
            };
            self.a[7] = sp.wrapping_add(8 + more);
            self.set_sr(sr);
            self.n20(b, 12);
            if format != 1 {
                return self.jump(b, to);
            }
        }
    }
    fn trap_format<B: Bus>(&mut self, b: &mut B) -> Res<()> {
        self.exception(b, 14, self.start, None)
    }

    fn movem<B: Bus>(&mut self, b: &mut B, load: bool) -> Res<()> {
        let op = self.ir;
        let (mode, y) = (op >> 3 & 7, (op & 7) as usize);
        if !self.allowed(if load { 0x7EC } else { 0x1F4 }) {
            return self.illegal(b);
        }
        let size = if op & 0x40 != 0 { 4 } else { 2 };
        let list = self.ext(b)?;
        if mode == 4 {
            // Backwards, from A7 to D0.
            let mut a = self.a[y];
            let first = self.a[y];
            for i in 0..16 {
                if list >> i & 1 != 0 {
                    let r = 15 - i;
                    a = a.wrapping_sub(size);
                    let mut v = if r > 7 { self.a[r - 8] } else { self.d[r] };
                    if r == y + 8 && self.is_020() {
                        v = first.wrapping_sub(size);
                    }
                    if size == 4 && !self.is_020() {
                        self.write(b, a.wrapping_add(2), 2, v & 0xFFFF)?;
                        self.write(b, a, 2, v >> 16)?;
                    } else {
                        self.write(b, a, size, v & mask(size))?;
                    }
                }
            }
            self.a[y] = a;
            return self.prefetch(b);
        }
        let mut a = if mode == 3 { self.a[y] } else { self.address(b, mode, y, size)? };
        if mode == 3 && a & 1 != 0 && !self.is_020() {
            // (It's moved on by the time it finds out.)
            self.a[y] = a.wrapping_add(2);
        }
        if !load {
            for r in 0..16 {
                if list >> r & 1 != 0 {
                    let v = if r > 7 { self.a[r - 8] } else { self.d[r] };
                    self.write(b, a, size, v & mask(size))?;
                    a = a.wrapping_add(size);
                }
            }
            return self.prefetch(b);
        }
        for r in 0..16 {
            if list >> r & 1 != 0 {
                let v = extend(self.read_operand(b, a, size, mode, y)?, size);
                if r > 7 {
                    self.a[r - 8] = v;
                } else {
                    self.d[r] = v;
                }
                a = a.wrapping_add(size);
            }
        }
        if !self.is_020() {
            // It reads one more than it needs.
            self.read_operand(b, a, 2, mode, y)?;
        }
        if mode == 3 {
            self.a[y] = a;
        }
        self.prefetch(b)
    }

    /// MULU.L, MULS.L, DIVU.L and DIVS.L.
    fn long_multiply<B: Bus>(&mut self, b: &mut B) -> Res<()> {
        if !self.allowed(0xFFD) {
            return self.illegal(b);
        }
        let divide = self.ir & 0x40 != 0;
        let w = self.ext(b)?;
        let wide = w & 0x400 != 0;
        let signed = w & 0x800 != 0;
        if wide && self.model == Model::M68060 {
            return self.unimplemented_integer(b);
        }
        let (lo, hi) = ((w >> 12 & 7) as usize, (w & 7) as usize);
        let s = self.source(b, 4)?;
        self.prefetch(b)?;
        if !divide {
            let r = if signed { (s as i32 as i64 * self.d[lo] as i32 as i64) as u64 } else { s as u64 * self.d[lo] as u64 };
            self.c = false;
            if wide {
                self.d[hi] = (r >> 32) as u32;
                self.d[lo] = r as u32;
                (self.n, self.z, self.v) = (r >> 63 != 0, r == 0, false);
            } else {
                self.d[lo] = r as u32;
                self.n = r as u32 >> 31 != 0;
                self.z = r as u32 == 0;
                self.v = if signed { r as i64 != r as i32 as i64 } else { r >> 32 != 0 };
            }
            self.n20(b, 41);
            return Ok(());
        }
        self.n20(b, if signed { 88 } else { 76 });
        if s == 0 {
            return self.trap(b, 5, true);
        }
        self.c = false;
        let (q, r, over);
        if signed {
            let d = if wide { ((self.d[hi] as u64) << 32 | self.d[lo] as u64) as i64 } else { self.d[lo] as i32 as i64 };
            let s = s as i32 as i64;
            let (qq, rr) = (d.wrapping_div(s), d.wrapping_rem(s));
            over = qq != qq as i32 as i64;
            (q, r) = (qq as u32, rr as u32);
        } else {
            let d = if wide { (self.d[hi] as u64) << 32 | self.d[lo] as u64 } else { self.d[lo] as u64 };
            let (qq, rr) = (d / s as u64, d % s as u64);
            over = qq >> 32 != 0;
            (q, r) = (qq as u32, rr as u32);
        }
        self.v = over;
        if !over {
            self.d[hi] = r;
            self.d[lo] = q;
            self.n = q >> 31 != 0;
            self.z = q == 0;
        }
        Ok(())
    }

    fn divide_word<B: Bus>(&mut self, b: &mut B, signed: bool) -> Res<()> {
        if !self.allowed(0xFFD) {
            return self.illegal(b);
        }
        let x = (self.ir >> 9 & 7) as usize;
        let s = self.source(b, 2)?;
        let d = self.d[x];
        self.n20(b, if signed { 54 } else { 42 });
        if s == 0 {
            self.n(b, 4);
            (self.n, self.z, self.v, self.c) = (false, false, false, false);
            self.prefetch(b)?;
            return self.trap(b, 5, true);
        }
        self.c = false;
        if signed {
            let v = s as u16 as i16 as i32;
            self.n(b, divs_clocks(d as i32, v) - 4);
            let (q, r) = ((d as i32 as i64) / v as i64, (d as i32 as i64) % v as i64);
            if q != q as i16 as i64 {
                (self.v, self.n, self.z) = (true, true, false);
            } else {
                self.d[x] = (r as u32) << 16 | q as u32 & 0xFFFF;
                (self.v, self.n, self.z) = (false, q < 0, q == 0);
            }
        } else {
            self.n(b, divu_clocks(d, s) - 4);
            let (q, r) = (d / s, d % s);
            if q > 0xFFFF {
                (self.v, self.n, self.z) = (true, true, false);
            } else {
                self.d[x] = r << 16 | q;
                (self.v, self.n, self.z) = (false, q & 0x8000 != 0, q == 0);
            }
        }
        self.prefetch(b)
    }

    // MARK: 5xxx: ADDQ, SUBQ, Scc, DBcc, TRAPcc

    fn group_5<B: Bus>(&mut self, b: &mut B) -> Res<()> {
        let op = self.ir;
        let (mode, y) = (op >> 3 & 7, (op & 7) as usize);
        if op >> 6 & 3 == 3 {
            let yes = self.condition(op >> 8);
            if mode == 1 {
                // DBcc
                let back = self.pc.wrapping_add(2);
                if yes {
                    self.n(b, 4);
                    self.ext(b)?;
                    return self.prefetch(b);
                }
                self.n(b, 2);
                let to = back.wrapping_add(self.irc as i16 as u32);
                let n = (self.d[y] as u16).wrapping_sub(1);
                if n != 0xFFFF {
                    self.set_d(y, 2, n as u32);
                    self.n20(b, 2);
                    return self.jump(b, to);
                }
                // It starts to go back before it knows not to.
                if !self.is_020() {
                    self.fetch(b, to)?;
                }
                self.set_d(y, 2, n as u32);
                self.ext(b)?;
                return self.prefetch(b);
            }
            if mode == 7 && (2..=4).contains(&y) && self.is_020() {
                // TRAPcc
                match y {
                    2 => {
                        self.ext(b)?;
                    }
                    3 => {
                        self.ext32(b)?;
                    }
                    _ => {}
                }
                self.prefetch(b)?;
                return if yes { self.trap(b, 7, true) } else { Ok(()) };
            }
            if !self.allowed(0x1FD) {
                return self.illegal(b);
            }
            let v = if yes { 0xFF } else { 0 };
            if mode == 0 {
                self.set_d(y, 1, v);
                self.prefetch(b)?;
                if yes {
                    self.n(b, 2);
                }
                return Ok(());
            }
            let at = if self.is_010() { At::Memory(self.address(b, mode, y, 1)?) } else { self.operand(b, mode, y, 1)?.0 };
            return self.finish(b, at, 1, v);
        }
        let size = 1u32 << (op >> 6 & 3);
        if !self.allowed(0x1FF) || size == 1 && mode == 1 {
            return self.illegal(b);
        }
        let q = match op >> 9 & 7 {
            0 => 8,
            q => q as u32,
        };
        let sub = op & 0x100 != 0;
        if mode == 1 {
            self.a[y] = if sub { self.a[y].wrapping_sub(q) } else { self.a[y].wrapping_add(q) };
            self.prefetch(b)?;
            self.n(b, 4);
            return Ok(());
        }
        let (at, d) = self.operand(b, mode, y, size)?;
        let r = if sub { self.sub(q, d, size) } else { self.add(q, d, size) };
        self.finish(b, at, size, r)?;
        if size == 4 && mode == 0 {
            self.n(b, 4);
        }
        Ok(())
    }

    fn branch<B: Bus>(&mut self, b: &mut B) -> Res<()> {
        let op = self.ir;
        let base = self.pc.wrapping_add(2);
        let short = op as u8;
        let long = short == 0xFF && self.is_020();
        if op >> 8 & 15 == 1 {
            // BSR
            self.n(b, 2);
            let (d, back) = match short {
                0 => (self.irc as i16 as u32, base.wrapping_add(2)),
                _ if long => {
                    let d = self.ext32_last(b)?;
                    (d, base.wrapping_add(4))
                }
                s => (s as i8 as u32, base),
            };
            self.push32(b, back)?;
            return self.jump(b, base.wrapping_add(d));
        }
        if self.condition(op >> 8) {
            self.n(b, 2);
            let d = match short {
                0 => self.irc as i16 as u32,
                _ if long => self.ext32_last(b)?,
                s => s as i8 as u32,
            };
            self.n20(b, 3);
            return self.jump(b, base.wrapping_add(d));
        }
        self.n(b, 4);
        if long {
            self.ext(b)?;
        }
        if short == 0 || long {
            self.ext(b)?;
        }
        self.n20(b, 1);
        self.prefetch(b)
    }

    // MARK: Exxx: shifts and bit fields

    fn shift<B: Bus>(&mut self, b: &mut B) -> Res<()> {
        let op = self.ir;
        if op >> 6 & 3 == 3 {
            if op & 0x800 != 0 {
                return if self.is_020() { self.bit_field(b) } else { self.illegal(b) };
            }
            if !self.allowed(0x1FC) {
                return self.illegal(b);
            }
            let (at, d) = self.operand(b, op >> 3 & 7, (op & 7) as usize, 2)?;
            let r = self.shifted(op >> 9 & 3, op & 0x100 != 0, d, 1, 2);
            return self.finish(b, at, 2, r);
        }
        let y = (op & 7) as usize;
        let size = 1u32 << (op >> 6 & 3);
        let c = (op >> 9 & 7) as u32;
        let n = if op & 0x20 != 0 { self.d[c as usize] & 63 } else if c == 0 { 8 } else { c };
        let r = self.shifted(op >> 3 & 3, op & 0x100 != 0, self.d[y] & mask(size), n, size);
        self.prefetch(b)?;
        self.n(b, if size == 4 { 4 } else { 2 } + 2 * n);
        self.n20(b, 4);
        self.set_d(y, size, r);
        Ok(())
    }

    fn shifted(&mut self, kind: u16, left: bool, d: u32, n: u32, size: u32) -> u32 {
        let bits = size * 8;
        let m = mask(size);
        self.v = false;
        let r = match kind {
            0 | 1 => {
                if n == 0 {
                    self.c = false;
                    d
                } else if left {
                    let r = if n < 32 { d << n & m } else { 0 };
                    self.c = n <= bits && d >> (bits - n) & 1 != 0;
                    self.x = self.c;
                    if kind == 0 {
                        // Whether the sign changed at any time.
                        let sign = if n >= bits - 1 { m } else { !(m >> (n + 1)) & m };
                        let s = d & sign;
                        self.v = if n >= bits { d != 0 } else { s != 0 && s != sign };
                    }
                    r
                } else if kind == 0 {
                    let v = extend(d, size) as i32;
                    let r = v >> n.min(31);
                    self.c = (v >> (n - 1).min(31)) & 1 != 0;
                    self.x = self.c;
                    r as u32 & m
                } else {
                    let r = if n < 32 { d >> n } else { 0 };
                    self.c = n <= bits && d >> (n - 1) & 1 != 0;
                    self.x = self.c;
                    r
                }
            }
            2 => {
                // Through X.
                let mut v = (self.x as u64) << bits | d as u64;
                let total = bits + 1;
                let k = n % total;
                if k > 0 {
                    let whole = (1u64 << total) - 1;
                    v = if left { (v << k | v >> (total - k)) & whole } else { (v >> k | v << (total - k)) & whole };
                }
                self.x = v >> bits & 1 != 0;
                self.c = self.x;
                v as u32 & m
            }
            _ => {
                let k = n % bits;
                let r = if k == 0 {
                    d
                } else if left {
                    (d << k | d >> (bits - k)) & m
                } else {
                    (d >> k | d << (bits - k)) & m
                };
                self.c = n != 0 && if left { r & 1 != 0 } else { r & top(size) != 0 };
                r
            }
        };
        self.n = r & top(size) != 0;
        self.z = r == 0;
        r
    }

    fn bit_field<B: Bus>(&mut self, b: &mut B) -> Res<()> {
        let op = self.ir;
        let (mode, y) = (op >> 3 & 7, (op & 7) as usize);
        let kind = op >> 8 & 7;
        // BFTST, BFEXTU, BFEXTS and BFFFO can be relative to PC.
        if !self.allowed(if matches!(kind, 0 | 1 | 3 | 5) { 0x7E5 } else { 0x1E5 }) {
            return self.illegal(b);
        }
        let w = self.ext(b)?;
        let offset = if w & 0x800 != 0 { self.d[(w >> 6 & 7) as usize] as i32 } else { (w >> 6 & 31) as i32 };
        let width = if w & 0x20 != 0 { self.d[(w & 7) as usize] } else { w as u32 };
        let width = (width.wrapping_sub(1) & 31) + 1;
        let x = (w >> 12 & 7) as usize;
        let m = u32::MAX >> (32 - width);
        self.n20(b, 8);
        // The field, and what to put there instead.
        let decide = |c: &mut Cpu, f: u32| -> Option<u32> {
            c.n = f >> (width - 1) & 1 != 0;
            c.z = f == 0;
            (c.v, c.c) = (false, false);
            match kind {
                1 => c.d[x] = f,
                2 => return Some(!f & m),
                3 => c.d[x] = ((f << (32 - width)) as i32 >> (32 - width)) as u32,
                4 => return Some(0),
                5 => c.d[x] = (offset as u32).wrapping_add(if f == 0 { width } else { f.leading_zeros() - (32 - width) }),
                6 => return Some(m),
                7 => {
                    let v = c.d[x] & m;
                    c.n = v >> (width - 1) & 1 != 0;
                    c.z = v == 0;
                    return Some(v);
                }
                _ => {}
            }
            None
        };
        if mode == 0 {
            let o = offset as u32 & 31;
            let v = self.d[y].rotate_left(o);
            if let Some(r) = decide(self, v >> (32 - width)) {
                let v = v & !(m << (32 - width)) | r << (32 - width);
                self.d[y] = v.rotate_right(o);
            }
            return self.prefetch(b);
        }
        let a = self.address(b, mode, y, 4)?.wrapping_add((offset >> 3) as u32);
        let o = offset as u32 & 7;
        let bytes = (o + width).div_ceil(8);
        let mut v = 0u64;
        if bytes == 4 {
            v = self.read_operand(b, a, 4, mode, y)? as u64;
        } else {
            for i in 0..bytes {
                v = v << 8 | self.read_operand(b, a.wrapping_add(i), 1, mode, y)? as u64;
            }
        }
        let low = bytes * 8 - o - width;
        if let Some(r) = decide(self, (v >> low) as u32 & m) {
            v = v & !((m as u64) << low) | (r as u64) << low;
            if bytes == 4 {
                self.write(b, a, 4, v as u32)?;
            } else {
                for i in 0..bytes {
                    self.write(b, a.wrapping_add(i), 1, (v >> (8 * (bytes - 1 - i))) as u32 & 0xFF)?;
                }
            }
        }
        self.prefetch(b)
    }

    // MARK: Fxxx

    fn group_f<B: Bus>(&mut self, b: &mut B) -> Res<()> {
        let op = self.ir;
        let y = (op & 7) as usize;
        match op >> 9 & 7 {
            0 if self.model == Model::M68030 => self.mmu_030(b),
            1 if self.is_020() && self.fpu.is_some() => self.fpu_op(b),
            2 if self.model >= Model::M68040 && op & 0x100 == 0 => {
                // CINV and CPUSH
                if !self.s {
                    return self.privileged(b);
                }
                if op & 0x80 != 0 {
                    self.flush_cache();
                }
                self.prefetch(b)
            }
            3 if self.model >= Model::M68040 && op & 0xFFC0 == 0xF600 => {
                // MOVE16
                let (from, to);
                if op & 0x20 != 0 {
                    let w = self.ext(b)?;
                    let x = (w >> 12 & 7) as usize;
                    (from, to) = (self.a[y], self.a[x]);
                    self.a[y] = from.wrapping_add(16);
                    if x != y {
                        self.a[x] = to.wrapping_add(16);
                    }
                } else {
                    let abs = self.ext32(b)?;
                    (from, to) = if op & 8 == 0 { (self.a[y], abs) } else { (abs, self.a[y]) };
                    if op & 0x10 == 0 {
                        self.a[y] = self.a[y].wrapping_add(16);
                    }
                }
                let mut v = [0; 4];
                for (i, w) in v.iter_mut().enumerate() {
                    *w = self.read(b, (from & !15) + i as u32 * 4, 4)?;
                }
                for (i, w) in v.iter().enumerate() {
                    self.write(b, (to & !15) + i as u32 * 4, 4, *w)?;
                }
                self.prefetch(b)
            }
            _ if self.model >= Model::M68040 && op & 0xFF00 == 0xF500 => self.mmu_040(b),
            4 if op == 0xF800 && self.model == Model::M68060 => {
                // LPSTOP
                if !self.s {
                    return self.privileged(b);
                }
                self.ext(b)?;
                let v = self.irc;
                self.set_sr(v);
                self.stopped = true;
                self.pc = self.pc.wrapping_add(4);
                let to = self.pc;
                self.set_pc(b, to);
                self.stopped = true;
                Ok(())
            }
            _ => self.illegal(b),
        }
    }
}

/// How long DIVU takes, prefetch and all. (From Jorge Cwik's study of it.)
fn divu_clocks(d: u32, s: u32) -> u32 {
    if d >> 16 >= s {
        return 10;
    }
    let mut clocks = 38;
    let high = s << 16;
    let mut d = d;
    for _ in 0..15 {
        let was = d;
        d <<= 1;
        if was >> 31 != 0 {
            d = d.wrapping_sub(high);
        } else {
            clocks += 2;
            if d >= high {
                d -= high;
                clocks -= 1;
            }
        }
    }
    clocks * 2
}
fn divs_clocks(d: i32, s: i32) -> u32 {
    let mut clocks = 6 + (d < 0) as u32;
    let (ad, a) = (d.unsigned_abs(), s.unsigned_abs());
    if ad >> 16 >= a {
        return (clocks + 2) * 2;
    }
    let q = ad / a;
    clocks += 55;
    if s >= 0 {
        if d >= 0 { clocks -= 1 } else { clocks += 1 }
    }
    clocks += (0..15).filter(|i| q << i & 0x8000 == 0).count() as u32;
    clocks * 2
}
