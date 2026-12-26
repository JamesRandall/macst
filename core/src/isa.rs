//! The 680x0's instructions as a table, which the disassembler reads one way
//! and the assembler the other.

use std::sync::OnceLock;

/// Addressing modes, as bits: Dn, An, (An), (An)+, -(An), d16(An), indexed, abs.w, abs.l, d16(pc), pc indexed, #.
pub const ALL: u16 = 0xFFF;
pub const DATA: u16 = 0xFFD;
pub const ALT: u16 = 0x1FF;
pub const DALT: u16 = 0x1FD;
pub const MALT: u16 = 0x1FC;
pub const CTL: u16 = 0x7E4;
pub const CALT: u16 = 0x1E4;
/// What the 68020 lets be compared: anything but An and #.
pub const TESTED: u16 = 0x7FD;

#[derive(Clone, Copy, PartialEq, Debug)]
pub enum Arg {
    /// An address in the bottom six bits, of these modes.
    Ea(u16),
    /// The destination of a move, which has its halves the other way round.
    To,
    D0,
    D9,
    A0,
    A9,
    /// (An)+ and -(An), by where the register is.
    Post0,
    Post9,
    Pre0,
    Pre9,
    /// d16(An), always.
    Off0,
    /// As big as the instruction says; or a byte in a word; or a word; or a long.
    Imm,
    ImmB,
    ImmW,
    ImmL,
    /// 1 to 8.
    Quick,
    /// A signed byte.
    Quick8,
    Vector4,
    Vector3,
    Branch,
    Branch16,
    Sr,
    Ccr,
    Usp,
    /// In the word that follows: a register at bit 12 of either sort, or data registers at 12, 6 and 0.
    X12,
    XD12,
    XD6,
    XD0,
    /// Two at once: high:low, or remainder:quotient.
    XPair,
    /// A control register.
    XControl,
    /// Registers for MOVEM.
    XList,
    /// {offset:width}, after an address.
    XField,
    /// Which cache.
    Cache,
    /// (An), whatever the mode bits are used for.
    Ind0,
    /// (An)+ at bit 12 of the word that follows.
    XPost12,
    AbsL,
}
use Arg::*;

#[derive(Clone, Debug)]
pub struct Op {
    pub name: String,
    /// b, w or l; or a space if there's no saying.
    pub size: u8,
    pub word: u16,
    pub mask: u16,
    /// The word after, if there's always one.
    pub ext: Option<u16>,
    pub args: Vec<Arg>,
    /// The first processor to have it: 0, 1, 2, 3, 4 or 6.
    pub cpu: u8,
}

pub const CC: [&str; 16] = ["t", "f", "hi", "ls", "cc", "cs", "ne", "eq", "vc", "vs", "pl", "mi", "ge", "lt", "gt", "le"];

pub const CONTROL: [(&str, u16); 25] = [
    ("sfc", 0), ("dfc", 1), ("cacr", 2), ("tc", 3), ("itt0", 4), ("itt1", 5), ("dtt0", 6), ("dtt1", 7), ("buscr", 8), ("usp", 0x800), ("vbr", 0x801), ("caar", 0x802), ("msp", 0x803), ("isp", 0x804),
    ("mmusr", 0x805), ("urp", 0x806), ("srp", 0x807), ("pcr", 0x808), ("tcr", 3), ("ac0", 4), ("ac1", 5), ("ac2", 6), ("ac3", 7), ("psr", 0x805), ("crp", 0x806),
];

type Sizes = &'static [(u8, u16)];
const N: Sizes = &[(b' ', 0)];
const B: Sizes = &[(b'b', 0)];
const W: Sizes = &[(b'w', 0)];
const L: Sizes = &[(b'l', 0)];
const BWL: Sizes = &[(b'b', 0), (b'w', 0x40), (b'l', 0x80)];
const WL6: Sizes = &[(b'w', 0), (b'l', 0x40)];
const WL8: Sizes = &[(b'w', 0), (b'l', 0x100)];
const MOVE: Sizes = &[(b'b', 0x1000), (b'w', 0x3000), (b'l', 0x2000)];
const MOVEA: Sizes = &[(b'w', 0x3040), (b'l', 0x2040)];

fn build() -> Vec<Op> {
    let mut v: Vec<Op> = vec![];
    let mut put = |name: &str, sizes: Sizes, word: u16, ext: Option<u16>, args: &[Arg], cpu: u8| {
        for (size, bits) in sizes {
            let mut mask = 0xFFFF;
            for a in args {
                mask &= !match a {
                    Ea(_) => 0x3F,
                    To => 0xFC0,
                    D0 | A0 | Post0 | Pre0 | Off0 | Vector3 | Ind0 => 7,
                    D9 | A9 | Post9 | Pre9 | Quick => 0xE00,
                    Quick8 | Branch => 0xFF,
                    Vector4 => 15,
                    Cache => 0xC0,
                    _ => 0,
                };
            }
            v.push(Op { name: name.into(), size: *size, word: word | bits, mask, ext, args: args.to_vec(), cpu });
        }
    };
    let x = Some(0);
    for (n, w) in [("ori", 0x0000), ("andi", 0x0200), ("eori", 0x0A00)] {
        put(n, B, w | 0x3C, None, &[Imm, Ccr], 0);
        put(n, W, w | 0x7C, None, &[Imm, Sr], 0);
        put(n, BWL, w, None, &[Imm, Ea(DALT)], 0);
    }
    put("subi", BWL, 0x0400, None, &[Imm, Ea(DALT)], 0);
    put("addi", BWL, 0x0600, None, &[Imm, Ea(DALT)], 0);
    put("cmpi", BWL, 0x0C00, None, &[Imm, Ea(DALT)], 0);
    put("cmpi", BWL, 0x0C00, None, &[Imm, Ea(TESTED)], 2);
    for (k, z) in [B, W, L].into_iter().enumerate() {
        let k = k as u16 * 0x200;
        put("cas", z, 0x0AC0 + k, x, &[XD0, XD6, Ea(MALT)], 2);
        put("chk2", z, 0x00C0 + k, Some(0x800), &[Ea(CTL), X12], 2);
        put("cmp2", z, 0x00C0 + k, x, &[Ea(CTL), X12], 2);
    }
    put("moves", BWL, 0x0E00, Some(0x800), &[X12, Ea(MALT)], 1);
    put("moves", BWL, 0x0E00, x, &[Ea(MALT), X12], 1);
    put("movep", WL6, 0x0108, None, &[Off0, D9], 0);
    put("movep", WL6, 0x0188, None, &[D9, Off0], 0);
    for (i, n) in ["btst", "bchg", "bclr", "bset"].iter().enumerate() {
        let i = i as u16 * 0x40;
        put(n, N, 0x0100 | i, None, &[D9, Ea(if i == 0 { DATA } else { DALT })], 0);
        put(n, N, 0x0800 | i, None, &[ImmB, Ea(if i == 0 { TESTED } else { DALT })], 0);
    }
    put("movea", MOVEA, 0, None, &[Ea(ALL), A9], 0);
    put("move", MOVE, 0, None, &[Ea(ALL), To], 0);
    put("move", W, 0x40C0, None, &[Sr, Ea(DALT)], 0);
    put("move", W, 0x42C0, None, &[Ccr, Ea(DALT)], 1);
    put("move", W, 0x44C0, None, &[Ea(DATA), Ccr], 0);
    put("move", W, 0x46C0, None, &[Ea(DATA), Sr], 0);
    put("move", L, 0x4E60, None, &[A0, Usp], 0);
    put("move", L, 0x4E68, None, &[Usp, A0], 0);
    for (n, w) in [("negx", 0x4000), ("clr", 0x4200), ("neg", 0x4400), ("not", 0x4600), ("tst", 0x4A00)] {
        put(n, BWL, w, None, &[Ea(DALT)], 0);
    }
    put("tst", BWL, 0x4A00, None, &[Ea(ALL)], 2);
    put("illegal", N, 0x4AFC, None, &[], 0);
    put("tas", B, 0x4AC0, None, &[Ea(DALT)], 0);
    put("ext", W, 0x4880, None, &[D0], 0);
    put("ext", L, 0x48C0, None, &[D0], 0);
    put("extb", L, 0x49C0, None, &[D0], 2);
    put("link", L, 0x4808, None, &[A0, ImmL], 2);
    put("nbcd", B, 0x4800, None, &[Ea(DALT)], 0);
    put("swap", W, 0x4840, None, &[D0], 0);
    put("bkpt", N, 0x4848, None, &[Vector3], 1);
    put("pea", L, 0x4840, None, &[Ea(CTL)], 0);
    put("movem", WL6, 0x4880, x, &[XList, Ea(CALT | 0x10)], 0);
    put("movem", WL6, 0x4C80, x, &[Ea(CTL | 8), XList], 0);
    put("mulu", L, 0x4C00, Some(0x400), &[Ea(DATA), XPair], 2);
    put("muls", L, 0x4C00, Some(0xC00), &[Ea(DATA), XPair], 2);
    put("mulu", L, 0x4C00, x, &[Ea(DATA), XD12], 2);
    put("muls", L, 0x4C00, Some(0x800), &[Ea(DATA), XD12], 2);
    put("divu", L, 0x4C40, Some(0x400), &[Ea(DATA), XPair], 2);
    put("divs", L, 0x4C40, Some(0xC00), &[Ea(DATA), XPair], 2);
    put("divul", L, 0x4C40, x, &[Ea(DATA), XPair], 2);
    put("divsl", L, 0x4C40, Some(0x800), &[Ea(DATA), XPair], 2);
    put("divu", L, 0x4C40, x, &[Ea(DATA), XD12], 2);
    put("divs", L, 0x4C40, Some(0x800), &[Ea(DATA), XD12], 2);
    put("trap", N, 0x4E40, None, &[Vector4], 0);
    put("link", W, 0x4E50, None, &[A0, ImmW], 0);
    put("unlk", N, 0x4E58, None, &[A0], 0);
    for (n, w) in [("reset", 0x4E70), ("nop", 0x4E71), ("rte", 0x4E73), ("rts", 0x4E75), ("trapv", 0x4E76), ("rtr", 0x4E77)] {
        put(n, N, w, None, &[], 0);
    }
    put("stop", N, 0x4E72, None, &[ImmW], 0);
    put("rtd", N, 0x4E74, None, &[ImmW], 1);
    put("movec", L, 0x4E7A, x, &[XControl, X12], 1);
    put("movec", L, 0x4E7B, x, &[X12, XControl], 1);
    put("jsr", N, 0x4E80, None, &[Ea(CTL)], 0);
    put("jmp", N, 0x4EC0, None, &[Ea(CTL)], 0);
    put("lea", L, 0x41C0, None, &[Ea(CTL), A9], 0);
    put("chk", W, 0x4180, None, &[Ea(DATA), D9], 0);
    put("chk", L, 0x4100, None, &[Ea(DATA), D9], 2);
    for (i, c) in CC.iter().enumerate() {
        let i = (i as u16) << 8;
        put(&format!("db{c}"), W, 0x50C8 | i, None, &[D0, Branch16], 0);
        put(&format!("trap{c}"), W, 0x50FA | i, None, &[ImmW], 2);
        put(&format!("trap{c}"), L, 0x50FB | i, None, &[ImmL], 2);
        put(&format!("trap{c}"), N, 0x50FC | i, None, &[], 2);
        put(&format!("s{c}"), B, 0x50C0 | i, None, &[Ea(DALT)], 0);
        let b = match i >> 8 {
            0 => "bra".into(),
            1 => "bsr".into(),
            _ => format!("b{c}"),
        };
        put(&b, N, 0x6000 | i, None, &[Branch], 0);
    }
    put("addq", BWL, 0x5000, None, &[Quick, Ea(ALT)], 0);
    put("subq", BWL, 0x5100, None, &[Quick, Ea(ALT)], 0);
    put("moveq", L, 0x7000, None, &[Quick8, D9], 0);
    put("divu", W, 0x80C0, None, &[Ea(DATA), D9], 0);
    put("divs", W, 0x81C0, None, &[Ea(DATA), D9], 0);
    put("mulu", W, 0xC0C0, None, &[Ea(DATA), D9], 0);
    put("muls", W, 0xC1C0, None, &[Ea(DATA), D9], 0);
    for (n, w) in [("sbcd", 0x8100), ("abcd", 0xC100)] {
        put(n, B, w, None, &[D0, D9], 0);
        put(n, B, w | 8, None, &[Pre0, Pre9], 0);
    }
    for (n, w) in [("pack", 0x8140), ("unpk", 0x8180)] {
        put(n, N, w, None, &[D0, D9, ImmW], 2);
        put(n, N, w | 8, None, &[Pre0, Pre9, ImmW], 2);
    }
    for (n, w) in [("subx", 0x9100), ("addx", 0xD100)] {
        put(n, BWL, w, None, &[D0, D9], 0);
        put(n, BWL, w | 8, None, &[Pre0, Pre9], 0);
    }
    put("cmpm", BWL, 0xB108, None, &[Post0, Post9], 0);
    for (n, w) in [("suba", 0x90C0), ("cmpa", 0xB0C0), ("adda", 0xD0C0)] {
        put(n, WL8, w, None, &[Ea(ALL), A9], 0);
    }
    put("exg", L, 0xC140, None, &[D9, D0], 0);
    put("exg", L, 0xC148, None, &[A9, A0], 0);
    put("exg", L, 0xC188, None, &[D9, A0], 0);
    for (n, w, from) in [("or", 0x8000, DATA), ("sub", 0x9000, ALL), ("cmp", 0xB000, ALL), ("and", 0xC000, DATA), ("add", 0xD000, ALL)] {
        put(n, BWL, w, None, &[Ea(from), D9], 0);
        if n != "cmp" {
            put(n, BWL, w | 0x100, None, &[D9, Ea(MALT)], 0);
        }
    }
    put("eor", BWL, 0xB100, None, &[D9, Ea(DALT)], 0);
    for (i, n) in ["as", "ls", "rox", "ro"].iter().enumerate() {
        for (d, way) in ["r", "l"].iter().enumerate() {
            let (i, d) = (i as u16, (d as u16) << 8);
            let n = format!("{n}{way}");
            put(&n, BWL, 0xE000 | d | i << 3, None, &[Quick, D0], 0);
            put(&n, BWL, 0xE020 | d | i << 3, None, &[D9, D0], 0);
            put(&n, W, 0xE0C0 | d | i << 9, None, &[Ea(MALT)], 0);
        }
    }
    let field = CTL | 1;
    let field_to = CALT | 1;
    for (n, w, args) in [
        ("bftst", 0xE8C0, &[Ea(field), XField][..]), ("bfextu", 0xE9C0, &[Ea(field), XField, XD12]), ("bfchg", 0xEAC0, &[Ea(field_to), XField]), ("bfexts", 0xEBC0, &[Ea(field), XField, XD12]),
        ("bfclr", 0xECC0, &[Ea(field_to), XField]), ("bfffo", 0xEDC0, &[Ea(field), XField, XD12]), ("bfset", 0xEEC0, &[Ea(field_to), XField]), ("bfins", 0xEFC0, &[XD12, Ea(field_to), XField]),
    ] {
        put(n, N, w, x, args, 2);
    }
    for (n, w) in [("cinv", 0xF400), ("cpush", 0xF420)] {
        put(&format!("{n}l"), N, w | 8, None, &[Cache, Ind0], 4);
        put(&format!("{n}p"), N, w | 0x10, None, &[Cache, Ind0], 4);
        put(&format!("{n}a"), N, w | 0x18, None, &[Cache], 4);
    }
    put("pflushn", N, 0xF500, None, &[Ind0], 4);
    put("pflush", N, 0xF508, None, &[Ind0], 4);
    put("pflushan", N, 0xF510, None, &[], 4);
    put("pflusha", N, 0xF518, None, &[], 4);
    put("ptestw", N, 0xF548, None, &[Ind0], 4);
    put("ptestr", N, 0xF568, None, &[Ind0], 4);
    put("move16", N, 0xF620, Some(0x8000), &[Post0, XPost12], 4);
    put("move16", N, 0xF600, None, &[Post0, AbsL], 4);
    put("move16", N, 0xF608, None, &[AbsL, Post0], 4);
    put("move16", N, 0xF610, None, &[Ind0, AbsL], 4);
    put("move16", N, 0xF618, None, &[AbsL, Ind0], 4);
    v
}

pub fn table() -> &'static [Op] {
    static T: OnceLock<Vec<Op>> = OnceLock::new();
    T.get_or_init(build)
}

/// Which mode the bottom six bits are, as a bit number.
pub fn mode(six: u16) -> Option<u32> {
    match (six >> 3 & 7, six & 7) {
        (7, r) if r > 4 => None,
        (7, r) => Some(7 + r as u32),
        (m, _) => Some(m as u32),
    }
}

/// What an opcode is: the first that fits, and any others that do (which the next word tells apart).
pub fn find(word: u16) -> &'static [u16] {
    static T: OnceLock<(Vec<(u32, u8)>, Vec<u16>)> = OnceLock::new();
    let (at, list) = T.get_or_init(|| {
        let t = table();
        let mut list = vec![];
        let mut at = Vec::with_capacity(65536);
        let mut by: Vec<Vec<u16>> = vec![vec![]; 16];
        for (i, o) in t.iter().enumerate() {
            by[o.word as usize >> 12].push(i as u16);
        }
        for w in 0..=0xFFFFu16 {
            let from = list.len();
            for &i in &by[w as usize >> 12] {
                let o = &t[i as usize];
                if w & o.mask != o.word {
                    continue;
                }
                let fits = o.args.iter().all(|a| match a {
                    Ea(m) => mode(w & 0x3F).is_some_and(|b| m >> b & 1 != 0 && !(b == 1 && o.size == b'b')),
                    To => mode(w >> 9 & 7 | w >> 3 & 0x38).is_some_and(|b| DALT >> b & 1 != 0),
                    Cache => w & 0xC0 != 0,
                    Quick8 => w & 0x100 == 0,
                    _ => true,
                });
                if fits {
                    list.push(i);
                }
            }
            at.push((from as u32, (list.len() - from) as u8));
        }
        (at, list)
    });
    let (from, n) = at[word as usize];
    &list[from as usize..from as usize + n as usize]
}

// MARK: The floating-point unit

pub const FPU: [(&str, u8); 66] = [
    ("fmove", 0x00), ("fint", 0x01), ("fsinh", 0x02), ("fintrz", 0x03), ("fsqrt", 0x04), ("flognp1", 0x06), ("fetoxm1", 0x08), ("ftanh", 0x09), ("fatan", 0x0A), ("fasin", 0x0C), ("fatanh", 0x0D), ("fsin", 0x0E), ("ftan", 0x0F),
    ("fetox", 0x10), ("ftwotox", 0x11), ("ftentox", 0x12), ("flogn", 0x14), ("flog10", 0x15), ("flog2", 0x16), ("fabs", 0x18), ("fcosh", 0x19), ("fneg", 0x1A), ("facos", 0x1C), ("fcos", 0x1D), ("fgetexp", 0x1E), ("fgetman", 0x1F),
    ("fdiv", 0x20), ("fmod", 0x21), ("fadd", 0x22), ("fmul", 0x23), ("fsgldiv", 0x24), ("frem", 0x25), ("fscale", 0x26), ("fsglmul", 0x27), ("fsub", 0x28), ("fcmp", 0x38), ("ftst", 0x3A),
    ("fsmove", 0x40), ("fssqrt", 0x41), ("fdmove", 0x44), ("fdsqrt", 0x45), ("fsabs", 0x58), ("fsneg", 0x5A), ("fdabs", 0x5C), ("fdneg", 0x5E), ("fsdiv", 0x60), ("fsadd", 0x62), ("fsmul", 0x63), ("fddiv", 0x64), ("fdadd", 0x66), ("fdmul", 0x67), ("fssub", 0x68), ("fdsub", 0x6C),
    ("fsincos", 0x30), ("fsincos", 0x31), ("fsincos", 0x32), ("fsincos", 0x33), ("fsincos", 0x34), ("fsincos", 0x35), ("fsincos", 0x36), ("fsincos", 0x37), ("", 0xFF), ("", 0xFF), ("", 0xFF), ("", 0xFF), ("", 0xFF),
];
pub const FCC: [&str; 32] = [
    "f", "eq", "ogt", "oge", "olt", "ole", "ogl", "or", "un", "ueq", "ugt", "uge", "ult", "ule", "ne", "t", "sf", "seq", "gt", "ge", "lt", "le", "gl", "gle", "ngle", "ngl", "nle", "nlt", "nge", "ngt", "sne", "st",
];
/// Formats, by their numbers.
pub const FORMATS: &[u8; 7] = b"lsxpwdb";
