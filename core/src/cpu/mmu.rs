//! The memory management units of the 68030 and the 68040 (and 68060).
//! Tables are walked as they'd be, and what was found is remembered.

use super::*;

#[derive(Clone, Default)]
pub struct Mmu {
    /// Translating: either of these being on slows every access down.
    pub on: bool,
    pub tc: u32,
    pub urp: u64,
    pub srp: u64,
    pub itt: [u32; 2],
    pub dtt: [u32; 2],
    pub status: u32,
    pub buscr: u32,
    pub pcr: u32,
    /// The last fault was the MMU's.
    pub missed: bool,
    cache: Vec<Entry>,
}

#[derive(Clone, Copy, Default)]
struct Entry {
    /// The page and function code, plus one so that nothing's 0.
    tag: u64,
    to: u32,
    writable: bool,
    /// Marked as written to.
    modified: bool,
}

const ENTRIES: usize = 256;

impl Mmu {
    pub(super) fn control(&mut self, n: u16, v: u32) {
        match n {
            0x003 => {
                self.tc = v & 0xFFFF;
                self.on = v & 0x8000 != 0;
            }
            0x004 => self.itt[0] = v,
            0x005 => self.itt[1] = v,
            0x006 => self.dtt[0] = v,
            0x007 => self.dtt[1] = v,
            0x008 => self.buscr = v,
            0x805 => self.status = v,
            0x806 => self.urp = v as u64,
            0x807 => self.srp = v as u64,
            0x808 => self.pcr = v,
            _ => {}
        }
        self.flush();
    }
    pub fn flush(&mut self) {
        self.cache.clear();
    }
}

impl Sync for Mmu {
    fn sync(&mut self, s: &mut State) {
        self.on.sync(s);
        self.tc.sync(s);
        self.urp.sync(s);
        self.srp.sync(s);
        self.itt.sync(s);
        self.dtt.sync(s);
        self.status.sync(s);
        self.buscr.sync(s);
        self.pcr.sync(s);
        if s.loading() {
            self.flush();
        }
    }
}

/// What a walk found.
struct Found {
    to: u32,
    writable: bool,
    status: u32,
}

impl Cpu {
    pub(super) fn mmu_translate<B: Bus>(&mut self, b: &mut B, a: u32, fc: u8, write: bool) -> Res<u32> {
        self.mmu.missed = false;
        if fc == 7 {
            return Ok(a);
        }
        let late = self.model >= Model::M68040;
        let (page, transparent) = if late {
            let tt = if fc & 3 == 2 { self.mmu.itt } else { self.mmu.dtt };
            (if self.mmu.tc & 0x4000 != 0 { 13 } else { 12 }, tt.iter().any(|t| matches_040(*t, a, fc)))
        } else {
            (self.mmu.tc >> 20 & 15, self.mmu.dtt.iter().any(|t| matches_030(*t, a, fc, write)))
        };
        if transparent {
            return Ok(a);
        }
        let offset = (1u32 << page) - 1;
        let tag = ((a >> page) as u64) << 3 | fc as u64;
        if self.mmu.cache.is_empty() {
            self.mmu.cache = vec![Entry::default(); ENTRIES];
        }
        let slot = (a >> page) as usize % (ENTRIES / 8) * 8 + fc as usize;
        let e = self.mmu.cache[slot];
        if e.tag == tag + 1 && (!write || e.writable && e.modified) {
            return Ok(e.to | a & offset);
        }
        let found = if late { self.walk_040(b, a, fc, write) } else { self.walk_030(b, a, fc, write) };
        match found {
            Some(f) if !write || f.writable => {
                self.mmu.cache[slot] = Entry { tag: tag + 1, to: f.to & !offset, writable: f.writable, modified: write };
                Ok(f.to & !offset | a & offset)
            }
            _ => {
                self.mmu.missed = true;
                Err(self.bus_error(b, a, write, fc, 4))
            }
        }
    }

    fn walk_040<B: Bus>(&mut self, b: &mut B, a: u32, fc: u8, write: bool) -> Option<Found> {
        let large = self.mmu.tc & 0x4000 != 0;
        let root = if fc & 4 != 0 { self.mmu.srp } else { self.mmu.urp } as u32;
        let mut writable = true;
        let at = root & !0x1FF | a >> 25 << 2;
        let d = b.read32(at);
        if d & 2 == 0 {
            return None;
        }
        writable &= d & 4 == 0;
        b.write32(at, d | 8);
        let at = d & !0x1FF | (a >> 18 & 0x7F) << 2;
        let d = b.read32(at);
        if d & 2 == 0 {
            return None;
        }
        writable &= d & 4 == 0;
        b.write32(at, d | 8);
        let mut at = if large { d & !0x7F | (a >> 13 & 0x1F) << 2 } else { d & !0xFF | (a >> 12 & 0x3F) << 2 };
        let mut d = b.read32(at);
        if d & 3 == 2 {
            at = d & !3;
            d = b.read32(at);
        }
        if d & 3 == 0 {
            return None;
        }
        writable &= d & 4 == 0;
        if d & 0x80 != 0 && fc & 4 == 0 {
            return None;
        }
        let marked = d | 8 | if write && writable { 16 } else { 0 };
        if marked != d {
            b.write32(at, marked);
        }
        let to = if large { d & !0x1FFF } else { d & !0xFFF };
        Some(Found { to, writable, status: to | marked & 0x7F8 | 1 | if writable { 0 } else { 4 } })
    }

    fn walk_030<B: Bus>(&mut self, b: &mut B, a: u32, fc: u8, write: bool) -> Option<Found> {
        let tc = self.mmu.tc;
        let page = tc >> 20 & 15;
        let root = if fc & 4 != 0 && tc & 0x0200_0000 != 0 { self.mmu.srp } else { self.mmu.urp };
        let mut bits = 32 - (tc >> 16 & 15);
        let (mut kind, mut table) = ((root >> 32) as u32 & 3, root as u32 & !15);
        let mut writable = true;
        let mut levels = vec![];
        if tc & 0x0100_0000 != 0 {
            levels.push((3, true));
        }
        for i in [12, 8, 4, 0] {
            match tc >> i & 15 {
                0 => break,
                n => levels.push((n, false)),
            }
        }
        if kind == 1 {
            return Some(Found { to: table.wrapping_add(a), writable, status: 0 });
        }
        for (i, (n, by_fc)) in levels.iter().enumerate() {
            let index = if *by_fc {
                fc as u32
            } else {
                bits -= n;
                a >> bits & ((1 << n) - 1)
            };
            let long = kind == 3;
            let at = table.wrapping_add(index * if long { 8 } else { 4 });
            let mut d = b.read32(at);
            let mut to = if long { b.read32(at.wrapping_add(4)) } else { d };
            writable &= d & 4 == 0;
            if long && d & 0x100 != 0 && fc & 4 == 0 {
                return None;
            }
            let last = i + 1 == levels.len();
            match d & 3 {
                0 => return None,
                1 => {
                    // A page, perhaps with more of the address left over.
                    let marked = d | 8 | if write && writable { 16 } else { 0 };
                    if marked != d {
                        b.write32(at, marked);
                    }
                    let rest = (1u64 << bits) as u32;
                    let to = to & !((1 << page) - 1);
                    return Some(Found { to: to.wrapping_add(a & rest.wrapping_sub(1) & !((1 << page) - 1)), writable, status: (i as u32 + 1) | (!writable as u32) << 11 | (marked & 16) << 5 });
                }
                k if last => {
                    // Indirect: the real one's elsewhere.
                    let at = to & !3;
                    let long = k == 3;
                    d = b.read32(at);
                    to = if long { b.read32(at.wrapping_add(4)) } else { d };
                    if d & 3 != 1 {
                        return None;
                    }
                    writable &= d & 4 == 0;
                    return Some(Found { to: to & !((1 << page) - 1), writable, status: i as u32 + 1 });
                }
                k => {
                    kind = k;
                    table = to & !15;
                }
            }
        }
        None
    }

    /// PFLUSH and PTEST.
    pub(super) fn mmu_040<B: Bus>(&mut self, b: &mut B) -> Res<()> {
        if !self.s {
            return self.privileged(b);
        }
        let op = self.ir;
        let y = (op & 7) as usize;
        match op & 0xE0 {
            0x00 => self.mmu.flush(),
            0x40 | 0x60 if self.model == Model::M68040 => {
                let a = self.a[y];
                let fc = self.dfc;
                let tt = if fc & 3 == 2 { self.mmu.itt } else { self.mmu.dtt };
                self.mmu.status = if tt.iter().any(|t| matches_040(*t, a, fc)) { 3 } else { self.walk_040(b, a, fc, op & 0x20 == 0).map_or(0, |f| f.status) };
            }
            0x80 | 0xC0 if self.model == Model::M68060 => {
                // PLPAW and PLPAR
                let a = self.a[y];
                let fc = self.dfc;
                self.a[y] = self.mmu_translate(b, a, fc, op & 0x40 == 0)?;
            }
            _ => return self.illegal(b),
        }
        self.prefetch(b)
    }

    /// PMOVE, PFLUSH, PLOAD and PTEST.
    pub(super) fn mmu_030<B: Bus>(&mut self, b: &mut B) -> Res<()> {
        if !self.s {
            return self.privileged(b);
        }
        let (mode, y) = (self.ir >> 3 & 7, (self.ir & 7) as usize);
        let w = self.ext(b)?;
        match w >> 13 {
            0 | 2 | 3 => {
                let r = w >> 10 & 7;
                if w >> 13 == 1 {
                    self.mmu.flush();
                    return self.prefetch(b);
                }
                let store = w & 0x200 != 0;
                let a = self.address(b, mode, y, 4)?;
                let part = (w >> 13, r);
                match part {
                    (0, 2) | (0, 3) => {
                        let i = r as usize - 2;
                        if store { self.write(b, a, 4, self.mmu.dtt[i])? } else { self.mmu.dtt[i] = self.read(b, a, 4)? }
                    }
                    (2, 0) => {
                        if store {
                            self.write(b, a, 4, self.mmu.tc)?;
                        } else {
                            self.mmu.tc = self.read(b, a, 4)?;
                        }
                    }
                    (2, 2) | (2, 3) => {
                        if store {
                            let v = if r == 2 { self.mmu.srp } else { self.mmu.urp };
                            self.write(b, a, 4, (v >> 32) as u32)?;
                            self.write(b, a.wrapping_add(4), 4, v as u32)?;
                        } else {
                            let v = (self.read(b, a, 4)? as u64) << 32 | self.read(b, a.wrapping_add(4), 4)? as u64;
                            if r == 2 { self.mmu.srp = v } else { self.mmu.urp = v }
                        }
                    }
                    (3, 0) => {
                        if store { self.write(b, a, 2, self.mmu.status & 0xFFFF)? } else { self.mmu.status = self.read(b, a, 2)? }
                    }
                    _ => return self.illegal(b),
                }
                if !store {
                    self.mmu.flush();
                    self.mmu.on = self.mmu.tc >> 31 != 0;
                }
            }
            // PFLUSH and PLOAD
            1 => self.mmu.flush(),
            4 => {
                let a = self.address(b, mode, y, 4)?;
                let fc = match w & 0x1F {
                    0 => self.sfc,
                    1 => self.dfc,
                    n if n & 0x18 == 8 => self.d[n as usize & 7] as u8 & 7,
                    n => n as u8 & 7,
                };
                self.mmu.status = self.walk_030(b, a, fc, w & 0x200 == 0).map_or(0x400, |f| f.status);
            }
            _ => return self.illegal(b),
        }
        self.prefetch(b)
    }
}

fn matches_040(t: u32, a: u32, fc: u8) -> bool {
    if t & 0x8000 == 0 {
        return false;
    }
    let who = match t >> 13 & 3 {
        0 => fc & 4 == 0,
        1 => fc & 4 != 0,
        _ => true,
    };
    who && ((a >> 24) ^ (t >> 24)) & !(t >> 16) & 0xFF == 0
}
fn matches_030(t: u32, a: u32, fc: u8, write: bool) -> bool {
    if t & 0x8000 == 0 {
        return false;
    }
    let way = t & 0x100 != 0 || (t & 0x200 != 0) != write;
    way && (fc as u32 ^ t >> 4) & !t & 7 == 0 && ((a >> 24) ^ (t >> 24)) & !(t >> 16) & 0xFF == 0
}
