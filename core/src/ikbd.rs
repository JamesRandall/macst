//! The keyboard, which has a processor of its own (an HD6301): it looks
//! after the mouse, the joysticks and a clock too, and talks to the ST down
//! a serial line. What it does is done here; its program isn't run.
//! The two chips on the ST's end of that line and of MIDI are here as well.

use crate::state::{State, Sync};
use crate::sync_fields;
use std::collections::VecDeque;

/// The processor's clocks for a character to and from the keyboard, and MIDI.
const CHARACTER: u64 = 10_267;
const MIDI: u64 = 2_567;
/// How often it says where the joysticks and mouse have got to.
const POLL: u64 = 24_000;

/// What's plugged into the two ports, and what's being done to it.
#[derive(Clone, Copy, PartialEq, Default, Debug)]
pub struct Port {
    /// 0 a mouse, 1 a joystick, 2 nothing.
    pub kind: u8,
    /// Up 1, down 2, left 4, right 8; fire (the left button) 16, the right button 32.
    pub bits: u16,
}
sync_fields!(Port { kind, bits });

/// A 6850.
#[derive(Clone)]
pub struct Acia {
    pub control: u8,
    received: u8,
    full: bool,
    overrun: bool,
    /// When what's being sent will have gone.
    sent_at: u64,
    pub incoming: VecDeque<u8>,
    next_in: u64,
    each: u64,
}
sync_fields!(Acia { control, received, full, overrun, sent_at, next_in, each });

impl Acia {
    fn new(each: u64) -> Acia {
        Acia { control: 0, received: 0, full: false, overrun: false, sent_at: 0, incoming: VecDeque::new(), next_in: u64::MAX, each }
    }
    pub fn status(&self, now: u64) -> u8 {
        self.full as u8 | ((now >= self.sent_at) as u8) << 1 | (self.overrun as u8) << 5 | (self.irq(now) as u8) << 7
    }
    pub fn irq(&self, now: u64) -> bool {
        self.control & 0x80 != 0 && (self.full || self.overrun) || self.control & 0x60 == 0x20 && now >= self.sent_at
    }
    fn push(&mut self, b: &[u8], now: u64) {
        if self.incoming.len() > 4096 {
            return;
        }
        if self.incoming.is_empty() && self.next_in == u64::MAX {
            self.next_in = now + self.each;
        }
        self.incoming.extend(b);
    }
    fn tick(&mut self, now: u64) {
        if now >= self.next_in {
            match self.incoming.pop_front() {
                Some(b) => {
                    if self.full {
                        self.overrun = true;
                    } else {
                        (self.received, self.full) = (b, true);
                    }
                    self.next_in = now + self.each;
                }
                None => self.next_in = u64::MAX,
            }
        }
    }
    pub fn peek(&self, data: bool, now: u64) -> u8 {
        if data { self.received } else { self.status(now) }
    }
    fn read(&mut self, data: bool, now: u64) -> u8 {
        let v = self.peek(data, now);
        if data {
            (self.full, self.overrun) = (false, false);
        }
        v
    }
}

#[derive(Clone, Copy, PartialEq, Default, Debug)]
#[repr(u8)]
enum Mouse {
    Off,
    #[default]
    Relative,
    Absolute,
    Keys,
}
#[derive(Clone, Copy, PartialEq, Default, Debug)]
#[repr(u8)]
enum Stick {
    Off,
    #[default]
    Event,
    Ask,
    Monitor,
    Keys,
}

pub struct Ikbd {
    pub keyboard: Acia,
    pub midi: Acia,
    pub midi_out: Vec<u8>,
    pub ports: [Port; 2],
    down: [bool; 128],
    pub caps: bool,
    /// A command that's arriving.
    command: Vec<u8>,
    /// Bytes still to come of something it's been told to remember.
    loading: u16,
    mouse: Mouse,
    stick: Stick,
    paused: bool,
    button_action: u8,
    threshold: [u8; 2],
    scale: [u8; 2],
    limit: [u16; 2],
    pub place: [i32; 2],
    upside_down: bool,
    /// How far it's moved and hasn't said.
    moved: [i32; 2],
    buttons: u8,
    /// Buttons since it was last asked, for the absolute mode.
    clicked: u8,
    sticks: [u8; 2],
    next_poll: u64,
    monitor: u64,
    monitor_at: u64,
    ready_at: u64,
    /// The time it thinks it is, less the machine's.
    pub epoch: i64,
}

impl Default for Ikbd {
    fn default() -> Self {
        Ikbd {
            keyboard: Acia::new(CHARACTER), midi: Acia::new(MIDI), midi_out: vec![], ports: [Port { kind: 0, bits: 0 }, Port { kind: 1, bits: 0 }], down: [false; 128], caps: false, command: vec![], loading: 0, mouse: Mouse::Relative, stick: Stick::Event, paused: false,
            button_action: 0, threshold: [1; 2], scale: [1; 2], limit: [320, 200], place: [0; 2], upside_down: false, moved: [0; 2], buttons: 0, clicked: 0, sticks: [0; 2], next_poll: POLL, monitor: 0, monitor_at: u64::MAX, ready_at: u64::MAX, epoch: 0,
        }
    }
}

const HZ: u64 = 8_021_248;

impl Ikbd {
    /// The ACIAs, as the RESET instruction leaves them. (The keyboard's own processor carries on.)
    pub fn reset(&mut self) {
        self.keyboard = Acia::new(CHARACTER);
        self.midi = Acia::new(MIDI);
        self.command.clear();
    }
    pub fn power_cycle(&mut self) {
        *self = Ikbd { ports: self.ports.map(|p| Port { kind: p.kind, bits: 0 }), epoch: self.epoch, ..Default::default() };
    }
    fn defaults(&mut self) {
        (self.mouse, self.stick, self.paused, self.button_action, self.upside_down) = (Mouse::Relative, Stick::Event, false, 0, false);
        (self.threshold, self.scale, self.moved, self.loading) = ([1; 2], [1; 2], [0; 2], 0);
    }
    fn say(&mut self, b: &[u8], now: u64) {
        if !self.paused {
            self.keyboard.push(b, now);
        }
    }
    pub fn pending(&self) -> usize {
        self.keyboard.incoming.len()
    }

    // MARK: From outside

    pub fn is_down(&self, k: u8) -> bool {
        self.down[k as usize & 127]
    }
    pub fn key(&mut self, k: u8, down: bool, now: u64) {
        let k = k & 0x7F;
        if self.down[k as usize] == down {
            return;
        }
        self.down[k as usize] = down;
        if k == 0x3A && down {
            self.caps = !self.caps;
        }
        self.say(&[k | (!down as u8) << 7], now);
    }
    pub fn mouse(&mut self, x: i8, y: i8) {
        self.moved[0] += x as i32;
        self.moved[1] += y as i32;
    }

    // MARK: What it's doing

    #[inline(always)]
    pub fn tick(&mut self, now: u64) {
        if now >= self.keyboard.next_in {
            self.keyboard.tick(now);
        }
        if now >= self.midi.next_in {
            self.midi.tick(now);
        }
        if now >= self.next_poll {
            self.poll(now);
        }
    }
    pub fn irq(&self, now: u64) -> bool {
        self.keyboard.irq(now) || self.midi.irq(now)
    }
    fn stick_bits(&self, p: usize) -> u8 {
        let p = &self.ports[p];
        if p.kind == 1 { (p.bits & 15) as u8 | ((p.bits & 16 != 0) as u8) << 7 } else { 0 }
    }
    fn poll(&mut self, now: u64) {
        self.next_poll = now + POLL;
        if now >= self.ready_at {
            self.ready_at = u64::MAX;
            self.keyboard.push(&[0xF1], now);
        }
        // (Not until it's said the last lot.)
        if self.pending() > 6 {
            return;
        }
        let sticks = [self.stick_bits(0), self.stick_bits(1)];
        // Either port's fire button is one of the mouse's: port 0's its left, and port 1's its right.
        let p = self.ports[0];
        let mut b = 0;
        if p.kind == 0 {
            b |= ((p.bits & 16 != 0) as u8) << 1 | (p.bits & 32 != 0) as u8;
        } else {
            b |= (sticks[0] >> 7) << 1;
        }
        b |= sticks[1] >> 7;
        self.report_mouse(b, now);
        match self.stick {
            Stick::Event => {
                for i in 0..2 {
                    // (While there's a mouse port 0's for that, and both fire buttons are the mouse's.)
                    let mask = if matches!(self.mouse, Mouse::Off | Mouse::Keys) { 0xFF } else if i == 0 { 0 } else { 0x7F };
                    let v = sticks[i] & mask;
                    if v != self.sticks[i] {
                        self.sticks[i] = v;
                        self.say(&[0xFE | i as u8, v], now);
                    }
                }
            }
            Stick::Monitor if now >= self.monitor_at => {
                self.monitor_at = now + self.monitor;
                let fire = (sticks[0] >> 7) << 1 | sticks[1] >> 7;
                self.say(&[fire, (sticks[0] & 15) << 4 | sticks[1] & 15], now);
            }
            Stick::Keys => {
                // The arrows, for port 0.
                let v = sticks[0];
                let was = std::mem::replace(&mut self.sticks[0], v);
                for (bit, k) in [(1, 0x48), (2, 0x50), (4, 0x4B), (8, 0x4D), (0x80, 0x74)] {
                    if (v ^ was) & bit != 0 {
                        self.say(&[k | (v & bit == 0) as u8 * 0x80], now);
                    }
                }
            }
            _ => {}
        }
    }
    fn report_mouse(&mut self, b: u8, now: u64) {
        let changed = b ^ self.buttons;
        self.buttons = b;
        if self.button_action & 4 != 0 {
            // As if they were keys.
            for (bit, k) in [(2, 0x74), (1, 0x75)] {
                if changed & bit != 0 {
                    self.say(&[k | (b & bit == 0) as u8 * 0x80], now);
                }
            }
        }
        match self.mouse {
            Mouse::Off => self.moved = [0; 2],
            Mouse::Relative => {
                let far = (0..2).any(|i| self.moved[i].unsigned_abs() >= self.threshold[i].max(1) as u32);
                if far || changed != 0 && self.button_action & 4 == 0 {
                    let mut d = [0; 2];
                    for i in 0..2 {
                        d[i] = self.moved[i].clamp(-127, 127);
                        self.moved[i] -= d[i];
                    }
                    if self.upside_down {
                        d[1] = -d[1];
                    }
                    self.say(&[0xF8 | b, d[0] as i8 as u8, d[1] as i8 as u8], now);
                }
            }
            Mouse::Absolute => {
                for i in 0..2 {
                    let s = self.scale[i].max(1) as i32;
                    let n = self.moved[i] / s;
                    self.moved[i] -= n * s;
                    let n = if i == 1 && self.upside_down { -n } else { n };
                    self.place[i] = (self.place[i] + n).clamp(0, self.limit[i] as i32);
                }
                let c = &mut self.clicked;
                for (bit, on) in [(1, 0), (2, 2)] {
                    if changed & bit != 0 {
                        *c |= if b & bit != 0 { 1 << on } else { 2 << on };
                    }
                }
                if changed & b != 0 && self.button_action & 1 != 0 || changed & !b != 0 && self.button_action & 2 != 0 {
                    self.whereabouts(now);
                }
            }
            Mouse::Keys => {
                for (i, (less, more)) in [(0x4B, 0x4D), (0x48, 0x50)].iter().enumerate() {
                    let s = self.scale[i].max(1) as i32;
                    if self.moved[i].abs() >= s {
                        let k = if self.moved[i] < 0 { *less } else { *more };
                        self.moved[i] -= s * self.moved[i].signum();
                        self.say(&[k, k | 0x80], now);
                    }
                }
            }
        }
    }
    fn whereabouts(&mut self, now: u64) {
        let (x, y) = (self.place[0] as u16, self.place[1] as u16);
        let c = std::mem::take(&mut self.clicked);
        self.say(&[0xF7, c, (x >> 8) as u8, x as u8, (y >> 8) as u8, y as u8], now);
    }

    // MARK: What it's told

    fn obey(&mut self, v: u8, now: u64) {
        if self.loading > 0 {
            self.loading -= 1;
            return;
        }
        self.command.push(v);
        let c = std::mem::take(&mut self.command);
        let need = match c[0] {
            0x07 | 0x17 | 0x80 => 2,
            0x09 => 5,
            0x0A | 0x0B | 0x0C | 0x21 | 0x22 => 3,
            0x0E => 6,
            0x19 | 0x1B => 7,
            0x20 => 4,
            _ => 1,
        };
        if c.len() < need {
            self.command = c;
            return;
        }
        // Anything but another pause sets it talking again.
        if c[0] != 0x13 {
            self.paused = false;
        }
        let word = |i: usize| (c[i] as u16) << 8 | c[i + 1] as u16;
        match c[0] {
            0x07 => self.button_action = c[1],
            0x08 => (self.mouse, self.moved) = (Mouse::Relative, [0; 2]),
            0x09 => {
                (self.mouse, self.limit, self.moved) = (Mouse::Absolute, [word(1), word(3)], [0; 2]);
            }
            0x0A => (self.mouse, self.scale) = (Mouse::Keys, [c[1], c[2]]),
            0x0B => self.threshold = [c[1], c[2]],
            0x0C => self.scale = [c[1], c[2]],
            0x0D => self.whereabouts(now),
            0x0E => self.place = [word(2) as i32, word(4) as i32],
            0x0F => self.upside_down = true,
            0x10 => self.upside_down = false,
            0x12 => self.mouse = Mouse::Off,
            0x13 => self.paused = true,
            // (Joystick modes take port 0 from the mouse.)
            0x14 => (self.stick, self.mouse, self.sticks) = (Stick::Event, Mouse::Off, [0; 2]),
            0x15 => (self.stick, self.mouse) = (Stick::Ask, Mouse::Off),
            0x16 => {
                let s = [0xFD, self.stick_bits(0), self.stick_bits(1)];
                self.say(&s, now);
            }
            0x17 => (self.stick, self.monitor, self.monitor_at) = (Stick::Monitor, c[1].max(1) as u64 * HZ / 100, now),
            0x19 => (self.stick, self.mouse) = (Stick::Keys, Mouse::Off),
            0x1A => self.stick = Stick::Off,
            0x1B => {
                let n = |b: u8| (b >> 4) as i64 * 10 + (b & 15) as i64;
                let year = if n(c[1]) < 80 { 2000 } else { 1900 } + n(c[1]);
                if (1..=12).contains(&n(c[2])) {
                    let t = crate::fs::days(year, n(c[2]), n(c[3])) * 86400 + n(c[4]) * 3600 + n(c[5]) * 60 + n(c[6]);
                    self.epoch = t - (now / HZ) as i64;
                }
            }
            0x1C => {
                let t = crate::fs::when(self.time(now));
                let b = |n: i64| ((n % 100 / 10) << 4 | n % 10) as u8;
                self.say(&[0xFC, b(t[0]), b(t[1]), b(t[2]), b(t[3]), b(t[4]), b(t[5])], now);
            }
            0x20 => self.loading = c[3] as u16,
            0x21 => self.say(&[0xF6, 0x20, 0, 0, 0, 0, 0, 0], now),
            0x80 if c[1] == 1 => {
                self.defaults();
                self.keyboard.incoming.clear();
                self.ready_at = now + HZ / 16;
            }
            // What's it been told? In the same bytes that would tell it.
            0x87 => self.answer(&[7, self.button_action], now),
            0x88..=0x8A => {
                let (m, l, s) = (self.mouse, self.limit, self.scale);
                match m {
                    Mouse::Absolute => self.answer(&[9, (l[0] >> 8) as u8, l[0] as u8, (l[1] >> 8) as u8, l[1] as u8], now),
                    Mouse::Keys => self.answer(&[0x0A, s[0], s[1]], now),
                    _ => self.answer(&[8], now),
                }
            }
            0x8B => self.answer(&[0x0B, self.threshold[0], self.threshold[1]], now),
            0x8C => self.answer(&[0x0C, self.scale[0], self.scale[1]], now),
            0x8F | 0x90 => self.answer(&[if self.upside_down { 0x0F } else { 0x10 }], now),
            0x92 => self.answer(&[if self.mouse == Mouse::Off { 0x12 } else { 0 }], now),
            0x94 | 0x95 | 0x99 => self.answer(&[match self.stick { Stick::Event => 0x14, Stick::Ask => 0x15, _ => 0x19 }], now),
            0x9A => self.answer(&[if self.stick == Stick::Off { 0x1A } else { 0 }], now),
            _ => {}
        }
    }
    fn answer(&mut self, b: &[u8], now: u64) {
        let mut v = [0; 8];
        v[0] = 0xF6;
        v[1..=b.len()].copy_from_slice(b);
        self.say(&v, now);
    }
    pub fn time(&self, now: u64) -> i64 {
        self.epoch + (now / HZ) as i64
    }

    // MARK: The ACIAs, as the ST has them: control and data for each

    pub fn peek(&self, r: u32, now: u64) -> u8 {
        if r & 4 == 0 { &self.keyboard } else { &self.midi }.peek(r & 2 != 0, now)
    }
    pub fn read(&mut self, r: u32, now: u64) -> u8 {
        if r & 4 == 0 { &mut self.keyboard } else { &mut self.midi }.read(r & 2 != 0, now)
    }
    pub fn write(&mut self, r: u32, v: u8, now: u64) {
        let keyboard = r & 4 == 0;
        let a = if keyboard { &mut self.keyboard } else { &mut self.midi };
        if r & 2 == 0 {
            a.control = v;
            if v & 3 == 3 {
                (a.full, a.overrun, a.sent_at) = (false, false, now);
            }
            return;
        }
        a.sent_at = now.max(a.sent_at) + a.each;
        if keyboard {
            self.obey(v, now);
        } else {
            self.midi_out.push(v);
            if self.midi_out.len() > 1 << 16 {
                self.midi_out.drain(..1 << 15);
            }
        }
    }
    /// How it's set up, for the debugger.
    pub fn modes(&self) -> (String, String) {
        (format!("{:?}", self.mouse).to_lowercase(), format!("{:?}", self.stick).to_lowercase())
    }
}

impl Sync for Ikbd {
    fn sync(&mut self, s: &mut State) {
        for a in [&mut self.keyboard, &mut self.midi] {
            a.sync(s);
            s.deque(&mut a.incoming, 1 << 16);
        }
        self.ports.sync(s);
        self.down.sync(s);
        self.caps.sync(s);
        s.vec(&mut self.command, 64);
        self.loading.sync(s);
        let (mut m, mut j) = (self.mouse as u8, self.stick as u8);
        m.sync(s);
        j.sync(s);
        self.mouse = [Mouse::Off, Mouse::Relative, Mouse::Absolute, Mouse::Keys][m as usize & 3];
        self.stick = [Stick::Off, Stick::Event, Stick::Ask, Stick::Monitor, Stick::Keys][j as usize % 5];
        self.paused.sync(s);
        self.button_action.sync(s);
        self.threshold.sync(s);
        self.scale.sync(s);
        self.limit.sync(s);
        self.place.sync(s);
        self.upside_down.sync(s);
        self.moved.sync(s);
        self.buttons.sync(s);
        self.clicked.sync(s);
        self.sticks.sync(s);
        self.next_poll.sync(s);
        self.monitor.sync(s);
        self.monitor_at.sync(s);
        self.ready_at.sync(s);
        self.epoch.sync(s);
    }
}
