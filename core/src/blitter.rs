//! The blitter, of the Mega ST and everything after it.

use crate::sync_fields;

#[derive(Default, Clone)]
pub struct Blitter {
    pub halftone: [u16; 16],
    pub src_x: i16,
    pub src_y: i16,
    pub src: u32,
    pub masks: [u16; 3],
    pub dst_x: i16,
    pub dst_y: i16,
    pub dst: u32,
    pub x_count: u16,
    pub y_count: u16,
    pub hop: u8,
    pub op: u8,
    pub control: u8,
    pub skew: u8,
    /// Words left of this line.
    pub left: u16,
    pub(crate) buffer: u32,
    /// Accesses left before the processor has its turn, or before it's the blitter's again.
    pub turn: u16,
    pub blits: u64,
    pub words: u64,
}
sync_fields!(Blitter { halftone, src_x, src_y, src, masks, dst_x, dst_y, dst, x_count, y_count, hop, op, control, skew, left, buffer, turn, blits, words });

impl Blitter {
    pub fn busy(&self) -> bool {
        self.control & 0x80 != 0
    }
    pub fn hog(&self) -> bool {
        self.control & 0x40 != 0
    }
    pub fn read(&self, r: u32) -> u16 {
        match r & 0x3E {
            r @ 0..=0x1E => self.halftone[r as usize / 2],
            0x20 => self.src_x as u16,
            0x22 => self.src_y as u16,
            0x24 => (self.src >> 16) as u16,
            0x26 => self.src as u16,
            r @ 0x28..=0x2C => self.masks[(r as usize - 0x28) / 2],
            0x2E => self.dst_x as u16,
            0x30 => self.dst_y as u16,
            0x32 => (self.dst >> 16) as u16,
            0x34 => self.dst as u16,
            0x36 => if self.left > 0 { self.left } else { self.x_count },
            0x38 => self.y_count,
            0x3A => (self.hop as u16) << 8 | self.op as u16,
            _ => (self.control as u16) << 8 | self.skew as u16,
        }
    }
    /// Which half a byte's in is said by `mask`. True if it's been set going.
    pub fn write(&mut self, r: u32, v: u16, mask: u16) -> bool {
        let r = r & 0x3E;
        let v = self.read(r) & !mask | v & mask;
        match r {
            0..=0x1E => self.halftone[r as usize / 2] = v,
            0x20 => self.src_x = (v & !1) as i16,
            0x22 => self.src_y = (v & !1) as i16,
            0x24 => self.src = self.src & 0xFFFF | ((v & 0xFF) as u32) << 16,
            0x26 => self.src = self.src & 0xFF_0000 | (v & !1) as u32,
            0x28..=0x2C => self.masks[(r as usize - 0x28) / 2] = v,
            0x2E => self.dst_x = (v & !1) as i16,
            0x30 => self.dst_y = (v & !1) as i16,
            0x32 => self.dst = self.dst & 0xFFFF | ((v & 0xFF) as u32) << 16,
            0x34 => self.dst = self.dst & 0xFF_0000 | (v & !1) as u32,
            0x36 => (self.x_count, self.left) = (v, 0),
            0x38 => self.y_count = v,
            0x3A => (self.hop, self.op) = ((v >> 8) as u8 & 3, v as u8 & 15),
            _ => {
                self.skew = v as u8 & 0xCF;
                if mask & 0xFF00 != 0 {
                    let was = self.busy();
                    self.control = (v >> 8) as u8 & 0xEF;
                    if self.busy() {
                        if self.y_count == 0 {
                            self.control &= 0x7F;
                            return false;
                        }
                        if !was {
                            self.blits += 1;
                            self.turn = 64;
                        }
                        return true;
                    }
                }
            }
        }
        false
    }

    /// One word: `access` reads (with None) or writes. Returns how many accesses it took.
    pub fn step(&mut self, mut access: impl FnMut(u32, Option<u16>) -> u16) -> u16 {
        let mut n = 0;
        let count = if self.x_count == 0 { 65536 } else { self.x_count as u32 };
        let first = self.left == 0;
        if first {
            self.left = count as u16;
        }
        let last = self.left == 1;
        let (fxsr, nfsr, skew) = (self.skew & 0x80 != 0, self.skew & 0x40 != 0, self.skew & 15);
        let line = self.control as usize & 15;
        // Whether the source matters.
        let uses_source = !matches!(self.op, 0 | 5 | 10 | 15) && (self.hop & 2 != 0) || self.control & 0x20 != 0 && self.hop & 1 != 0;
        let down = self.src_x < 0;
        let mut load = |b: &mut Blitter, n: &mut u16| {
            let w = access(b.src, None) as u32;
            *n += 1;
            b.buffer = if down { b.buffer >> 16 | w << 16 } else { b.buffer << 16 | w };
        };
        if uses_source {
            if first && fxsr {
                load(self, &mut n);
                let end = last && nfsr;
                self.src = self.src.wrapping_add_signed(if end { self.src_y } else { self.src_x } as i32) & 0xFF_FFFE;
            }
            if last && nfsr {
                // (Nothing more's read, but what's there moves along.)
                self.buffer = if down { self.buffer >> 16 } else { self.buffer << 16 };
            } else {
                load(self, &mut n);
                // The last that's read moves on to the next line, whether or not it's the last that's written.
                let end = last || nfsr && self.left == 2;
                self.src = self.src.wrapping_add_signed(if end { self.src_y } else { self.src_x } as i32) & 0xFF_FFFE;
            }
        }
        let source = (self.buffer >> skew) as u16;
        let half = self.halftone[if self.control & 0x20 != 0 { source as usize & 15 } else { line }];
        let s = match self.hop {
            0 => 0xFFFF,
            1 => half,
            2 => source,
            _ => source & half,
        };
        let mask = if first { self.masks[0] } else if last { self.masks[2] } else { self.masks[1] };
        let needs = mask != 0xFFFF || !matches!(self.op, 0 | 3 | 12 | 15);
        let d = if needs {
            n += 1;
            access(self.dst, None)
        } else {
            0
        };
        let r = match self.op {
            0 => 0,
            1 => s & d,
            2 => s & !d,
            3 => s,
            4 => !s & d,
            5 => d,
            6 => s ^ d,
            7 => s | d,
            8 => !s & !d,
            9 => !s ^ d,
            10 => !d,
            11 => s | !d,
            12 => !s,
            13 => !s | d,
            14 => !s | !d,
            _ => 0xFFFF,
        };
        access(self.dst, Some(r & mask | d & !mask));
        n += 1;
        self.words += 1;
        self.left = self.left.wrapping_sub(1);
        if last {
            self.left = 0;
            self.dst = self.dst.wrapping_add_signed(self.dst_y as i32) & 0xFF_FFFE;
            let next = if self.dst_y >= 0 { line + 1 } else { line + 15 } & 15;
            self.control = self.control & 0xF0 | next as u8;
            self.y_count = self.y_count.wrapping_sub(1);
            if self.y_count == 0 {
                self.control &= 0x7F;
            }
        } else {
            self.dst = self.dst.wrapping_add_signed(self.dst_x as i32) & 0xFF_FFFE;
        }
        n
    }
}
