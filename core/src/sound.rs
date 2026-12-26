//! Sound: the YM2149, which also looks after the printer's port and says
//! which drive's in use; and the STE's DMA sound, with its volume and tone
//! controls. Both end up as 48 kHz stereo.

use crate::state::{State, Sync};
use crate::sync_fields;

/// The processor's clocks to each step of the YM's own counters.
const STEP: u64 = 32;
/// Logarithmic: 1.5 decibels to each of the envelope's 32 levels.
fn levels() -> &'static [f32; 32] {
    static T: std::sync::OnceLock<[f32; 32]> = std::sync::OnceLock::new();
    T.get_or_init(|| std::array::from_fn(|i| if i < 2 { 0.0 } else { 10f32.powf((i as f32 - 31.0) * 1.5 / 20.0) }))
}

#[derive(Clone, Default)]
struct Voice {
    count: u16,
    high: bool,
}
sync_fields!(Voice { count, high });

pub struct Sound {
    pub registers: [u8; 16],
    pub selected: u8,
    voices: [Voice; 3],
    noise: u32,
    noise_count: u8,
    noise_half: bool,
    envelope: u8,
    envelope_count: u32,
    envelope_done: bool,
    /// How far it's been worked out to.
    at: u64,

    pub dma: Dma,

    // Out to the speaker.
    sum: [f64; 2],
    summed: f64,
    next_sample: f64,
    per_sample: f64,
    dc: [f64; 2],
    last: [f64; 2],
    tone: [[f32; 2]; 2],
    pub output: Vec<f32>,
    /// Whether anyone's listening.
    pub wanted: bool,
    /// The lowpass of the ST's own output, and what the user says about it: 0 as it was, 1 off.
    pub filter: u8,
    smooth: [f32; 2],
    /// Bits for voices to silence: 0 to 2 the YM's, 3 the DMA sound.
    pub muted: u8,
    /// How far apart the YM's voices are, which on the real one is not at all.
    pub separation: f32,
    pub scope: Vec<Vec<i8>>,
    scope_step: u8,
}

impl Default for Sound {
    fn default() -> Self {
        Sound {
            registers: [0; 16], selected: 0, voices: Default::default(), noise: 1, noise_count: 0, noise_half: false, envelope: 0, envelope_count: 0, envelope_done: false, at: 0, dma: Dma::default(), sum: [0.0; 2], summed: 0.0, next_sample: 0.0, per_sample: 8_021_248.0 / 48_000.0,
            dc: [0.0; 2], last: [0.0; 2], tone: [[0.0; 2]; 2], output: vec![], wanted: true, filter: 0, smooth: [0.0; 2], muted: 0, separation: 0.0, scope: vec![vec![0; 1024]; 4], scope_step: 0,
        }
    }
}

impl Sound {
    pub fn reset(&mut self) {
        self.registers = [0; 16];
        // (Both ports float high.)
        self.registers[14] = 0xFF;
        self.registers[7] = 0xFF;
        self.dma = Dma { ste: self.dma.ste, ..Default::default() };
    }
    pub fn resume(&mut self, now: u64) {
        self.at = now / STEP * STEP;
        self.next_sample = now as f64;
        (self.sum, self.summed) = ([0.0; 2], 0.0);
    }

    pub fn write(&mut self, v: u8, now: u64) {
        let r = self.selected as usize;
        if r > 15 {
            return;
        }
        self.run_to(now);
        const MASK: [u8; 16] = [255, 15, 255, 15, 255, 15, 31, 255, 31, 31, 31, 255, 255, 15, 255, 255];
        self.registers[r] = v & MASK[r];
        if r == 13 {
            (self.envelope, self.envelope_count, self.envelope_done) = (0, 0, false);
        }
    }
    pub fn read(&self) -> u8 {
        self.registers.get(self.selected as usize).copied().unwrap_or(0xFF)
    }
    pub fn period(&self, voice: usize) -> u16 {
        (self.registers[voice * 2] as u16 | (self.registers[voice * 2 + 1] as u16) << 8).max(1)
    }
    pub fn envelope_period(&self) -> u32 {
        (self.registers[11] as u32 | (self.registers[12] as u32) << 8).max(1)
    }
    fn envelope_level(&self) -> u8 {
        let shape = self.registers[13];
        let e = self.envelope & 31;
        let attack = shape & 4 != 0;
        if self.envelope_done {
            // Held: at the end it got to, or the other if it alternates; nothing if it doesn't continue.
            if shape & 8 == 0 {
                return 0;
            }
            return if attack != (shape & 2 != 0) { 31 } else { 0 };
        }
        let up = attack != (shape & 10 == 10 && self.envelope & 32 != 0);
        if up { e } else { 31 - e }
    }

    /// Works out the sound as far as now. (Whatever changes it asks for this first.)
    pub fn run_to(&mut self, now: u64) {
        if now.saturating_sub(self.at) > 1 << 24 {
            self.resume(now);
        }
        while self.at + STEP <= now {
            self.at += STEP;
            self.step();
        }
    }
    fn step(&mut self) {
        let mixer = self.registers[7];
        for i in 0..3 {
            let p = self.period(i);
            let v = &mut self.voices[i];
            v.count += 1;
            if v.count >= p {
                v.count = 0;
                v.high = !v.high;
            }
        }
        self.noise_count += 1;
        if self.noise_count >= self.registers[6].max(1) {
            self.noise_count = 0;
            self.noise_half = !self.noise_half;
            if self.noise_half {
                self.noise = self.noise >> 1 | ((self.noise ^ self.noise >> 3) & 1) << 16;
            }
        }
        // (It goes through its 32 levels at twice the rate of a tone's 16.)
        self.envelope_count += 2;
        if self.envelope_count >= self.envelope_period() * 2 {
            self.envelope_count = 0;
            if !self.envelope_done {
                self.envelope = self.envelope.wrapping_add(1) & 63;
                let shape = self.registers[13];
                if self.envelope & 31 == 0 && (shape & 8 == 0 || shape & 1 != 0) {
                    self.envelope_done = true;
                }
            }
        }
        if !self.wanted {
            return;
        }
        let e = self.envelope_level();
        let l = levels();
        let mut out = [0f32; 3];
        for i in 0..3 {
            let tone = self.voices[i].high || mixer >> i & 1 != 0;
            let noise = self.noise & 1 != 0 || mixer >> (i + 3) & 1 != 0;
            let volume = self.registers[8 + i];
            let level = if volume & 16 != 0 { e } else if volume == 0 { 0 } else { volume * 2 + 1 };
            // (A voice that's switched off is still at its volume, which is how samples are played.)
            if tone && noise && self.muted >> i & 1 == 0 {
                out[i] = l[level as usize & 31];
            }
        }
        self.scope_step += 1;
        if self.scope_step >= 5 {
            self.scope_step = 0;
            for (i, o) in out.iter().enumerate() {
                self.scope[i].remove(0);
                self.scope[i].push((o * 127.0) as i8);
            }
            self.scope[3].remove(0);
            self.scope[3].push(((self.dma.level[0] as i16 + self.dma.level[1] as i16) / 2) as i8);
        }
        let s = self.separation;
        let mid = (out[0] + out[1] + out[2]) / 3.0;
        let ym = [mid + s * (out[0] - out[2]) / 3.0, mid + s * (out[2] - out[0]) / 3.0];
        for k in 0..2 {
            let d = if self.muted & 8 == 0 { self.dma.level[k] as f32 / 128.0 * 0.6 } else { 0.0 };
            let v = if self.dma.ste { (if self.dma.mix() { ym[k] } else { 0.0 } + d) * self.dma.gain(k) } else { ym[k] };
            self.sum[k] += v as f64;
        }
        self.summed += 1.0;
        if self.at as f64 >= self.next_sample {
            self.next_sample += self.per_sample;
            self.sample();
        }
    }
    fn sample(&mut self) {
        let n = self.summed.max(1.0);
        for k in 0..2 {
            let v = self.sum[k] / n;
            // What's constant isn't heard.
            let y = v - self.last[k] + 0.9985 * self.dc[k];
            (self.last[k], self.dc[k]) = (v, y);
            let mut y = y as f32;
            if self.filter != 1 {
                self.smooth[k] += (y - self.smooth[k]) * 0.75;
                y = self.smooth[k];
            }
            if self.dma.ste {
                let (bass, treble) = self.dma.tone();
                let t = &mut self.tone[k];
                t[0] += (y - t[0]) * 0.03;
                t[1] += (y - t[1]) * 0.55;
                y = t[0] * bass + (t[1] - t[0]) + (y - t[1]) * treble;
            }
            self.output.push((y * 0.9).clamp(-1.0, 1.0));
        }
        (self.sum, self.summed) = ([0.0; 2], 0.0);
        // (Nobody's taking it.)
        if self.output.len() > 96_000 {
            self.output.drain(..48_000);
        }
    }
}

/// The STE's sound DMA, and the Microwire bus to its mixer.
#[derive(Clone)]
pub struct Dma {
    pub ste: bool,
    pub control: u8,
    pub mode: u8,
    pub start: u32,
    pub end: u32,
    /// What's being played: the registers can be changed meanwhile.
    pub counter: u32,
    stop: u32,
    pub level: [i8; 2],
    next: u64,
    pub wire_data: u16,
    pub wire_mask: u16,
    wire_until: u64,
    /// The mixer's: master, left, right, bass, treble, and how the YM's mixed in.
    pub mixer: [u8; 6],
}
impl Default for Dma {
    fn default() -> Self {
        Dma { ste: false, control: 0, mode: 0, start: 0, end: 0, counter: 0, stop: 0, level: [0; 2], next: u64::MAX, wire_data: 0, wire_mask: 0, wire_until: 0, mixer: [40, 20, 20, 6, 6, 1] }
    }
}
sync_fields!(Dma { control, mode, start, end, counter, stop, level, next, wire_data, wire_mask, wire_until, mixer });

impl Dma {
    pub fn playing(&self) -> bool {
        self.control & 1 != 0
    }
    pub fn hertz(&self) -> f64 {
        8_021_248.0 / self.interval() as f64
    }
    fn interval(&self) -> u64 {
        // 6258, 12517, 25033 and 50066 Hz.
        1280 >> (self.mode & 3)
    }
    fn mix(&self) -> bool {
        self.mixer[5] != 2
    }
    fn gain(&self, k: usize) -> f32 {
        let db = |v: u8, most: u8| if v == 0 { 0.0 } else { 10f32.powf((v.min(most) as f32 - most as f32) * 2.0 / 20.0) };
        db(self.mixer[0], 40) * db(self.mixer[1 + k], 20)
    }
    fn tone(&self) -> (f32, f32) {
        let g = |v: u8| 10f32.powf((v.min(12) as f32 - 6.0) * 2.0 / 20.0);
        (g(self.mixer[3]), g(self.mixer[4]))
    }
    pub fn set_control(&mut self, v: u8, now: u64) {
        let was = self.playing();
        self.control = v & 3;
        if self.playing() && !was {
            (self.counter, self.stop) = (self.start, self.end);
            self.next = now + self.interval();
        } else if !self.playing() {
            self.next = u64::MAX;
        }
    }
    #[inline(always)]
    pub fn due(&self, now: u64) -> bool {
        now >= self.next
    }
    /// Plays the next sample. True if that's the end of the frame.
    pub fn play(&mut self, read: impl Fn(u32) -> u8) -> bool {
        self.next += self.interval();
        if self.counter == self.stop {
            self.finish();
            return true;
        }
        if self.mode & 0x80 != 0 {
            let v = read(self.counter) as i8;
            self.level = [v, v];
            self.counter += 1;
        } else {
            self.level = [read(self.counter) as i8, read(self.counter + 1) as i8];
            self.counter += 2;
        }
        self.counter &= 0xFF_FFFF;
        if self.counter == self.stop {
            self.finish();
            return true;
        }
        false
    }
    fn finish(&mut self) {
        if self.control & 2 != 0 {
            (self.counter, self.stop) = (self.start, self.end);
        } else {
            self.control = 0;
            self.next = u64::MAX;
            self.level = [0, 0];
        }
    }
    /// Something's been sent to the mixer: eleven bits, of which the mask says which.
    pub fn send(&mut self, now: u64) {
        self.wire_until = now + 128;
        let bits: Vec<u16> = (0..16).rev().filter(|i| self.wire_mask >> i & 1 != 0).map(|i| self.wire_data >> i & 1).collect();
        if bits.len() < 11 {
            return;
        }
        let v = bits[bits.len() - 11..].iter().fold(0, |v, b| v << 1 | b);
        if v >> 9 != 2 {
            return;
        }
        let n = (v & 63) as u8;
        match v >> 6 & 7 {
            0 => self.mixer[5] = n & 3,
            1 => self.mixer[3] = n & 15,
            2 => self.mixer[4] = n & 15,
            3 => self.mixer[0] = n,
            4 => self.mixer[2] = n & 31,
            5 => self.mixer[1] = n & 31,
            _ => {}
        }
    }
    /// The mask goes round while it's being sent, which is how programs know it's done.
    pub fn wire_mask_now(&self, now: u64) -> u16 {
        if now >= self.wire_until { self.wire_mask } else { self.wire_mask.rotate_left(16 - (self.wire_until - now) as u32 / 8) }
    }
    pub fn wire_data_now(&self, now: u64) -> u16 {
        if now >= self.wire_until { 0 } else { self.wire_data.unbounded_shl(16 - (self.wire_until - now) as u32 / 8) }
    }
}

impl Sync for Sound {
    fn sync(&mut self, s: &mut State) {
        self.registers.sync(s);
        self.selected.sync(s);
        self.voices.sync(s);
        self.noise.sync(s);
        self.noise_count.sync(s);
        self.noise_half.sync(s);
        self.envelope.sync(s);
        self.envelope_count.sync(s);
        self.envelope_done.sync(s);
        self.at.sync(s);
        self.dma.sync(s);
    }
}
