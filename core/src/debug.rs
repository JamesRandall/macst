//! The debugger: breakpoints of every sort, stepping, tracing and profiling.
//! None of it changes what the machine does, only when it stops.

use crate::asm::Program;
use crate::board::{Access, Board, Watch, WATCH_READ, WATCH_WRITE};
use crate::disasm;
use crate::expr::{self, Scope};
use crate::machine::{ST, Stop};
use crate::{names, prg};
use crate::symbols::Symbols;
use std::collections::{HashMap, HashSet, VecDeque};
use std::hash::{BuildHasherDefault, Hasher};

#[derive(Clone, Copy, PartialEq, Debug)]
pub enum Kind {
    Execute,
    Read,
    Write,
    Access,
    /// The processor takes an interrupt, of a level or any.
    Interrupt,
    /// An exception that isn't an interrupt: by its vector, or 0 for the ones that mean something's gone wrong.
    Exception,
    /// The picture gets to a line.
    Scanline,
}
pub const KINDS: [(&str, Kind); 7] =
    [("execute", Kind::Execute), ("read", Kind::Read), ("write", Kind::Write), ("access", Kind::Access), ("interrupt", Kind::Interrupt), ("exception", Kind::Exception), ("scanline", Kind::Scanline)];

#[derive(Clone, Debug)]
pub struct Breakpoint {
    pub id: u32,
    pub kind: Kind,
    pub address: u32,
    pub length: u32,
    /// Only when this is true (if it isn't empty).
    pub condition: String,
    /// Write this to the log, and carry on.
    pub log: String,
    /// Let it pass this many times first.
    pub ignore: u32,
    pub hits: u32,
    pub enabled: bool,
    /// A source line it's for, in a program that isn't in memory yet: or one of its labels, with a line of 0.
    pub line: Option<(String, u32)>,
}

/// What a step is waiting for.
#[derive(Clone, PartialEq, Debug)]
pub enum Goal {
    Instructions(u64),
    /// An address, with the stack at least this high (so not in a deeper call).
    At { pc: u32, sp: u32 },
    /// The stack above this: the call's returned.
    Out(u32),
    Frame(u64),
    /// A line of the picture, after a time.
    Scanline(u16, u64),
    Interrupt(u64),
    /// Another source line: `over` stays out of calls; `away` is where a call being stepped over returns to.
    Line { file: String, line: u32, over: bool, away: Option<(u32, u32)> },
    /// The program being started gets to its first instruction.
    Program,
}

#[derive(Clone, Debug, Default)]
pub struct Reason {
    /// "breakpoint" or "step".
    pub kind: String,
    pub text: String,
    pub breakpoint: Option<u32>,
}

#[derive(Clone, Copy)]
pub struct Traced {
    pub pc: u32,
    pub op: [u16; 5],
    pub at: u64,
    /// The registers after it.
    pub d: [u32; 8],
    pub a: [u32; 8],
    pub sr: u16,
}

pub struct LogLine {
    pub number: u64,
    pub at: u64,
    pub text: String,
}

#[derive(Default)]
pub struct Quick(u64);
impl Hasher for Quick {
    fn finish(&self) -> u64 {
        self.0
    }
    fn write(&mut self, b: &[u8]) {
        for b in b {
            self.write_u32(*b as u32);
        }
    }
    fn write_u32(&mut self, v: u32) {
        self.0 = (self.0 ^ v as u64).wrapping_mul(0x9E37_79B9_7F4A_7C15).rotate_left(23);
    }
}
type Set = HashSet<u32, BuildHasherDefault<Quick>>;
/// Clocks spent on, and times through, each address.
pub type Profile = HashMap<u32, (u64, u32), BuildHasherDefault<Quick>>;

/// A program GEMDOS is about to load, whose sections haven't got addresses yet.
pub struct Pending {
    pub program: Program,
    /// How far each of its sections is from the start.
    layout: Vec<u32>,
    /// Its first words, as far as the first thing that depends on where it is.
    first: Vec<u16>,
}
impl Pending {
    pub fn new(program: Program) -> Option<Pending> {
        let layout = prg::layout(&program);
        let s = program.sections.iter().zip(&layout).find(|(s, at)| **at == 0 && !s.data.is_empty())?.0;
        let end = s.relocs.iter().map(|r| r.0 as usize).min().unwrap_or(s.data.len()).min(s.data.len()).min(256);
        let first: Vec<u16> = s.data[..end & !1].chunks(2).map(|c| u16::from_be_bytes([c[0], c[1]])).collect();
        (!first.is_empty()).then_some(Pending { program, layout, first })
    }
    /// Where all its sections are, if it's in memory at `pc`: its base page is just before it, and says so.
    fn found(&self, b: &Board, pc: u32) -> Option<Vec<u32>> {
        if b.peek32(pc.wrapping_sub(248)) != pc || !self.first.iter().enumerate().all(|(i, w)| b.peek16(pc.wrapping_add(i as u32 * 2)) == *w) {
            return None;
        }
        // All of it has to be as it should.
        for (x, at) in self.program.sections.iter().zip(&self.layout) {
            for k in (0..x.data.len().min(4096)).step_by(16) {
                if !x.relocs.iter().any(|r| (r.0..r.0 + 4).contains(&(k as u32))) && b.peek8(pc.wrapping_add(at + k as u32)) != x.data[k] {
                    return None;
                }
            }
        }
        Some(self.layout.iter().map(|l| pc.wrapping_add(*l)).collect())
    }
    /// Where it is, if it's already been loaded somewhere.
    fn search(&self, b: &Board) -> Option<Vec<u32>> {
        let first = self.first[0].to_be_bytes();
        let d = &b.ram.data;
        (256..d.len().saturating_sub(4)).step_by(2).filter(|at| d[*at..*at + 2] == first).find_map(|at| self.found(b, at as u32))
    }
}

pub struct Debugger {
    pub breakpoints: Vec<Breakpoint>,
    next_id: u32,
    /// Addresses with an execution breakpoint; and ranges of them.
    marked: Set,
    ranges: Vec<(u32, u32)>,
    any_execute: bool,
    any_interrupt: bool,
    any_exception: bool,
    any_line: bool,
    pub goal: Option<Goal>,
    pub reason: Option<Reason>,
    /// Don't stop at the instruction execution's resuming from (the time it was at).
    pub pass: u64,
    pub trace_on: bool,
    pub trace: VecDeque<Traced>,
    pub trace_size: usize,
    pub profile_on: bool,
    pub profile: Profile,
    pub log: VecDeque<LogLine>,
    pub log_total: u64,
    pub pending: Option<Pending>,
    line_was: u16,
}

impl Default for Debugger {
    fn default() -> Self {
        Debugger {
            breakpoints: vec![], next_id: 1, marked: Set::default(), ranges: vec![], any_execute: false, any_interrupt: false, any_exception: false, any_line: false, goal: None, reason: None, pass: u64::MAX, trace_on: false,
            trace: VecDeque::new(), trace_size: 1 << 16, profile_on: false, profile: Profile::default(), log: VecDeque::new(), log_total: 0, pending: None, line_was: 0,
        }
    }
}

/// Registers, symbols and memory, for expressions.
pub struct View<'a> {
    pub c: &'a ST,
    pub symbols: &'a Symbols,
}
impl Scope for View<'_> {
    fn name(&self, n: &str) -> Option<i64> {
        let (r, half) = match n.rsplit_once('.') {
            Some((r, "w" | "W")) => (r, 0xFFFF),
            Some((r, "b" | "B")) => (r, 0xFF),
            Some((r, "l" | "L")) => (r, u32::MAX),
            _ => (n, u32::MAX),
        };
        register(self.c, r).map(|v| i64::from(v & half)).or_else(|| self.symbols.address(n).map(i64::from))
    }
    fn read(&self, a: u32, bytes: u32) -> u32 {
        read(self.c, a, bytes)
    }
}
pub fn read(c: &ST, a: u32, bytes: u32) -> u32 {
    (0..bytes).fold(0, |v, i| v << 8 | c.board.peek8(a.wrapping_add(i)) as u32)
}

/// A register's value, or something else about the machine.
pub fn register(c: &ST, n: &str) -> Option<u32> {
    let l = n.to_lowercase();
    let z = &c.cpu;
    let b = l.as_bytes();
    if let [k @ (b'd' | b'a'), i @ b'0'..=b'7'] = b {
        let i = (i - b'0') as usize;
        return Some(if *k == b'd' { z.d[i] } else { z.a[i] });
    }
    let (usp, isp, msp) = z.stacks();
    Some(match l.as_str() {
        "pc" => z.pc,
        "sp" => z.a[7],
        "sr" => z.sr() as u32,
        "ccr" => z.ccr() as u32,
        "usp" => usp,
        "ssp" | "isp" => isp,
        "msp" => msp,
        "vbr" => z.vbr,
        "cacr" => z.cacr,
        "sfc" => z.sfc as u32,
        "dfc" => z.dfc as u32,
        "carry" => z.c as u32,
        "overflow" => z.v as u32,
        "zero" => z.z as u32,
        "negative" => z.n as u32,
        "extend" => z.x as u32,
        "supervisor" => z.s as u32,
        "ipl" => z.mask as u32,
        "frame" => c.board.video.frame_number as u32,
        "scanline" | "vpos" => c.board.video.line as u32,
        "hpos" => c.board.video.clock as u32,
        "cycles" => c.board.now as u32,
        "blitting" => c.board.blitter.busy() as u32,
        "videobase" => c.board.video.base,
        _ => return None,
    })
}

pub fn set_register(c: &mut ST, n: &str, v: u32) -> bool {
    let l = n.to_lowercase();
    let b = l.as_bytes();
    let z = &mut c.cpu;
    if let [k @ (b'd' | b'a'), i @ b'0'..=b'7'] = b {
        let i = (i - b'0') as usize;
        *if *k == b'd' { &mut z.d[i] } else { &mut z.a[i] } = v;
        return true;
    }
    match l.as_str() {
        "pc" => z.set_pc(&mut c.board, v),
        "sp" => z.a[7] = v,
        "sr" => z.set_sr(v as u16),
        "ccr" => z.set_ccr(v as u16),
        "usp" => z.set_stack(0, v),
        "ssp" | "isp" => z.set_stack(1, v),
        "msp" => z.set_stack(2, v),
        "vbr" => z.vbr = v,
        "cacr" => z.cacr = v,
        "sfc" => z.sfc = v as u8 & 7,
        "dfc" => z.dfc = v as u8 & 7,
        _ => {
            let on = v != 0;
            match l.as_str() {
                "carry" => z.c = on,
                "overflow" => z.v = on,
                "zero" => z.z = on,
                "negative" => z.n = on,
                "extend" => z.x = on,
                _ => return false,
            }
        }
    }
    true
}

pub struct CallFrame {
    pub pc: u32,
    /// Where it was called, on the stack.
    pub sp: u32,
    /// What was called: 0 if it can't be told.
    pub function: u32,
}

/// What a call just before an address calls, and how long it is.
fn call_before(c: &ST, ret: u32) -> Option<(u32, u32)> {
    let b = &c.board;
    let w = |back: u32| b.peek16(ret.wrapping_sub(back));
    if w(6) == 0x4EB9 {
        return Some((6, b.peek32(ret.wrapping_sub(4))));
    }
    let two = w(4);
    let near = |v: u32| ret.wrapping_sub(2).wrapping_add(v);
    match two {
        0x6100 => return Some((4, near(w(2) as i16 as u32))),
        0x4EB8 => return Some((4, w(2) as i16 as u32)),
        0x4EBA => return Some((4, near(w(2) as i16 as u32))),
        _ if two & 0xFFF8 == 0x4EA8 || two & 0xFFF8 == 0x4EB0 || two == 0x4EBB => return Some((4, 0)),
        _ => {}
    }
    let one = w(2);
    if one & 0xFFF8 == 0x4E90 {
        return Some((2, 0));
    }
    (one >> 8 == 0x61 && one & 0xFF != 0 && one & 0xFF != 0xFF && one & 1 == 0).then(|| (2, ret.wrapping_add(one as u8 as i8 as u32)))
}

/// The calls that led here: longs on the stack that come just after a JSR or BSR.
pub fn call_stack(c: &ST) -> Vec<CallFrame> {
    let b = &c.board;
    let mut out = vec![CallFrame { pc: c.cpu.pc, sp: c.cpu.a[7], function: 0 }];
    let mut sp = c.cpu.a[7];
    let end = sp.saturating_add(2048);
    while sp < end && out.len() < 40 && b.is_memory(sp) {
        let ret = b.peek32(sp);
        let ok = ret & 1 == 0 && ret > 0x100 && ret >> 24 == 0 && b.is_memory(ret);
        if let Some((n, function)) = if ok { call_before(c, ret) } else { None } {
            out.last_mut().unwrap().function = function;
            out.push(CallFrame { pc: ret.wrapping_sub(n), sp, function: 0 });
            sp += 4;
        } else {
            sp += 2;
        }
    }
    out
}

impl Debugger {
    pub fn add(&mut self, kind: Kind, address: u32, length: u32) -> &mut Breakpoint {
        let id = self.next_id;
        self.next_id += 1;
        self.breakpoints.push(Breakpoint { id, kind, address, length: length.max(1), condition: String::new(), log: String::new(), ignore: 0, hits: 0, enabled: true, line: None });
        self.breakpoints.last_mut().unwrap()
    }

    /// Call after changing the breakpoints.
    pub fn refresh(&mut self, b: &mut Board) {
        self.marked.clear();
        self.ranges.clear();
        (self.any_execute, self.any_interrupt, self.any_exception, self.any_line) = (false, false, false, false);
        b.watches.clear();
        for p in self.breakpoints.iter().filter(|b| b.enabled && b.line.is_none()) {
            let kinds = match p.kind {
                Kind::Execute => {
                    self.any_execute = true;
                    if p.length <= 1024 {
                        self.marked.extend(p.address..p.address.saturating_add(p.length));
                    } else {
                        self.ranges.push((p.address, p.length));
                    }
                    continue;
                }
                Kind::Interrupt => {
                    self.any_interrupt = true;
                    continue;
                }
                Kind::Exception => {
                    self.any_exception = true;
                    continue;
                }
                Kind::Scanline => {
                    self.any_line = true;
                    continue;
                }
                Kind::Read => WATCH_READ,
                Kind::Write => WATCH_WRITE,
                Kind::Access => WATCH_READ | WATCH_WRITE,
            };
            b.watches.push(Watch { from: p.address & 0xFF_FFFF, length: p.length, kinds });
        }
        b.watch_any = !b.watches.is_empty();
        b.hit = None;
    }

    pub fn active(&self, b: &Board) -> bool {
        self.any_execute || self.any_interrupt || self.any_exception || self.any_line || b.watch_any || self.goal.is_some() || self.trace_on || self.profile_on || self.pending.is_some()
    }

    pub fn write_log(&mut self, at: u64, text: String) {
        self.log_total += 1;
        self.log.push_back(LogLine { number: self.log_total, at, text });
        if self.log.len() > 10_000 {
            self.log.pop_front();
        }
    }

    /// `ST::run`, watching.
    pub fn run(&mut self, c: &mut ST, target: u64, frame: bool, symbols: &mut Symbols) -> Stop {
        self.reason = None;
        let number = c.board.video.frame_number;
        while c.board.now < target {
            if c.board.now != self.pass || self.pending.is_some() {
                if let Some(r) = self.before(c, symbols) {
                    self.reason = Some(r);
                    self.goal = None;
                    return Stop::Debugger;
                }
            }
            if self.step(c, symbols) {
                self.goal = None;
                return Stop::Debugger;
            }
            if matches!(self.goal, Some(Goal::Scanline(line, after)) if c.board.now > after && c.board.video.line == line) {
                return self.reached("a scanline");
            }
            if c.board.video.frame_number != number {
                if matches!(self.goal, Some(Goal::Frame(n)) if c.board.video.frame_number >= n) {
                    return self.reached("a frame");
                }
                if frame {
                    return Stop::Frame;
                }
            }
        }
        Stop::Time
    }

    fn reached(&mut self, what: &str) -> Stop {
        self.goal = None;
        self.reason = Some(stepped(&format!("Stepped to {what}.")));
        Stop::Debugger
    }

    /// One instruction, recorded. True if something in it should stop the machine.
    fn step(&mut self, c: &mut ST, symbols: &Symbols) -> bool {
        let (pc, at, sp) = (c.cpu.pc, c.board.now, c.cpu.a[7]);
        let (interrupts, exceptions) = (c.cpu.interrupts, c.cpu.exceptions);
        let over = matches!(self.goal, Some(Goal::Line { over: true, away: None, .. }));
        let op = if self.trace_on || over { [0u32, 2, 4, 6, 8].map(|i| c.board.peek16(pc.wrapping_add(i))) } else { [0; 5] };
        let instructions = c.cpu.instructions;
        c.step();
        let ran = c.cpu.instructions != instructions;
        if self.profile_on && ran {
            let p = self.profile.entry(pc).or_insert((0, 0));
            p.0 += c.board.now - at;
            p.1 = p.1.saturating_add(1);
        }
        if self.trace_on && ran {
            if self.trace.len() >= self.trace_size {
                self.trace.pop_front();
            }
            self.trace.push_back(Traced { pc, op, at, d: c.cpu.d, a: c.cpu.a, sr: c.cpu.sr() });
        }
        if let Some(h) = c.board.hit.take() {
            if let Some(r) = self.watched(c, symbols, pc, &h) {
                self.reason = Some(r);
                return true;
            }
        }
        if self.any_interrupt && c.cpu.interrupts != interrupts {
            let level = c.cpu.mask as u32;
            for n in 0..self.breakpoints.len() {
                let b = &self.breakpoints[n];
                if b.enabled && b.kind == Kind::Interrupt && (b.address == 0 || b.address == level) {
                    if let Some(r) = self.hit(n, c, symbols, &format!("A level {level} interrupt, at {}", symbols.name(pc))) {
                        self.reason = Some(r);
                        return true;
                    }
                }
            }
        }
        if self.any_exception && c.cpu.exceptions != exceptions && c.cpu.interrupts == interrupts {
            let v = c.cpu.vector;
            for n in 0..self.breakpoints.len() {
                let b = &self.breakpoints[n];
                // (Calls to the system, by TRAP or line A, aren't things gone wrong, nor is a ROM finding out which processor it has.)
                let probing = pc >= 0xE0_0000 && matches!(v, 2 | 4 | 8 | 10 | 11);
                if b.enabled && b.kind == Kind::Exception && (b.address == v as u32 || b.address == 0 && !probing && matches!(v, 2..=5 | 8 | 14)) {
                    if let Some(r) = self.hit(n, c, symbols, &format!("{} at {}", capital(&names::vector(v)), symbols.name(pc))) {
                        self.reason = Some(r);
                        return true;
                    }
                }
            }
        }
        if self.any_line {
            let line = c.board.video.line;
            if line != self.line_was {
                // (One instruction can go on for more than a line.)
                let from = if line > self.line_was { self.line_was + 1 } else { 0 };
                self.line_was = line;
                for n in 0..self.breakpoints.len() {
                    let b = &self.breakpoints[n];
                    if b.enabled && b.kind == Kind::Scanline && b.address <= line as u32 && b.address.saturating_add(b.length) > from as u32 {
                        if let Some(r) = self.hit(n, c, symbols, &format!("The picture got to line {line}, at {}", symbols.name(c.cpu.pc))) {
                            self.reason = Some(r);
                            return true;
                        }
                    }
                }
            }
        }
        match &mut self.goal {
            Some(Goal::Instructions(n)) => {
                *n = n.saturating_sub(1);
                if *n == 0 {
                    self.reason = Some(stepped("Stepped."));
                    return true;
                }
            }
            Some(Goal::Out(slot)) if ran && c.cpu.a[7] > *slot => {
                self.reason = Some(stepped("Stepped out."));
                return true;
            }
            Some(Goal::Interrupt(n)) if c.cpu.interrupts > *n => {
                self.reason = Some(stepped("Stepped to an interrupt."));
                return true;
            }
            Some(Goal::Line { over: true, away: away @ None, .. }) if ran => {
                let i = disasm::disassemble(pc, &|a| op[(a.wrapping_sub(pc) / 2) as usize % 5], &|_| None);
                if i.is_call && c.cpu.pc != pc.wrapping_add(i.length()) {
                    *away = Some((pc.wrapping_add(i.length()), sp));
                }
            }
            _ => {}
        }
        false
    }

    /// Whether to stop before the instruction at PC.
    #[inline(always)]
    fn before(&mut self, c: &mut ST, symbols: &mut Symbols) -> Option<Reason> {
        let pc = c.cpu.pc;
        if let Some(p) = &self.pending {
            if p.first[0] == c.cpu.ir {
                if let Some(bases) = p.found(&c.board, pc) {
                    let p = self.pending.take().unwrap();
                    self.arrived(c, symbols, &p.program, &bases);
                    if self.goal == Some(Goal::Program) {
                        return Some(stepped("The program’s about to start."));
                    }
                }
            }
        }
        if c.board.now == self.pass {
            return None;
        }
        match &mut self.goal {
            Some(Goal::At { pc: to, sp }) if pc == *to && c.cpu.a[7] >= *sp => return Some(stepped("Stepped.")),
            Some(Goal::Line { file, line, away, .. }) => {
                if away.is_some_and(|(to, sp)| pc == to && c.cpu.a[7] >= sp) {
                    *away = None;
                }
                if away.is_none() && symbols.line(pc).is_some_and(|(f, l)| l != *line || f != file) {
                    return Some(stepped("Stepped."));
                }
            }
            _ => {}
        }
        if self.any_execute && self.is_marked(pc) {
            for n in 0..self.breakpoints.len() {
                let b = &self.breakpoints[n];
                if b.enabled && b.kind == Kind::Execute && b.line.is_none() && pc.wrapping_sub(b.address) < b.length {
                    if let Some(r) = self.hit(n, c, symbols, &format!("Reached {}", symbols.name(pc))) {
                        return Some(r);
                    }
                }
            }
        }
        None
    }
    fn is_marked(&self, pc: u32) -> bool {
        self.marked.contains(&pc) || self.ranges.iter().any(|r| pc.wrapping_sub(r.0) < r.1)
    }

    /// The program's in memory now: its names have addresses, and so have breakpoints on its lines.
    /// The machine's jumped to where it was in a saved state: a program that was being waited for
    /// has either started already, or won't be seen to.
    pub fn jumped(&mut self, c: &mut ST, symbols: &mut Symbols) {
        if let Some(p) = self.pending.take() {
            if let Some(bases) = p.search(&c.board) {
                self.arrived(c, symbols, &p.program, &bases);
            }
        }
    }
    fn arrived(&mut self, c: &mut ST, symbols: &mut Symbols, p: &Program, bases: &[u32]) {
        symbols.clear();
        symbols.take(p, bases);
        for b in self.breakpoints.iter_mut() {
            if let Some((label, 0)) = &b.line {
                if let Some(at) = symbols.address(label) {
                    (b.address, b.line) = (at, None);
                }
            } else if let Some((f, l)) = &b.line {
                if let Some((at, _)) = symbols.line_address(f, *l) {
                    (b.address, b.line) = (at, None);
                }
            }
        }
        self.refresh(&mut c.board);
        let at = bases.iter().zip(&p.sections).map(|(b, s)| format!("{} at ${b:X}", if s.name.is_empty() { "a section" } else { &s.name })).collect::<Vec<_>>().join(", ");
        self.write_log(c.board.now, format!("The program’s loaded: {at}."));
    }

    fn watched(&mut self, c: &ST, symbols: &Symbols, pc: u32, h: &Access) -> Option<Reason> {
        for n in 0..self.breakpoints.len() {
            if self.breakpoints[n].enabled && matches(&self.breakpoints[n], h) {
                if let Some(r) = self.hit(n, c, symbols, &tell(symbols, pc, h)) {
                    return Some(r);
                }
            }
        }
        None
    }

    /// A breakpoint's been met: whether it stops.
    fn hit(&mut self, n: usize, c: &ST, symbols: &Symbols, text: &str) -> Option<Reason> {
        let view = View { c, symbols };
        let b = &mut self.breakpoints[n];
        if !b.condition.is_empty() {
            match expr::eval(&b.condition, &view) {
                Ok(0) => return None,
                Ok(_) => {}
                Err(e) => return Some(Reason { kind: "breakpoint".into(), text: format!("{text}, but its condition doesn’t work: {e}"), breakpoint: Some(b.id) }),
            }
        }
        b.hits += 1;
        if b.hits <= b.ignore {
            return None;
        }
        if !b.log.is_empty() {
            let line = expr::format(&b.log, &view);
            self.write_log(c.board.now, line);
            return None;
        }
        Some(Reason { kind: "breakpoint".into(), text: text.into(), breakpoint: Some(b.id) })
    }

    /// Whether a plain breakpoint would stop here: for running backwards, so nothing's counted or logged.
    /// `was` is the instruction just run.
    pub fn would_stop(&self, c: &mut ST, symbols: &Symbols, was: u32) -> Option<(u32, String)> {
        let hit = c.board.hit.take();
        let c = &*c;
        let pc = c.cpu.pc;
        let view = View { c, symbols };
        let ok = |b: &Breakpoint| b.enabled && b.log.is_empty() && (b.condition.is_empty() || expr::eval(&b.condition, &view).is_ok_and(|v| v != 0));
        if let Some(h) = &hit {
            if let Some(b) = self.breakpoints.iter().find(|b| matches(b, h) && ok(b)) {
                return Some((b.id, tell(symbols, was, h)));
            }
        }
        if self.any_execute && self.is_marked(pc) {
            let here = |b: &&Breakpoint| b.kind == Kind::Execute && b.line.is_none() && pc.wrapping_sub(b.address) < b.length;
            if let Some(b) = self.breakpoints.iter().filter(here).find(|b| ok(b)) {
                return Some((b.id, format!("Went back to {}", symbols.name(pc))));
            }
        }
        None
    }
}

fn stepped(t: &str) -> Reason {
    Reason { kind: "step".into(), text: t.into(), breakpoint: None }
}
fn capital(s: &str) -> String {
    let mut c = s.chars();
    c.next().map_or(String::new(), |f| f.to_uppercase().chain(c).collect())
}

fn matches(b: &Breakpoint, h: &Access) -> bool {
    matches!(b.kind, Kind::Read | Kind::Write | Kind::Access) && b.address & 0xFF_FFFF < h.address + h.size as u32 && h.address < (b.address & 0xFF_FFFF).saturating_add(b.length) && (b.kind == Kind::Access || (b.kind == Kind::Write) == h.write)
}

fn tell(symbols: &Symbols, pc: u32, h: &Access) -> String {
    let from = if h.blitter { "The blitter".into() } else { symbols.name(pc) };
    let n = h.size as usize * 2;
    if h.write { format!("{from} wrote ${:0n$X} to {}", h.value, symbols.name(h.address)) } else { format!("{from} read ${:0n$X} from {}", h.value, symbols.name(h.address)) }
}
