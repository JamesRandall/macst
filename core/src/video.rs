//! The picture: the GLUE chip, which says when lines and frames begin and
//! end, the MMU's counter that fetches them, and the Shifter, which makes
//! the pixels.
//!
//! It goes four of the 68000's clocks at a time, which is a word fetched.
//! The GLUE only compares its counters at certain clocks, so changing the
//! frequency or resolution at the right moment makes it miss one: that's how
//! the borders are opened, and it works here for the same reason.

use crate::state::{State, Sync};

/// Clocks in the longest line, and lines in the longest frame.
pub const LINE: usize = 512;
pub const LINES: usize = 313;
pub const MONO_LINES: usize = 501;
/// Pixels in a whole line, blanking and all: medium resolution's, or for the mono monitor high's.
pub const WIDE: usize = LINE * 2;
pub const MONO_WIDE: usize = 224 * 4;

#[derive(Clone)]
pub struct Frame {
    /// RGBA, `width` to a line.
    pub pixels: Vec<u32>,
    pub width: usize,
    pub lines: usize,
    pub mono: bool,
    pub ntsc: bool,
    /// Where there's been a picture, in its own pixels and lines.
    pub used: Used,
    pub number: u64,
    /// The resolution most of it was in.
    pub resolution: u8,
}
#[derive(Clone, Copy, Debug)]
pub struct Used {
    pub left: u16,
    pub right: u16,
    pub top: u16,
    pub bottom: u16,
}
const NOTHING: Used = Used { left: 9999, right: 0, top: 9999, bottom: 0 };

fn frame() -> Frame {
    Frame { pixels: vec![0xFF00_0000; WIDE * MONO_LINES], width: WIDE, lines: LINES, mono: false, ntsc: false, used: NOTHING, number: 0, resolution: 0 }
}
impl Frame {
    /// What a monitor shows of it: pixels from, lines from, and how many of each.
    pub fn view(&self) -> (usize, usize, usize, usize) {
        if self.mono { (56, 20, 688, 428) } else if self.ntsc { (80, 14, 768, 241) } else { (80, 23, 768, 286) }
    }
    /// Where the picture starts, with its borders as they should be.
    pub fn origin(&self) -> (usize, usize) {
        if self.mono { (80, 34) } else if self.ntsc { (136, 34) } else { (144, 63) }
    }
}

/// A write to one of the video registers, for the debugger to list.
#[derive(Clone, Copy, Debug)]
pub struct Change {
    pub line: u16,
    pub clock: u16,
    pub address: u32,
    pub value: u16,
    pub pc: u32,
}

/// What a tick of the picture means for everything else.
#[derive(Default, Clone, Copy)]
pub struct Signals {
    pub hbl: bool,
    pub vbl: bool,
    /// The display-enable line, as timer B sees it.
    pub enable: bool,
    /// A word was fetched.
    pub fetched: bool,
    pub frame: bool,
}

pub struct Video {
    pub ste: bool,
    /// The high resolution monitor's plugged in.
    pub mono: bool,
    pub base: u32,
    pub counter: u32,
    pub line_offset: u8,
    pub hscroll: u8,
    pub resolution: u8,
    pub sync: u8,
    pub palette: [u16; 16],
    rgba: [u32; 16],
    pub line: u16,
    pub clock: u16,
    pub line_clocks: u16,
    pub frame_number: u64,
    /// Down the screen, and along the line, there's a picture.
    pub down: bool,
    pub along: bool,
    enabled: u8,
    words: [u16; 4],
    count: u8,
    /// What's being shown, and what comes after it when it's scrolled.
    shown: [[u16; 4]; 2],
    left: u8,
    loads: u16,
    scroll: u8,
    total: u16,

    pub frame: Frame,
    pub finished: Frame,
    /// Planes to show, for debuggers.
    pub show_planes: u8,
    used: Used,
    resolutions: [u32; 3],
    pub changes: Vec<Change>,
    pub last_changes: Vec<Change>,
}

impl Default for Video {
    fn default() -> Self {
        let mut v = Video {
            ste: false, mono: false, base: 0, counter: 0, line_offset: 0, hscroll: 0, resolution: 0, sync: 0, palette: [0; 16], rgba: [0xFF00_0000; 16], line: 0, clock: 0, line_clocks: 512, frame_number: 0, down: false, along: false, enabled: 0,
            words: [0; 4], count: 0, shown: [[0; 4]; 2], left: 0, loads: 0, scroll: 0, total: 313, frame: frame(), finished: frame(), show_planes: 0xFF, used: NOTHING, resolutions: [0; 3], changes: vec![], last_changes: vec![],
        };
        v.colours();
        v
    }
}

impl Video {
    pub fn reset(&mut self) {
        (self.base, self.line_offset, self.hscroll, self.sync) = (0, 0, 0, 0);
        self.resolution = if self.mono { 2 } else { 0 };
    }
    /// 50 Hz, 60, or 71 for high resolution.
    pub fn frequency(&self) -> u8 {
        if self.resolution == 2 { 71 } else if self.sync & 2 != 0 { 50 } else { 60 }
    }
    pub fn lines(&self) -> u16 {
        self.total
    }
    /// How far it's got through the frame, as a debugger wants it.
    pub fn set_colour(&mut self, i: usize, v: u16) {
        self.palette[i] = v & if self.ste { 0xFFF } else { 0x777 };
        self.rgba[i] = self.rgb(self.palette[i]);
    }
    fn colours(&mut self) {
        for i in 0..16 {
            self.rgba[i] = self.rgb(self.palette[i]);
        }
    }
    /// A colour as a pixel. The STE's fourth bit is the lowest one, though it's written at the top.
    pub fn rgb(&self, v: u16) -> u32 {
        let part = |shift: u16| {
            let n = (v >> shift & 15) as u32;
            if self.ste { ((n & 7) << 1 | n >> 3) * 17 } else { (n & 7) * 255 / 7 }
        };
        0xFF00_0000 | part(0) << 16 | part(4) << 8 | part(8)
    }
    /// The same, as a web page would have it.
    pub fn web(&self, v: u16) -> u32 {
        let c = self.rgb(v);
        (c & 0xFF) << 16 | c & 0xFF00 | c >> 16 & 0xFF
    }

    #[inline(always)]
    pub fn wants_word(&self) -> bool {
        self.down && self.along
    }

    /// Four clocks. `word` is what's at the counter.
    #[inline]
    pub fn tick(&mut self, word: impl FnOnce(u32) -> u16) -> Signals {
        let mut s = Signals::default();
        let c = self.clock;
        let f = self.frequency();
        // STE lines that scroll are fetched sixteen clocks early.
        let early = if self.ste && self.hscroll & 15 != 0 { 16 } else { 0 };
        match c {
            0 => {
                s.hbl = true;
                s.vbl = self.line == 0;
                self.line_clocks = 512;
            }
            4 if f == 71 => self.start(),
            36 if f == 60 && early > 0 => self.start(),
            40 if f == 50 && early > 0 => self.start(),
            52 if f == 60 && early == 0 => self.start(),
            56 => {
                if f == 50 && early == 0 {
                    self.start();
                }
                self.line_clocks = match f { 71 => 224, 60 => 508, _ => 512 };
            }
            164 if f == 71 => self.stop(),
            372 if f == 60 => self.stop(),
            376 if f == 50 => self.stop(),
            464 => self.stop(),
            _ => {}
        }
        if self.wants_word() {
            self.words[self.count as usize & 3] = word(self.counter);
            self.counter = self.counter.wrapping_add(2) & 0x3F_FFFE;
            self.count += 1;
            s.fetched = true;
        }
        self.draw(c);
        if self.count == 4 {
            self.count = 0;
            self.shown[0] = self.shown[1];
            self.shown[1] = self.words;
            self.loads += 1;
            if self.scroll == 0 || self.loads > 1 {
                self.left = 4;
            }
        }
        // (It takes a while to get to the timer.)
        self.enabled = self.enabled << 1 | self.wants_word() as u8;
        s.enable = self.enabled & 0x40 != 0;
        self.clock += 4;
        if self.clock >= self.line_clocks {
            self.next_line(&mut s);
        }
        s
    }
    fn start(&mut self) {
        if !self.along {
            self.along = true;
            self.count = 0;
            self.loads = 0;
            self.scroll = if self.ste { self.hscroll & 15 } else { 0 };
        }
    }
    fn stop(&mut self) {
        if self.along {
            self.along = false;
            if self.down && self.ste {
                self.counter = self.counter.wrapping_add(self.line_offset as u32 * 2) & 0x3F_FFFE;
            }
        }
    }

    fn next_line(&mut self, s: &mut Signals) {
        self.clock = 0;
        self.along = false;
        self.line += 1;
        let f = self.frequency();
        let (first, last, total) = match f { 50 => (63, 263, 313), 60 => (34, 234, 263), _ => (34, 434, 501) };
        if self.line == first {
            self.down = true;
        } else if self.line == last || f != 71 && self.line == 309 {
            self.down = false;
        }
        if self.line + 3 == total {
            self.counter = self.base;
        }
        if self.line >= total {
            self.line = 0;
            self.down = false;
            self.total = total;
            self.frame_end(total, f);
            s.frame = true;
        }
    }

    fn frame_end(&mut self, lines: u16, f: u8) {
        self.frame_number += 1;
        self.frame.lines = lines as usize;
        self.frame.width = if self.mono { MONO_WIDE } else { WIDE };
        self.frame.mono = self.mono;
        self.frame.ntsc = f == 60;
        self.frame.used = self.used;
        self.frame.number = self.frame_number;
        self.frame.resolution = (0..3).max_by_key(|i| self.resolutions[*i]).unwrap() as u8;
        self.resolutions = [0; 3];
        self.used = NOTHING;
        std::mem::swap(&mut self.frame, &mut self.finished);
        std::mem::swap(&mut self.changes, &mut self.last_changes);
        self.changes.clear();
    }

    /// Four clocks' worth of pixels: eight of medium resolution, or sixteen of high.
    #[inline]
    fn draw(&mut self, c: u16) {
        let y = self.line as usize;
        let on = self.left > 0;
        let at = (4 - self.left as usize) * 4;
        if on {
            self.left -= 1;
        }
        if self.mono {
            if c >= 224 {
                return;
            }
            let x = c as usize * 4;
            let to = y * MONO_WIDE + x;
            let Some(out) = self.frame.pixels.get_mut(to..to + 16) else { return };
            if !on || self.resolution != 2 {
                out.fill(0xFF00_0000);
                return;
            }
            let w = self.shown[1][at / 4];
            let flip = self.palette[0] & 1 == 0;
            for (i, o) in out.iter_mut().enumerate() {
                let black = (w >> (15 - i) & 1 != 0) != flip;
                *o = if black && self.show_planes & 1 != 0 { 0xFF00_0000 } else { 0xFFFF_FFFF };
            }
        } else {
            let x = c as usize * 2;
            let to = y * WIDE + x;
            let fifty = self.frequency() == 50;
            let Some(out) = self.frame.pixels.get_mut(to..to + 8) else { return };
            // Between lines and frames the beam's off.
            if !on {
                let blank = c < 28 || c >= 484 || y < 16 || fifty && y >= 310;
                out.fill(if blank { 0xFF00_0000 } else { self.rgba[0] });
                return;
            }
            let (a, b, h) = (&self.shown[0], &self.shown[1], self.scroll as usize);
            match self.resolution {
                0 => {
                    for i in 0..4 {
                        let k = at + i + h;
                        let (w, k) = if h == 0 { (b, k) } else if k < 16 { (a, k) } else { (b, k - 16) };
                        let s = 15 - k;
                        let v = (w[0] >> s & 1 | (w[1] >> s & 1) << 1 | (w[2] >> s & 1) << 2 | (w[3] >> s & 1) << 3) as u8 & self.show_planes;
                        let p = self.rgba[v as usize & 15];
                        out[i * 2] = p;
                        out[i * 2 + 1] = p;
                    }
                }
                1 => {
                    for (i, o) in out.iter_mut().enumerate() {
                        let k = at * 2 + i + h;
                        let (w, k) = if h == 0 { (b, k) } else if k < 32 { (a, k) } else { (b, k - 32) };
                        let (p, s) = (k / 16 * 2, 15 - k % 16);
                        let v = (w[p] >> s & 1 | (w[p + 1] >> s & 1) << 1) as u8 & self.show_planes;
                        *o = self.rgba[v as usize & 3];
                    }
                }
                // A colour monitor can't follow it.
                _ => out.fill(0xFF00_0000),
            }
        }
        self.resolutions[self.resolution.min(2) as usize] += 1;
        let (x, n) = if self.mono { (c * 4, 16) } else { (c * 2, 8) };
        let u = &mut self.used;
        u.left = u.left.min(x);
        u.right = u.right.max(x + n);
        u.top = u.top.min(self.line);
        u.bottom = u.bottom.max(self.line + 1);
    }

    /// Notes a write to a register.
    pub fn note(&mut self, address: u32, value: u16, pc: u32) {
        if self.changes.len() < 20_000 {
            self.changes.push(Change { line: self.line, clock: self.clock, address, value, pc });
        }
    }
}

impl Sync for Video {
    fn sync(&mut self, s: &mut State) {
        self.base.sync(s);
        self.counter.sync(s);
        self.line_offset.sync(s);
        self.hscroll.sync(s);
        self.resolution.sync(s);
        self.sync.sync(s);
        self.palette.sync(s);
        self.line.sync(s);
        self.clock.sync(s);
        self.line_clocks.sync(s);
        self.frame_number.sync(s);
        self.down.sync(s);
        self.along.sync(s);
        self.enabled.sync(s);
        self.words.sync(s);
        self.count.sync(s);
        self.shown.sync(s);
        self.left.sync(s);
        self.loads.sync(s);
        self.scroll.sync(s);
        self.total.sync(s);
        if s.loading() {
            self.colours();
            self.changes.clear();
        }
    }
}
