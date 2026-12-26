//! A disassembler for all the 680x0s and their floating-point units.

use crate::isa::{self, Arg, CC, CONTROL, FCC, FORMATS, FPU};

#[derive(Clone, Debug, Default)]
pub struct Instruction {
    pub words: Vec<u16>,
    pub text: String,
    /// Where it jumps or branches to, if that's plain.
    pub target: Option<u32>,
    pub is_call: bool,
    /// It doesn't go on to what follows: a jump, or a return.
    pub ends: bool,
    /// An address it uses that's plain from the instruction alone, and how big a thing's there.
    pub address: Option<(u32, u8)>,
}
impl Instruction {
    pub fn length(&self) -> u32 {
        self.words.len() as u32 * 2
    }
}

struct Reader<'a> {
    pc: u32,
    words: Vec<u16>,
    peek: &'a dyn Fn(u32) -> u16,
    name: &'a dyn Fn(u32) -> Option<String>,
    out: Instruction,
    /// It turned out not to be an instruction after all.
    bad: bool,
}

pub fn hex(v: u32) -> String {
    if v < 10 { v.to_string() } else { format!("${v:x}") }
}
fn signed(v: i32) -> String {
    if v < 0 { format!("-{}", hex(v.unsigned_abs())) } else { hex(v as u32) }
}
fn reg(n: u16) -> String {
    format!("{}{}", if n & 8 != 0 { 'a' } else { 'd' }, n & 7)
}

/// MOVEM's registers from a mask with d0 at the bottom: `d0-d7/a0-a6`.
pub fn list(mask: u16) -> String {
    let mut out: Vec<String> = vec![];
    for half in 0..2 {
        let m = mask >> (8 * half) & 0xFF;
        let mut i = 0;
        while i < 8 {
            if m >> i & 1 == 0 {
                i += 1;
                continue;
            }
            let from = i;
            while i < 8 && m >> i & 1 != 0 {
                i += 1;
            }
            let (a, b) = (reg(from + 8 * half), reg(i - 1 + 8 * half));
            out.push(if a == b { a } else { format!("{a}-{b}") });
        }
    }
    if out.is_empty() { "#0".into() } else { out.join("/") }
}
fn fp_list(mask: u16) -> String {
    list(mask).replace('d', "fp")
}

impl Reader<'_> {
    fn next(&mut self) -> u16 {
        let v = (self.peek)(self.pc.wrapping_add(self.words.len() as u32 * 2));
        self.words.push(v);
        v
    }
    fn long(&mut self) -> u32 {
        (self.next() as u32) << 16 | self.next() as u32
    }
    fn here(&self) -> u32 {
        self.pc.wrapping_add(self.words.len() as u32 * 2)
    }
    fn place(&self, a: u32) -> String {
        (self.name)(a).unwrap_or_else(|| format!("${a:x}"))
    }

    fn immediate(&mut self, size: u8) -> String {
        match size {
            b'l' => {
                let v = self.long();
                // (Longs are often addresses.)
                match (self.name)(v).filter(|_| v > 0x400) {
                    Some(n) => format!("#{n}"),
                    None => format!("#{}", hex(v)),
                }
            }
            b'w' => {
                let v = self.next();
                format!("#{}", hex(v as u32))
            }
            _ => {
                let v = self.next();
                format!("#{}", hex(v as u32 & 0xFF))
            }
        }
    }

    /// An indexed address. `pc` is where the extension word is, if it's relative to that.
    fn indexed(&mut self, base: String, pc: Option<u32>) -> String {
        let x = self.next();
        let mut index = format!("{}.{}", reg(x >> 12), if x & 0x800 != 0 { 'l' } else { 'w' });
        if x >> 9 & 3 != 0 {
            index += &format!("*{}", 1 << (x >> 9 & 3));
        }
        let to = |v: i32| pc.map(|p| self.place(p.wrapping_add(v as u32)));
        if x & 0x100 == 0 {
            let d = x as u8 as i8 as i32;
            let d = match to(d) {
                Some(n) => format!("{n},"),
                None if d == 0 => String::new(),
                None => format!("{},", signed(d)),
            };
            return format!("({d}{base},{index})");
        }
        let size = x >> 4 & 3;
        let bd = match size {
            2 => Some(self.next() as i16 as i32),
            3 => Some(self.long() as i32),
            _ => None,
        };
        let no_base = x & 0x80 != 0;
        let no_index = x & 0x40 != 0;
        let mut inner: Vec<String> = vec![];
        if let Some(d) = bd {
            let t = match pc.filter(|_| !no_base) {
                Some(p) => self.place(p.wrapping_add(d as u32)),
                None if no_base => self.place(d as u32),
                None => signed(d),
            };
            // (Said, as nothing else shows it isn't the 68000's sort.)
            inner.push(if x & 7 == 0 && !no_base { format!("{t}.{}", if size == 3 { 'l' } else { 'w' }) } else { t });
        }
        if !no_base {
            inner.push(base);
        } else {
            // (There, but not counted.)
            inner.push(format!("z{base}"));
        }
        let kind = x & 7;
        if kind == 0 {
            if !no_index {
                inner.push(index);
            }
            return format!("({})", inner.join(","));
        }
        let after = kind & 4 != 0;
        if !no_index && !after {
            inner.push(index.clone());
        }
        let mut out = vec![format!("[{}]", inner.join(","))];
        if !no_index && after {
            out.push(index);
        }
        match kind & 3 {
            2 => out.push(signed(self.next() as i16 as i32)),
            3 => out.push(signed(self.long() as i32)),
            _ => {}
        }
        format!("({})", out.join(","))
    }

    fn ea(&mut self, six: u16, size: u8) -> String {
        let r = six & 7;
        match six >> 3 {
            0 => format!("d{r}"),
            1 => format!("a{r}"),
            2 => format!("(a{r})"),
            3 => format!("(a{r})+"),
            4 => format!("-(a{r})"),
            5 => {
                let d = self.next() as i16 as i32;
                format!("({},a{r})", signed(d))
            }
            6 => self.indexed(format!("a{r}"), None),
            _ => match r {
                0 => {
                    let a = self.next() as i16 as i32 as u32;
                    self.out.address = Some((a, size));
                    (self.name)(a).map_or(format!("(${:x}).w", a), |n| format!("({n}).w"))
                }
                1 => {
                    let a = self.long();
                    self.out.address = Some((a, size));
                    self.place(a)
                }
                2 => {
                    let at = self.here();
                    let a = at.wrapping_add(self.next() as i16 as u32);
                    self.out.address = Some((a, size));
                    format!("({},pc)", self.place(a))
                }
                3 => {
                    let at = self.here();
                    self.indexed("pc".into(), Some(at))
                }
                4 => self.immediate(size),
                _ => {
                    self.bad = true;
                    String::new()
                }
            },
        }
    }
    fn branch(&mut self, a: u32) -> String {
        self.out.target = Some(a);
        self.place(a)
    }

    fn table(&mut self, op: u16) -> Option<String> {
        let found = isa::find(op);
        let table = isa::table();
        let mut o = &table[*found.first()? as usize];
        let mut ext = 0;
        if o.ext.is_some() {
            ext = self.next();
            // The word after says which it is.
            let fits = |o: &isa::Op| {
                let used = o.args.iter().fold(0, |m, a| m | match a {
                    Arg::X12 | Arg::XList => 0xF000,
                    Arg::XD12 | Arg::XPost12 => 0x7000,
                    Arg::XD6 => 0x1C0,
                    Arg::XD0 => 7,
                    Arg::XPair => 0x7007,
                    Arg::XControl => 0xFFF,
                    Arg::XField => 0xFFF,
                    _ => 0,
                });
                let used = if o.args.contains(&Arg::XList) { 0xFFFF } else { used };
                // (32-bit divisions name the quotient twice.)
                let twice = !(o.name.starts_with("div") && o.ext.unwrap() & 0x400 == 0) || (o.args.contains(&Arg::XPair) != (ext >> 12 & 7 == ext & 7));
                let used = if o.name.starts_with("div") { used | 7 } else { used };
                ext & !used == o.ext.unwrap() && twice
            };
            o = found.iter().map(|i| &table[*i as usize]).find(|o| o.ext.is_some() && fits(o))?;
        }
        let mut parts: Vec<String> = vec![];
        let mut size = o.size;
        for a in &o.args {
            let nine = op >> 9 & 7;
            let zero = op & 7;
            let s = match a {
                Arg::Ea(_) => {
                    if self.words.len() == 1 && matches!(o.name.as_str(), "jsr" | "jmp") {
                        let was = self.out.address.take();
                        let t = self.ea(op & 0x3F, o.size);
                        self.out.target = self.out.address.take().map(|a| a.0);
                        self.out.address = was;
                        t
                    } else {
                        self.ea(op & 0x3F, o.size)
                    }
                }
                Arg::To => self.ea(op >> 9 & 7 | op >> 3 & 0x38, o.size),
                Arg::D0 => format!("d{zero}"),
                Arg::D9 => format!("d{nine}"),
                Arg::A0 => format!("a{zero}"),
                Arg::A9 => format!("a{nine}"),
                Arg::Post0 => format!("(a{zero})+"),
                Arg::Post9 => format!("(a{nine})+"),
                Arg::Pre0 => format!("-(a{zero})"),
                Arg::Pre9 => format!("-(a{nine})"),
                Arg::Ind0 => format!("(a{zero})"),
                Arg::Off0 => self.ea(0x28 | zero, o.size),
                Arg::Imm => self.immediate(o.size),
                Arg::ImmB => self.immediate(b'b'),
                Arg::ImmW => {
                    let v = self.next();
                    if o.name == "link" { format!("#{}", signed(v as i16 as i32)) } else { format!("#{}", hex(v as u32)) }
                }
                Arg::ImmL => format!("#{}", signed(self.long() as i32)),
                Arg::Quick => format!("#{}", if nine == 0 { 8 } else { nine }),
                Arg::Quick8 => format!("#{}", signed(op as u8 as i8 as i32)),
                Arg::Vector4 => format!("#{}", op & 15),
                Arg::Vector3 => format!("#{zero}"),
                Arg::Branch => {
                    let at = self.here();
                    let (d, z) = match op as u8 {
                        0 => (self.next() as i16 as i32, b'w'),
                        0xFF => (self.long() as i32, b'l'),
                        d => (d as i8 as i32, b's'),
                    };
                    size = z;
                    self.branch(at.wrapping_add(d as u32))
                }
                Arg::Branch16 => {
                    let at = self.here();
                    let d = self.next() as i16;
                    size = b' ';
                    self.branch(at.wrapping_add(d as u32))
                }
                Arg::Sr => "sr".into(),
                Arg::Ccr => "ccr".into(),
                Arg::Usp => "usp".into(),
                Arg::X12 => reg(ext >> 12),
                Arg::XD12 => format!("d{}", ext >> 12 & 7),
                Arg::XD6 => format!("d{}", ext >> 6 & 7),
                Arg::XD0 => format!("d{}", ext & 7),
                Arg::XPair => format!("d{}:d{}", ext & 7, ext >> 12 & 7),
                Arg::XControl => CONTROL.iter().find(|c| c.1 == ext & 0xFFF).map(|c| c.0.into())?,
                Arg::XList => list(if op >> 3 & 7 == 4 { ext.reverse_bits() } else { ext }),
                Arg::XField => {
                    let part = |v: u16, reg: bool, zero: u16| if reg { format!("d{}", v & 7) } else { (if v & 31 == 0 { zero } else { v & 31 }).to_string() };
                    let f = format!("{{{}:{}}}", part(ext >> 6, ext & 0x800 != 0, 0), part(ext, ext & 0x20 != 0, 32));
                    let last = parts.pop().unwrap();
                    last + &f
                }
                Arg::Cache => ["", "dc", "ic", "bc"][(op >> 6 & 3) as usize].into(),
                Arg::XPost12 => format!("(a{})+", ext >> 12 & 7),
                Arg::AbsL => {
                    let a = self.long();
                    self.place(a)
                }
            };
            parts.push(s);
        }
        let name = o.name.as_str();
        self.out.is_call = matches!(name, "jsr" | "bsr");
        self.out.ends = matches!(name, "jmp" | "bra" | "rts" | "rte" | "rtr" | "rtd");
        let name = match name {
            "dbf" => "dbra",
            "movea" => "movea",
            n => n,
        };
        let plain = matches!(name, "lea" | "pea" | "moveq" | "swap" | "tas" | "nbcd" | "movec" | "exg" | "abcd" | "sbcd") || name.starts_with('s') && CC.contains(&&name[1..]) || name == "link" && size == b'w' || name.starts_with("db");
        let mut t = if size == b' ' || plain { name.to_string() } else { format!("{name}.{}", size as char) };
        if !parts.is_empty() {
            t = format!("{t:<7} {}", parts.join(","));
        }
        Some(t)
    }

    fn float(&mut self, op: u16) -> Option<String> {
        let six = op & 0x3F;
        match op >> 6 & 7 {
            0 => {
                let x = self.next();
                let (a, b) = (x >> 10 & 7, x >> 7 & 7);
                let name = |c: u16| FPU.iter().find(|f| f.1 as u16 == c & 0x7F).map(|f| f.0);
                match x >> 13 {
                    0 => {
                        let n = name(x)?;
                        Some(if n == "fsincos" { format!("fsincos.x fp{a},fp{}:fp{b}", x & 7) } else if n == "ftst" || a == b && !matches!(n, "fmove" | "fadd" | "fsub" | "fmul" | "fdiv" | "fcmp") { format!("{n}.x  fp{a}") } else { format!("{n}.x fp{a},fp{b}") })
                    }
                    2 if a == 7 => Some(format!("fmovecr #{},fp{b}", hex(x as u32 & 0x7F))),
                    2 => {
                        let f = FORMATS[a as usize];
                        let n = name(x)?;
                        let e = if six == 0x3C { self.float_immediate(f) } else { self.ea(six, f) };
                        Some(match n {
                            "ftst" => format!("{n}.{} {e}", f as char),
                            "fsincos" => format!("{n}.{} {e},fp{}:fp{b}", f as char, x & 7),
                            _ => format!("{n}.{} {e},fp{b}", f as char),
                        })
                    }
                    3 => {
                        let f = if a == 7 { b'p' } else { FORMATS[a as usize] };
                        let e = self.ea(six, f);
                        let k = if a == 3 { format!("{{#{}}}", ((x << 9) as i16) >> 9) } else if a == 7 { format!("{{d{}}}", x >> 4 & 7) } else { String::new() };
                        Some(format!("fmove.{} fp{b},{e}{k}", f as char))
                    }
                    4 | 5 if a == 0 => None,
                    4 | 5 => {
                        let mut l = vec![];
                        for (bit, n) in [(4, "fpcr"), (2, "fpsr"), (1, "fpiar")] {
                            if a & bit != 0 {
                                l.push(n);
                            }
                        }
                        let n = if l.len() == 1 { "fmove.l" } else { "fmovem.l" };
                        let l = l.join("/");
                        let e = self.ea(six, b'l');
                        Some(if x >> 13 == 4 { format!("{n} {e},{l}") } else { format!("{n} {l},{e}") })
                    }
                    6 | 7 if six < 0x10 || x & 0x8FF == 0 => None,
                    6 | 7 => {
                        // (Bits run from fp0 at the top, but for -(An).)
                        let l = if x & 0x800 != 0 { format!("d{}", x >> 4 & 7) } else { fp_list(if x & 0x1000 != 0 { (x & 0xFF).reverse_bits() >> 8 } else { x & 0xFF }) };
                        let e = self.ea(six, b'x');
                        Some(if x >> 13 == 6 { format!("fmovem.x {e},{l}") } else { format!("fmovem.x {l},{e}") })
                    }
                    _ => None,
                }
            }
            1 => {
                let x = self.next();
                let c = *FCC.get(x as usize & 0x3F)?;
                match six {
                    0x08..=0x0F => {
                        let at = self.here();
                        let d = self.next() as i16;
                        let t = self.branch(at.wrapping_add(d as u32));
                        Some(format!("fdb{c}  d{},{t}", six & 7))
                    }
                    0x3A => Some(format!("ftrap{c}.w #{}", hex(self.next() as u32))),
                    0x3B => Some(format!("ftrap{c}.l #{}", hex(self.long()))),
                    0x3C => Some(format!("ftrap{c}")),
                    _ => Some(format!("fs{c}    {}", self.ea(six, b'b'))),
                }
            }
            k @ (2 | 3) => {
                let at = self.here();
                let c = *FCC.get(six as usize)?;
                let d = if k == 2 { self.next() as i16 as i32 } else { self.long() as i32 };
                if op == 0xF280 && d == 0 {
                    return Some("fnop".into());
                }
                let t = self.branch(at.wrapping_add(d as u32));
                Some(format!("fb{c}.{}  {t}", if k == 2 { 'w' } else { 'l' }))
            }
            4 | 5 if six == 0x3C => None,
            4 => Some(format!("fsave   {}", self.ea(six, b' '))),
            5 => Some(format!("frestore {}", self.ea(six, b' '))),
            _ => None,
        }
    }
    fn float_immediate(&mut self, f: u8) -> String {
        match f {
            b's' => format!("#{}", f32::from_bits(self.long())),
            b'd' => format!("#{}", f64::from_bits((self.long() as u64) << 32 | self.long() as u64)),
            b'x' | b'p' => {
                let v = [self.long(), self.long(), self.long()];
                format!("#${:08x}{:08x}{:08x}", v[0], v[1], v[2])
            }
            f => self.immediate(f),
        }
    }

    /// The 68030's memory management instructions.
    fn mmu(&mut self, op: u16) -> Option<String> {
        if op >> 6 & 7 != 0 {
            return None;
        }
        let x = self.next();
        let e = |r: &mut Self| r.ea(op & 0x3F, b'l');
        let function = |v: u16| match v & 0x1F {
            0 => "sfc".into(),
            1 => "dfc".into(),
            v if v & 0x10 != 0 => format!("#{}", v & 7),
            v => format!("d{}", v & 7),
        };
        Some(match x >> 13 {
            0 | 2 | 3 => {
                if x >> 13 == 0 && x & 0x1C00 == 0 {
                    return None;
                }
                let n = match (x >> 13, x >> 10 & 7) {
                    (0, 2) => "tt0",
                    (0, 3) => "tt1",
                    (2, 0) => "tc",
                    (2, 2) => "srp",
                    (2, 3) => "crp",
                    (3, 0) => "mmusr",
                    _ => return None,
                };
                let name = if x & 0x100 != 0 { "pmovefd" } else { "pmove" };
                let a = e(self);
                if x & 0x200 != 0 { format!("{name}   {n},{a}") } else { format!("{name}   {a},{n}") }
            }
            1 => match x >> 10 & 7 {
                0 => format!("pload{}  {},{}", if x & 0x200 != 0 { 'r' } else { 'w' }, function(x), e(self)),
                1 => "pflusha".into(),
                4 => format!("pflush  {},#{}", function(x), x >> 5 & 7),
                6 => format!("pflush  {},#{},{}", function(x), x >> 5 & 7, e(self)),
                _ => return None,
            },
            4 => {
                let a = e(self);
                let to = if x & 0x100 != 0 { format!(",a{}", x >> 5 & 7) } else { String::new() };
                format!("ptest{}  {},{a},#{}{to}", if x & 0x200 != 0 { 'r' } else { 'w' }, function(x), x >> 10 & 7)
            }
            _ => return None,
        })
    }
}

/// The instruction at an address, from what `peek` says is in memory.
pub fn disassemble(pc: u32, peek: &dyn Fn(u32) -> u16, name: &dyn Fn(u32) -> Option<String>) -> Instruction {
    let mut r = Reader { pc, words: vec![], peek, name, out: Instruction::default(), bad: false };
    let op = r.next();
    let t = match op >> 9 {
        0x79 => r.float(op),
        0x78 => r.mmu(op),
        _ => r.table(op),
    };
    let t = t.filter(|_| !r.bad);
    let mut out = std::mem::take(&mut r.out);
    out.words = r.words;
    out.text = match t {
        Some(t) => t,
        None => {
            out.words.truncate(1);
            (out.target, out.is_call, out.ends, out.address) = (None, false, false, None);
            format!("dc.w    ${op:04x}")
        }
    };
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    fn dis(w: &[u16]) -> String {
        let i = disassemble(0x1000, &|a| w.get((a as usize - 0x1000) / 2).copied().unwrap_or(0), &|_| None);
        assert_eq!(i.words.len(), w.len(), "{} {w:x?}", i.text);
        i.text.split_whitespace().collect::<Vec<_>>().join(" ")
    }
    #[test]
    fn disassembles() {
        for (w, t) in [
            (&[0x2018u16][..], "move.l (a0)+,d0"), (&[0x33FC, 0x0F0F, 0x00DF, 0xF180], "move.w #$f0f,$dff180"), (&[0x48E7, 0xFFFE], "movem.l d0-d7/a0-a6,-(a7)"), (&[0x4CDF, 0x7FFF], "movem.l (a7)+,d0-d7/a0-a6"),
            (&[0x66FC], "bne.s $ffe"), (&[0x6100, 0x0010], "bsr.w $1012"), (&[0x51C8, 0xFFFE], "dbra d0,$1000"), (&[0x4EAE, 0xFDD8], "jsr (-$228,a6)"), (&[0x7000 | 0xFF], "moveq #-1,d0"),
            (&[0x41FA, 0x0008], "lea ($100a,pc),a0"), (&[0x4E7B, 0x0801], "movec d0,vbr"), (&[0x4C41, 0x0002], "divul.l d1,d2:d0"), (&[0x4C41, 0x0000], "divu.l d1,d0"), (&[0x4C01, 0x1402], "mulu.l d1,d2:d1"),
            (&[0xE9D0, 0x1048], "bfextu (a0){1:8},d1"), (&[0x2030, 0x0C04], "move.l (4,a0,d0.l*4),d0"), (&[0x2030, 0x0115], "move.l ([a0],d0.w),d0"), (&[0x2030, 0x0111], "move.l ([a0,d0.w]),d0"), (&[0xF200, 0x4022], "fadd.l d0,fp0"),
            (&[0xF23C, 0x4480, 0x3F80, 0], "fmove.s #1,fp1"), (&[0xF518], "pflusha"), (&[0xF000, 0x2400], "pflusha"), (&[0xE388], "lsl.l #1,d0"), (&[0xC141], "exg d0,d1"), (&[0x4AFC], "illegal"), (&[0x4E72, 0x2000], "stop #$2000"),
            (&[0x0838, 6, 0x4001], "btst #6,($4001).w"), (&[0xF620, 0x9000], "move16 (a0)+,(a1)+"), (&[0x57C0], "seq d0"), (&[0x4E75], "rts"), (&[0xB308], "cmpm.b (a0)+,(a1)+"), (&[0x00F0, 0x0800, 0x1000], "chk2.b (a0,d1.w),d0"),
        ] {
            assert_eq!(dis(w), t);
        }
    }
}
