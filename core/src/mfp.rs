//! The MFP, a 68901: four timers, sixteen interrupts, and the serial port.

use crate::state::{State, Sync};
use crate::sync_fields;
use std::collections::VecDeque;

/// Which interrupt's which.
pub const BUSY: u8 = 0;
pub const BLITTER: u8 = 3;
pub const TIMER_D: u8 = 4;
pub const TIMER_C: u8 = 5;
pub const ACIA: u8 = 6;
pub const DISC: u8 = 7;
pub const TIMER_B: u8 = 8;
pub const SENT: u8 = 10;
pub const RECEIVED: u8 = 12;
pub const TIMER_A: u8 = 13;
pub const MONO: u8 = 15;
/// The interrupt for each input pin.
const PINS: [u8; 8] = [0, 1, 2, 3, 6, 7, 14, 15];

/// Times are kept in 2^20ths of a clock, as the timers have a crystal of their own.
const FINE: u32 = 20;
/// The processor's clocks for one of the crystal's, that fine.
const RATIO: u64 = ((8_021_248u128 << FINE) / 2_457_600) as u64;
const DIVIDE: [u64; 8] = [0, 4, 10, 16, 50, 64, 100, 200];

#[derive(Clone, Copy, Default, Debug)]
pub struct Timer {
    pub control: u8,
    pub reload: u8,
    /// What's left, when it's stopped or counting events.
    pub count: u8,
    /// When it next runs out.
    ends: u64,
    pub output: bool,
}
sync_fields!(Timer { control, reload, count, ends, output });

impl Timer {
    fn ticking(&self) -> bool {
        self.control & 7 != 0
    }
    fn step(&self) -> u64 {
        DIVIDE[self.control as usize & 7] * RATIO
    }
    fn full(v: u8) -> u64 {
        if v == 0 { 256 } else { v as u64 }
    }
    pub fn now(&self, now: u64) -> u8 {
        if self.ticking() { (self.ends.saturating_sub(now << FINE)).div_ceil(self.step()) as u8 } else { self.count }
    }
    /// How often it runs out, in hertz: 0 if it isn't going by itself.
    pub fn hertz(&self) -> f64 {
        if self.ticking() { 2_457_600.0 / (DIVIDE[self.control as usize & 7] * Timer::full(self.reload)) as f64 } else { 0.0 }
    }
    fn set_control(&mut self, v: u8, now: u64) {
        if v == self.control {
            return;
        }
        self.count = self.now(now);
        self.control = v;
        if self.ticking() {
            self.ends = (now << FINE) + Timer::full(self.count) * self.step();
        }
    }
    fn set_data(&mut self, v: u8) {
        self.reload = v;
        if self.control == 0 {
            self.count = v;
        }
    }
}

#[derive(Default)]
pub struct Mfp {
    /// The pins, as they are.
    pub pins: u8,
    pub gpio: u8,
    pub edge: u8,
    pub direction: u8,
    pub enable: u16,
    pub pending: u16,
    pub service: u16,
    pub mask: u16,
    pub vector: u8,
    pub timers: [Timer; 4],
    /// The next that any of them runs out.
    next: u64,
    pub usart: [u8; 5],
    pub serial_in: VecDeque<u8>,
    pub serial_out: Vec<u8>,
    sending_until: u64,
    receive_at: u64,
    received: Option<u8>,
    level: bool,
}

impl Mfp {
    pub fn reset(&mut self) {
        let (pins, i, o) = (self.pins, std::mem::take(&mut self.serial_in), std::mem::take(&mut self.serial_out));
        *self = Mfp { pins, serial_in: i, serial_out: o, next: u64::MAX, ..Default::default() };
        self.usart[3] = 0x80;
    }
    fn replan(&mut self) {
        self.next = self.timers.iter().filter(|t| t.ticking() && t.control & 8 == 0).map(|t| t.ends).min().unwrap_or(u64::MAX);
        // (Pulse width isn't used by anything, so it's just a delay.)
        let pulse = self.timers.iter().filter(|t| t.ticking() && t.control & 8 != 0).map(|t| t.ends).min().unwrap_or(u64::MAX);
        self.next = self.next.min(pulse);
    }

    pub fn request(&mut self, n: u8) {
        if self.enable >> n & 1 != 0 {
            self.pending |= 1 << n;
            self.update();
        }
    }
    fn update(&mut self) {
        let want = self.pending & self.mask;
        let top = 15u32.checked_sub(want.leading_zeros());
        // One that's being dealt with holds off those below it.
        self.level = top.is_some_and(|t| self.service >> t == 0 || self.vector & 8 == 0);
    }
    #[inline(always)]
    pub fn interrupting(&self) -> bool {
        self.level
    }
    /// The processor's taking it: the vector.
    pub fn acknowledge(&mut self) -> Option<u8> {
        let want = self.pending & self.mask;
        let n = 15u32.checked_sub(want.leading_zeros())? as u8;
        self.pending &= !(1 << n);
        if self.vector & 8 != 0 {
            self.service |= 1 << n;
        }
        self.update();
        Some(self.vector & 0xF0 | n)
    }
    /// One of the input pins changes.
    pub fn pin(&mut self, n: u8, high: bool) {
        let bit = 1 << n;
        if (self.pins & bit != 0) == high {
            return;
        }
        self.pins ^= bit;
        if high == (self.edge & bit != 0) {
            self.request(PINS[n as usize]);
        }
    }

    #[inline(always)]
    pub fn tick(&mut self, now: u64) {
        if now << FINE >= self.next {
            self.expire(now << FINE);
        }
        if now >= self.receive_at || now >= self.sending_until && self.usart[3] & 0x80 == 0 {
            self.serial(now);
        }
    }
    fn expire(&mut self, now: u64) {
        for i in 0..4 {
            let t = &mut self.timers[i];
            while t.ticking() && now >= t.ends {
                t.ends += Timer::full(t.reload) * t.step();
                t.output = !t.output;
                self.request([TIMER_A, TIMER_B, TIMER_C, TIMER_D][i]);
                let t = &self.timers[i];
                debug_assert!(t.step() > 0);
                if i > 3 {
                    break;
                }
                // (Go round again, if it's that quick.)
                if now < t.ends {
                    break;
                }
                return self.expire(now);
            }
        }
        self.replan();
    }
    /// Something timer A or B is counting has happened.
    pub fn event(&mut self, i: usize) {
        let t = &mut self.timers[i];
        if t.control != 8 {
            return;
        }
        t.count = t.count.wrapping_sub(1);
        if t.count == 0 {
            t.count = t.reload;
            self.request(if i == 0 { TIMER_A } else { TIMER_B });
        }
    }

    // MARK: The serial port

    /// A character's length, from timer D.
    fn character(&self) -> u64 {
        let h = self.timers[3].hertz() / 2.0 / 16.0;
        if h > 0.0 { (8_021_248.0 * 10.0 / h) as u64 } else { 8356 }
    }
    fn serial(&mut self, now: u64) {
        if now >= self.sending_until && self.usart[3] & 0x80 == 0 {
            self.usart[3] |= 0x80;
            self.request(SENT);
        }
        if now >= self.receive_at {
            self.receive_at = u64::MAX;
            if self.usart[2] & 1 != 0 && self.received.is_none() {
                if let Some(b) = self.serial_in.pop_front() {
                    self.received = Some(b);
                    self.usart[2] |= 0x80;
                    self.request(RECEIVED);
                }
            }
            self.expect(now);
        }
    }
    pub fn expect(&mut self, now: u64) {
        if !self.serial_in.is_empty() && self.receive_at == u64::MAX {
            self.receive_at = now + self.character();
        }
    }
    /// The interrupts that are quickest to be missed: the pins as a program sees them.
    fn gpip(&self) -> u8 {
        self.gpio & self.direction | self.pins & !self.direction
    }

    pub fn peek(&self, r: u8, now: u64) -> u8 {
        match r {
            0 => self.gpip(),
            1 => self.edge,
            2 => self.direction,
            3 => (self.enable >> 8) as u8,
            4 => self.enable as u8,
            5 => (self.pending >> 8) as u8,
            6 => self.pending as u8,
            7 => (self.service >> 8) as u8,
            8 => self.service as u8,
            9 => (self.mask >> 8) as u8,
            10 => self.mask as u8,
            11 => self.vector,
            12 => self.timers[0].control,
            13 => self.timers[1].control,
            14 => self.timers[2].control << 4 | self.timers[3].control,
            15..=18 => self.timers[r as usize - 15].now(now),
            19..=22 => self.usart[r as usize - 19],
            23 => self.received.unwrap_or(0),
            _ => 0xFF,
        }
    }
    pub fn read(&mut self, r: u8, now: u64) -> u8 {
        let v = self.peek(r, now);
        if r == 23 {
            self.received = None;
            self.usart[2] &= !0x80;
            self.expect(now);
        }
        v
    }
    pub fn write(&mut self, r: u8, v: u8, now: u64) {
        let high = |x: &mut u16| *x = *x & 0xFF | (v as u16) << 8;
        let low = |x: &mut u16| *x = *x & 0xFF00 | v as u16;
        match r {
            0 => self.gpio = v,
            1 => {
                // Changing which edge matters can make one.
                let was = self.edge ^ self.pins;
                self.edge = v;
                let now = self.edge ^ self.pins;
                for n in 0..8 {
                    if was >> n & 1 != 0 && now >> n & 1 == 0 && self.direction >> n & 1 == 0 {
                        self.request(PINS[n]);
                    }
                }
            }
            2 => self.direction = v,
            3 => {
                high(&mut self.enable);
                self.pending &= self.enable;
            }
            4 => {
                low(&mut self.enable);
                self.pending &= self.enable;
            }
            // (Writing ones here does nothing.)
            5 => self.pending &= (v as u16) << 8 | 0xFF,
            6 => self.pending &= v as u16 | 0xFF00,
            7 => self.service &= (v as u16) << 8 | 0xFF,
            8 => self.service &= v as u16 | 0xFF00,
            9 => high(&mut self.mask),
            10 => low(&mut self.mask),
            11 => {
                self.vector = v;
                if v & 8 == 0 {
                    self.service = 0;
                }
            }
            12 | 13 => self.timers[r as usize - 12].set_control(v & 15, now),
            14 => {
                self.timers[2].set_control(v >> 4 & 7, now);
                self.timers[3].set_control(v & 7, now);
            }
            15..=18 => self.timers[r as usize - 15].set_data(v),
            19..=21 => self.usart[r as usize - 19] = if r == 21 { self.usart[2] & 0x80 | v & 0x7F } else { v },
            22 => self.usart[3] = self.usart[3] & 0x80 | v & 0x7F,
            23 => {
                self.serial_out.push(v);
                if self.serial_out.len() > 1 << 20 {
                    self.serial_out.drain(..1 << 19);
                }
                self.usart[3] &= !0x80;
                self.sending_until = now + self.character();
            }
            _ => {}
        }
        if (12..=18).contains(&r) {
            self.replan();
        }
        self.update();
    }
}

impl Sync for Mfp {
    fn sync(&mut self, s: &mut State) {
        self.pins.sync(s);
        self.gpio.sync(s);
        self.edge.sync(s);
        self.direction.sync(s);
        self.enable.sync(s);
        self.pending.sync(s);
        self.service.sync(s);
        self.mask.sync(s);
        self.vector.sync(s);
        self.timers.sync(s);
        self.usart.sync(s);
        s.deque(&mut self.serial_in, 1 << 20);
        self.sending_until.sync(s);
        self.receive_at.sync(s);
        self.received.sync(s);
        if s.loading() {
            self.replan();
            self.update();
        }
    }
}
