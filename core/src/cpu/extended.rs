//! The FPU's 80-bit numbers, done exactly: a sign, 15 bits of exponent and
//! 64 of mantissa, with the units bit written out.

#[derive(Clone, Copy, PartialEq, Debug, Default)]
pub struct Ext {
    pub negative: bool,
    pub exponent: u16,
    pub mantissa: u64,
}

#[derive(Clone, Copy, PartialEq, Debug)]
pub enum Round {
    Nearest,
    Zero,
    Down,
    Up,
}

/// How to round, to how many bits, and what happened.
#[derive(Clone, Copy)]
pub struct Context {
    pub round: Round,
    /// 24, 53 or 64.
    pub bits: u32,
    /// Exponents are kept to the format's own range, not just its mantissa.
    pub narrow: bool,
    /// The status register's exception byte.
    pub flags: u32,
}

pub const BSUN: u32 = 0x8000;
pub const SNAN: u32 = 0x4000;
pub const OPERR: u32 = 0x2000;
pub const OVFL: u32 = 0x1000;
pub const UNFL: u32 = 0x800;
pub const DZ: u32 = 0x400;
pub const INEX2: u32 = 0x200;
pub const INEX1: u32 = 0x100;

const TOP: u64 = 1 << 63;
const BIAS: i32 = 16383;

impl Ext {
    pub const ZERO: Ext = Ext { negative: false, exponent: 0, mantissa: 0 };
    pub const ONE: Ext = Ext { negative: false, exponent: 16383, mantissa: TOP };
    pub const INFINITY: Ext = Ext { negative: false, exponent: 0x7FFF, mantissa: 0 };
    pub const NAN: Ext = Ext { negative: false, exponent: 0x7FFF, mantissa: u64::MAX };

    pub fn is_nan(self) -> bool {
        self.exponent == 0x7FFF && self.mantissa << 1 != 0
    }
    pub fn is_signalling(self) -> bool {
        self.is_nan() && self.mantissa & 1 << 62 == 0
    }
    pub fn is_infinite(self) -> bool {
        self.exponent == 0x7FFF && self.mantissa << 1 == 0
    }
    pub fn is_zero(self) -> bool {
        self.mantissa == 0 && self.exponent != 0x7FFF
    }
    pub fn neg(self) -> Ext {
        Ext { negative: !self.negative, ..self }
    }
    pub fn abs(self) -> Ext {
        Ext { negative: false, ..self }
    }
    fn signed(self, negative: bool) -> Ext {
        Ext { negative, ..self }
    }
    fn quiet(self) -> Ext {
        Ext { mantissa: self.mantissa | 1 << 62, ..self }
    }

    /// Exponent without its bias, and a mantissa with its top bit set (unless it's zero).
    fn parts(self) -> (i32, u64) {
        if self.mantissa == 0 {
            return (-100_000, 0);
        }
        let up = self.mantissa.leading_zeros();
        (self.exponent as i32 - BIAS - up as i32, self.mantissa << up)
    }

    pub fn from_words(h: u32, m: u32, l: u32) -> Ext {
        Ext { negative: h >> 31 != 0, exponent: (h >> 16 & 0x7FFF) as u16, mantissa: (m as u64) << 32 | l as u64 }
    }
    pub fn to_words(self) -> [u32; 3] {
        [(self.negative as u32) << 31 | (self.exponent as u32) << 16, (self.mantissa >> 32) as u32, self.mantissa as u32]
    }

    pub fn from_i32(v: i32) -> Ext {
        if v == 0 {
            return Ext::ZERO;
        }
        let m = v.unsigned_abs() as u64;
        let up = m.leading_zeros();
        Ext { negative: v < 0, exponent: (BIAS + 63 - up as i32) as u16, mantissa: m << up }
    }
    pub fn from_f64(v: f64) -> Ext {
        let b = v.to_bits();
        let negative = b >> 63 != 0;
        let e = (b >> 52 & 0x7FF) as i32;
        let m = b << 12 >> 1;
        match e {
            0x7FF => Ext { negative, exponent: 0x7FFF, mantissa: if m == 0 { 0 } else { m | TOP } },
            0 if m == 0 => Ext { negative, ..Ext::ZERO },
            0 => {
                let up = m.leading_zeros();
                Ext { negative, exponent: (BIAS - 1022 - up as i32) as u16, mantissa: m << up }
            }
            _ => Ext { negative, exponent: (e - 1023 + BIAS) as u16, mantissa: m | TOP },
        }
    }
    pub fn from_f32_bits(b: u32) -> Ext {
        let negative = b >> 31 != 0;
        let e = (b >> 23 & 0xFF) as i32;
        let m = ((b & 0x7F_FFFF) as u64) << 40;
        match e {
            0xFF => Ext { negative, exponent: 0x7FFF, mantissa: if m == 0 { 0 } else { m | TOP } },
            0 if m == 0 => Ext { negative, ..Ext::ZERO },
            0 => {
                let up = m.leading_zeros();
                Ext { negative, exponent: (BIAS - 126 - up as i32) as u16, mantissa: m << up }
            }
            _ => Ext { negative, exponent: (e - 127 + BIAS) as u16, mantissa: m | TOP },
        }
    }
    /// As near as a double gets: for the functions that are worked out that way.
    pub fn to_f64(self) -> f64 {
        f64::from_bits(self.pack(&mut Context { round: Round::Nearest, bits: 53, narrow: false, flags: 0 }, 11, 52))
    }
    pub fn to_f64_bits(self, c: &mut Context) -> u64 {
        self.pack(c, 11, 52)
    }
    pub fn to_f32_bits(self, c: &mut Context) -> u32 {
        self.pack(c, 8, 23) as u32
    }
    /// Into a smaller format, with so many bits of exponent and of mantissa.
    fn pack(self, c: &mut Context, exponent: u32, mantissa: u32) -> u64 {
        let sign = (self.negative as u64) << (exponent + mantissa);
        let all = (1u64 << exponent) - 1;
        if self.exponent == 0x7FFF {
            let m = if self.mantissa << 1 == 0 { 0 } else { (self.quiet().mantissa << 1) >> (64 - mantissa) };
            return sign | all << mantissa | m;
        }
        let (e, m) = self.parts();
        if m == 0 {
            return sign;
        }
        let bias = (all >> 1) as i32;
        let mut e = e + bias;
        // How many bits go: more if it's denormal.
        let mut drop = 63 - mantissa;
        if e < 1 {
            c.flags |= UNFL;
            drop += (1 - e).min(70) as u32;
            e = 1;
        }
        let (kept, inexact) = round_off(m as u128, drop, c.round, self.negative);
        if inexact {
            c.flags |= INEX2;
        }
        let mut kept = kept as u64;
        if kept >> (mantissa + 1) != 0 {
            kept >>= 1;
            e += 1;
        }
        if kept >> mantissa == 0 {
            e = 0;
        }
        if e >= all as i32 {
            c.flags |= OVFL | INEX2;
            let to_infinity = match c.round {
                Round::Nearest => true,
                Round::Zero => false,
                Round::Down => self.negative,
                Round::Up => !self.negative,
            };
            return sign | if to_infinity { all << mantissa } else { (all << mantissa) - 1 };
        }
        sign | (e as u64) << mantissa | kept & ((1 << mantissa) - 1)
    }

    /// To a whole number of so many bits, or the nearest there is to it.
    pub fn to_int(self, c: &mut Context, bits: u32) -> i32 {
        let max = (1i64 << (bits - 1)) - 1;
        if self.exponent == 0x7FFF {
            c.flags |= OPERR;
            if self.is_nan() {
                return (self.mantissa >> 32) as i32;
            }
            return if self.negative { (-max - 1) as i32 } else { max as i32 };
        }
        let r = self.round_int(c, c.round);
        let (e, m) = r.parts();
        let v = if m == 0 { 0 } else if e > 40 { i64::MAX >> 1 } else { (m >> (63 - e)) as i64 };
        let v = if self.negative { -v } else { v };
        if v > max || v < -max - 1 {
            c.flags = c.flags & !INEX2 | OPERR;
            return if v > 0 { max as i32 } else { (-max - 1) as i32 };
        }
        v as i32
    }

    pub fn round_int(self, c: &mut Context, how: Round) -> Ext {
        let (e, m) = self.parts();
        if m == 0 || self.exponent == 0x7FFF || e >= 63 {
            return self;
        }
        let drop = (63 - e).min(66) as u32;
        let (kept, inexact) = round_off(m as u128, drop, how, self.negative);
        if inexact {
            c.flags |= INEX2;
        }
        if kept == 0 {
            return Ext::ZERO.signed(self.negative);
        }
        let up = (kept as u64).leading_zeros();
        Ext { negative: self.negative, exponent: (BIAS + 63 - up as i32) as u16, mantissa: (kept as u64) << up }
    }

    /// Rounds to the context's precision.
    pub fn rounded(self, c: &mut Context) -> Ext {
        if self.exponent == 0x7FFF || self.mantissa == 0 {
            return self;
        }
        let (e, m) = self.parts();
        finish(self.negative, e, (m as u128) << 64, false, c)
    }
}

/// Drops so many bits from the bottom.
fn round_off(m: u128, drop: u32, how: Round, negative: bool) -> (u128, bool) {
    if drop == 0 {
        return (m, false);
    }
    let (kept, lost, half) = if drop > 128 { (0, m, u128::MAX) } else if drop == 128 { (0, m, 1 << 127) } else { (m >> drop, m & ((1 << drop) - 1), 1 << (drop - 1)) };
    let up = match how {
        Round::Nearest => lost > half || lost == half && kept & 1 != 0,
        Round::Zero => false,
        Round::Down => negative && lost != 0,
        Round::Up => !negative && lost != 0,
    };
    (kept + up as u128, lost != 0)
}

/// A result, from its exponent and 128 bits with the top one set (and whether there was more after them).
fn finish(negative: bool, mut e: i32, m: u128, more: bool, c: &mut Context) -> Ext {
    if m == 0 {
        return Ext::ZERO.signed(negative);
    }
    let up = m.leading_zeros();
    let mut m = m << up;
    e -= up as i32;
    if more {
        m |= 1;
    }
    let (low, high) = match (c.narrow, c.bits) {
        (true, 24) => (-126, 127),
        (true, 53) => (-1022, 1023),
        _ => (-16383, 16383),
    };
    let mut drop = 128 - c.bits;
    if e < low {
        c.flags |= UNFL;
        drop = (drop + (low - e) as u32).min(130);
        e = low;
    }
    let (kept, inexact) = round_off(m, drop, c.round, negative);
    if inexact {
        c.flags |= INEX2;
    }
    if kept == 0 {
        return Ext::ZERO.signed(negative);
    }
    let mut kept = kept << (64 - c.bits);
    if kept >> 64 != 0 {
        kept >>= 1;
        e += 1;
    }
    let mut mantissa = kept as u64;
    if e > high {
        c.flags |= OVFL | INEX2;
        let infinite = match c.round {
            Round::Nearest => true,
            Round::Zero => false,
            Round::Down => negative,
            Round::Up => !negative,
        };
        if infinite {
            return Ext::INFINITY.signed(negative);
        }
        return Ext { negative, exponent: (high + BIAS) as u16, mantissa: u64::MAX << (64 - c.bits) };
    }
    if low > -16383 && mantissa & TOP == 0 {
        // Small for its format, but not for this one.
        let up = mantissa.leading_zeros();
        mantissa <<= up;
        e -= up as i32;
    }
    Ext { negative, exponent: (e + BIAS) as u16, mantissa }
}

fn nan_of(a: Ext, b: Ext, c: &mut Context) -> Ext {
    if a.is_signalling() || b.is_signalling() {
        c.flags |= SNAN;
    }
    if a.is_nan() { a.quiet() } else { b.quiet() }
}
pub fn invalid(c: &mut Context) -> Ext {
    c.flags |= OPERR;
    Ext::NAN
}

pub fn add(a: Ext, b: Ext, c: &mut Context) -> Ext {
    if a.is_nan() || b.is_nan() {
        return nan_of(a, b, c);
    }
    match (a.is_infinite(), b.is_infinite()) {
        (true, true) if a.negative != b.negative => return invalid(c),
        (true, _) => return a,
        (_, true) => return b,
        _ => {}
    }
    let ((ea, ma), (eb, mb)) = (a.parts(), b.parts());
    if ma == 0 && mb == 0 {
        let negative = if a.negative == b.negative { a.negative } else { c.round == Round::Down };
        return Ext::ZERO.signed(negative);
    }
    if mb == 0 {
        return a.rounded(c);
    }
    if ma == 0 {
        return b.rounded(c);
    }
    // The bigger first.
    let ((ea, ma, na), (eb, mb, nb)) = if (ea, ma) >= (eb, mb) { ((ea, ma, a.negative), (eb, mb, b.negative)) } else { ((eb, mb, b.negative), (ea, ma, a.negative)) };
    let shift = (ea - eb) as u32;
    let big = (ma as u128) << 63;
    let small = (mb as u128) << 63;
    let (small, lost) = if shift >= 127 { (0, true) } else { (small >> shift, small & ((1 << shift) - 1) != 0) };
    if na == nb {
        finish(na, ea + 1, big + small, lost, c)
    } else {
        let r = big - small - lost as u128;
        if r == 0 {
            return Ext::ZERO.signed(c.round == Round::Down);
        }
        finish(na, ea + 1, r, lost, c)
    }
}
pub fn sub(a: Ext, b: Ext, c: &mut Context) -> Ext {
    if b.is_nan() { add(a, b, c) } else { add(a, b.neg(), c) }
}
pub fn mul(a: Ext, b: Ext, c: &mut Context) -> Ext {
    if a.is_nan() || b.is_nan() {
        return nan_of(a, b, c);
    }
    let negative = a.negative != b.negative;
    if a.is_infinite() || b.is_infinite() {
        return if a.is_zero() || b.is_zero() { invalid(c) } else { Ext::INFINITY.signed(negative) };
    }
    let ((ea, ma), (eb, mb)) = (a.parts(), b.parts());
    if ma == 0 || mb == 0 {
        return Ext::ZERO.signed(negative);
    }
    finish(negative, ea + eb + 1, ma as u128 * mb as u128, false, c)
}
pub fn div(a: Ext, b: Ext, c: &mut Context) -> Ext {
    if a.is_nan() || b.is_nan() {
        return nan_of(a, b, c);
    }
    let negative = a.negative != b.negative;
    match (a.is_infinite(), b.is_infinite()) {
        (true, true) => return invalid(c),
        (true, _) => return Ext::INFINITY.signed(negative),
        (_, true) => return Ext::ZERO.signed(negative),
        _ => {}
    }
    let ((ea, ma), (eb, mb)) = (a.parts(), b.parts());
    if mb == 0 {
        if ma == 0 {
            return invalid(c);
        }
        c.flags |= DZ;
        return Ext::INFINITY.signed(negative);
    }
    if ma == 0 {
        return Ext::ZERO.signed(negative);
    }
    // 64 bits, then the next 64 from what's left.
    let d = mb as u128;
    let n = (ma as u128) << 63;
    let (q1, r1) = (n / d, n % d);
    let n2 = r1 << 64;
    let (q2, r2) = (n2 / d, n2 % d);
    // (q1 is 63 or 64 bits.)
    let up = (q1 as u64).leading_zeros();
    let whole = (q1 << 64 | q2) << up;
    finish(negative, ea - eb - up as i32, whole, r2 != 0, c)
}
pub fn sqrt(a: Ext, c: &mut Context) -> Ext {
    if a.is_nan() {
        return nan_of(a, a, c);
    }
    if a.is_zero() {
        return a;
    }
    if a.negative {
        return invalid(c);
    }
    if a.is_infinite() {
        return a;
    }
    let (e, m) = a.parts();
    // An even exponent, and a 128-bit square root a bit at a time.
    let (n, e) = if e & 1 == 0 { ((m as u128) << 63, e) } else { ((m as u128) << 64, e - 1) };
    let mut root = 0u128;
    // Two more bits come down each time, for 66 bits of root.
    let mut rest = 0u128;
    for i in 0..66 {
        let two = if i < 64 { n >> (126 - 2 * i) & 3 } else { 0 };
        rest = rest << 2 | two;
        let t = root << 2 | 1;
        root <<= 1;
        if rest >= t {
            rest -= t;
            root |= 1;
        }
    }
    finish(false, e / 2, root << 62, rest != 0, c)
}

/// The remainder, and the quotient's sign and low seven bits. `nearest` for FREM, or towards zero for FMOD.
pub fn remainder(a: Ext, b: Ext, nearest: bool, c: &mut Context) -> (Ext, u32) {
    if a.is_nan() || b.is_nan() {
        return (nan_of(a, b, c), 0);
    }
    if a.is_infinite() || b.is_zero() {
        return (invalid(c), 0);
    }
    let sign = ((a.negative != b.negative) as u32) << 7;
    if a.is_zero() || b.is_infinite() {
        return (a, sign);
    }
    let ((ea, ma), (eb, mb)) = (a.parts(), b.parts());
    if ea < eb - 1 {
        return (a.rounded(c), sign);
    }
    let mut r = ma as u128;
    let mut q = 0u32;
    let d = (mb as u128) << 1;
    // Lined up so that r is less than 2d all along.
    let n = ea - eb;
    r <<= 1;
    if n < 0 {
        r >>= 1;
    } else {
        for i in 0..=n {
            q <<= 1;
            if r >= d {
                r -= d;
                q |= 1;
            }
            if i < n {
                r <<= 1;
            }
        }
    }
    // (r / 2 is the remainder now, at b's exponent.)
    let mut negative = a.negative;
    if nearest && (r << 1 > d || r << 1 == d && q & 1 != 0) {
        r = d - r;
        q = q.wrapping_add(1);
        negative = !negative;
    }
    let v = if r == 0 { Ext::ZERO.signed(a.negative) } else { finish(negative, eb + 63, r, false, c) };
    (v, sign | q & 0x7F)
}

/// -1, 0 or 1; or nothing, if one isn't a number.
pub fn compare(a: Ext, b: Ext) -> Option<i32> {
    if a.is_nan() || b.is_nan() {
        return None;
    }
    if a.is_zero() && b.is_zero() {
        return Some(0);
    }
    let key = |v: Ext| -> (i32, u64) {
        if v.is_infinite() { (i32::MAX, 0) } else { v.parts() }
    };
    let order = match (a.negative && !a.is_zero(), b.negative && !b.is_zero()) {
        (true, false) => return Some(-1),
        (false, true) => return Some(1),
        (false, false) => key(a).cmp(&key(b)),
        (true, true) => key(b).cmp(&key(a)),
    };
    Some(order as i32)
}

/// Multiplies by a power of two.
pub fn scale(a: Ext, by: i32, c: &mut Context) -> Ext {
    if a.exponent == 0x7FFF || a.mantissa == 0 {
        return a;
    }
    let (e, m) = a.parts();
    finish(a.negative, e.saturating_add(by.clamp(-40_000, 40_000)), (m as u128) << 64, false, c)
}
pub fn exponent_of(a: Ext) -> i32 {
    a.parts().0
}
pub fn mantissa_of(a: Ext) -> Ext {
    let (_, m) = a.parts();
    Ext { negative: a.negative, exponent: BIAS as u16, mantissa: m }
}

/// `digits` times ten to the `power`, rounded once.
pub fn from_decimal(negative: bool, digits: u64, power: i32, c: &mut Context) -> Ext {
    if digits == 0 {
        return Ext::ZERO.signed(negative);
    }
    let up = digits.leading_zeros();
    let v = Ext { negative, exponent: (BIAS + 63 - up as i32) as u16, mantissa: digits << up };
    let mut wide = Context { round: Round::Nearest, bits: 64, narrow: false, flags: 0 };
    let p = power_of_ten(power.unsigned_abs(), &mut wide);
    let r = if power < 0 { div(v, p, c) } else { mul(v, p, c) };
    if wide.flags & INEX2 != 0 {
        c.flags |= INEX1;
    }
    r
}
fn power_of_ten(n: u32, c: &mut Context) -> Ext {
    let mut r = Ext::ONE;
    let mut p = Ext::from_i32(10);
    let mut n = n;
    while n > 0 {
        if n & 1 != 0 {
            r = mul(r, p, c);
        }
        p = mul(p, p, c);
        n >>= 1;
    }
    r
}
/// So many significant digits (up to 17), and the power of ten of the first of them.
pub fn to_decimal(a: Ext, digits: u32, c: &mut Context) -> (u64, i32) {
    let v = a.abs();
    let mut wide = Context { round: Round::Nearest, bits: 64, narrow: false, flags: 0 };
    let mut power = (exponent_of(v) as f64 * std::f64::consts::LOG10_2).floor() as i32;
    for _ in 0..3 {
        let by = digits as i32 - 1 - power;
        let p = power_of_ten(by.unsigned_abs(), &mut wide);
        let s = if by < 0 { div(v, p, &mut wide) } else { mul(v, p, &mut wide) };
        let mut whole = Context { round: c.round, bits: 64, narrow: false, flags: 0 };
        let r = s.round_int(&mut whole, c.round);
        let (e, m) = r.parts();
        let n = if m == 0 || e < 0 { 0 } else { m >> (63 - e.min(63)) };
        if n >= 10u64.pow(digits) {
            power += 1;
        } else if n < 10u64.pow(digits - 1) {
            power -= 1;
        } else {
            c.flags |= whole.flags & INEX2;
            return (n, power);
        }
    }
    (0, 0)
}

#[cfg(test)]
mod tests {
    use super::*;

    /// In double precision, it's the same as a Mac's own arithmetic.
    #[test]
    fn agrees_with_doubles() {
        let mut seed = 88172645463325252u64;
        let mut next = || {
            seed ^= seed << 13;
            seed ^= seed >> 7;
            seed ^= seed << 17;
            seed
        };
        for i in 0..200_000 {
            let (mut a, mut b) = (next(), next());
            if i & 1 == 0 {
                // Close together, so there's cancelling.
                b = a ^ (b & 0x8000_0000_00FF_FFFF);
            }
            if i & 6 == 0 {
                a &= !0xFFFF_FFFF;
            }
            let (x, y) = (f64::from_bits(a), f64::from_bits(b));
            let (p, q) = (Ext::from_f64(x), Ext::from_f64(y));
            let same = |name: &str, r: Ext, want: f64| {
                let mut c = Context { round: Round::Nearest, bits: 53, narrow: false, flags: 0 };
                let got = f64::from_bits(r.to_f64_bits(&mut c));
                assert!(got.to_bits() == want.to_bits() || got.is_nan() && want.is_nan(), "{x:e} {name} {y:e}: {got:e}, not {want:e}");
            };
            let mut c = Context { round: Round::Nearest, bits: 53, narrow: true, flags: 0 };
            same("+", add(p, q, &mut c), x + y);
            same("-", sub(p, q, &mut c), x - y);
            same("*", mul(p, q, &mut c), x * y);
            same("/", div(p, q, &mut c), x / y);
            same("sqrt", sqrt(p.abs(), &mut c), x.abs().sqrt());
            if (x / y).abs() < 1e200 {
                same("%", remainder(p, q, false, &mut c).0, x % y);
            }
            assert_eq!(compare(p, q), x.partial_cmp(&y).map(|o| o as i32));
        }
    }
}
