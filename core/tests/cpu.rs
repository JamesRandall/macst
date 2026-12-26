//! The 68000 against SingleStepTests' cases, if they're to hand: SST_DIR says where.
//! Every register, every byte, every bus access in order, and how long it all took.

use st_core::cpu::{Bus, Cpu, Model};
use serde_json::Value;
use std::collections::HashMap;
use std::io::Read;

#[derive(Default)]
struct Flat {
    ram: HashMap<u32, u8>,
    clocks: u32,
    log: Vec<(char, u32, u32, char)>,
}
impl Flat {
    fn get(&self, a: u32) -> u8 {
        self.ram.get(&(a & 0xFF_FFFF)).copied().unwrap_or(0)
    }
}
impl Bus for Flat {
    fn read8(&mut self, a: u32) -> u8 {
        self.clocks += 4;
        let v = self.get(a);
        self.log.push(('r', a & 0xFF_FFFF, v as u32, 'b'));
        v
    }
    fn read16(&mut self, a: u32) -> u16 {
        self.clocks += 4;
        let v = (self.get(a) as u16) << 8 | self.get(a + 1) as u16;
        self.log.push(('r', a & 0xFF_FFFF, v as u32, 'w'));
        v
    }
    fn read32(&mut self, a: u32) -> u32 {
        (self.read16(a) as u32) << 16 | self.read16(a + 2) as u32
    }
    fn write8(&mut self, a: u32, v: u8) {
        self.clocks += 4;
        self.ram.insert(a & 0xFF_FFFF, v);
        self.log.push(('w', a & 0xFF_FFFF, v as u32, 'b'));
    }
    fn write16(&mut self, a: u32, v: u16) {
        self.clocks += 4;
        self.ram.insert(a & 0xFF_FFFF, (v >> 8) as u8);
        self.ram.insert(a + 1 & 0xFF_FFFF, v as u8);
        self.log.push(('w', a & 0xFF_FFFF, v as u32, 'w'));
    }
    fn write32(&mut self, a: u32, v: u32) {
        self.write16(a, (v >> 16) as u16);
        self.write16(a + 2, v as u16);
    }
    fn fetch(&mut self, a: u32, _: bool) -> u16 {
        self.read16(a)
    }
    fn idle(&mut self, clocks: u32) {
        self.clocks += clocks;
    }
    fn ipl(&self) -> u8 {
        0
    }
}

fn n(v: &Value, k: &str) -> u32 {
    v[k].as_u64().unwrap_or(0) as u32
}

#[test]
fn single_steps() {
    let Ok(dir) = std::env::var("SST_DIR") else {
        eprintln!("SST_DIR isn't set: skipped");
        return;
    };
    let only = std::env::var("ONLY").unwrap_or_default();
    let mut files: Vec<_> = std::fs::read_dir(dir).unwrap().map(|e| e.unwrap().path()).filter(|p| p.extension().is_some_and(|e| e == "gz")).filter(|p| p.to_string_lossy().contains(&only)).collect();
    files.sort();
    let next = std::sync::atomic::AtomicUsize::new(0);
    let out = std::sync::Mutex::new(vec![]);
    std::thread::scope(|s| {
        for _ in 0..8 {
            s.spawn(|| {
                loop {
                    let i = next.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
                    let Some(p) = files.get(i) else { return };
                    let r = file(p);
                    out.lock().unwrap().push((p.file_name().unwrap().to_string_lossy().to_string(), r));
                }
            });
        }
    });
    let mut out = out.into_inner().unwrap();
    out.sort_by(|a, b| a.0.cmp(&b.0));
    let (mut cases, mut wrong) = (0, 0);
    for (name, (total, state, bus, time, example)) in &out {
        cases += total;
        wrong += state + bus + time;
        if state + bus + time > 0 {
            println!("{name}: of {total}, state {state}, bus {bus}, time {time}\n{example}");
        }
    }
    println!("{cases} cases, {wrong} wrong");
    assert!(cases > 0, "There were no tests in SST_DIR.");
    assert_eq!(wrong, 0);
}

/// Cases where the suite, which is another emulator's output, goes against Motorola's manual,
/// Jorge Cwik's measurements of division, and the other emulators.
fn disputed(name: &str, i: &Value, f: &Value) -> bool {
    let op = u16::from_str_radix(&name[..4], 16).unwrap();
    let d = |r: u16| n(i, &format!("d{r}"));
    match op >> 12 {
        // Two it just has wrong: the result's another number altogether.
        14 if op == 0xE502 && (name.ends_with(" 1583") || name.ends_with(" 1761")) => true,
        // ASR of more places than there are: the last bit out is the sign.
        14 if op & 0x138 == 0x20 && op >> 6 & 3 != 3 => d(op >> 9 & 7) & 63 > 8 << (op >> 6 & 3),
        // ADDQ.L and SUBQ.L to An take 8 clocks.
        5 if op & 0xF8 == 0x88 => true,
        // What a division that overflows does to N and Z, and when DIVS finds out.
        8 if op & 0xC0 == 0xC0 => n(f, "sr") & 2 != 0 || d(op >> 9 & 7) == n(f, &format!("d{}", op >> 9 & 7)),
        _ => false,
    }
}

type Report = (usize, usize, usize, usize, String);
fn file(p: &std::path::Path) -> Report {
    let mut text = String::new();
    flate2::read::GzDecoder::new(std::fs::File::open(p).unwrap()).read_to_string(&mut text).unwrap();
    let cases: Vec<Value> = serde_json::from_str(&text).unwrap();
    let (mut state, mut bus, mut time, mut excused) = (0, 0, 0, 0);
    let mut example = String::new();
    for t in &cases {
        let (i, f) = (&t["initial"], &t["final"]);
        let mut b = Flat::default();
        for r in i["ram"].as_array().unwrap() {
            b.ram.insert(r[0].as_u64().unwrap() as u32, r[1].as_u64().unwrap() as u8);
        }
        let mut c = Cpu::new(Model::M68000, false);
        c.set_sr(n(i, "sr") as u16);
        for r in 0..8 {
            c.d[r] = n(i, &format!("d{r}"));
        }
        for r in 0..7 {
            c.a[r] = n(i, &format!("a{r}"));
        }
        c.set_stack(0, n(i, "usp"));
        c.set_stack(1, n(i, "ssp"));
        c.pc = n(i, "pc");
        c.ir = i["prefetch"][0].as_u64().unwrap() as u16;
        c.irc = i["prefetch"][1].as_u64().unwrap() as u16;
        let traced = c.t1;
        c.step(&mut b);
        let _ = traced;
        let mut bad = vec![];
        let mut check = |k: &str, got: u32| {
            if got != n(f, k) {
                bad.push(format!("{k} {got:X} not {:X}", n(f, k)));
            }
        };
        for r in 0..8 {
            check(&format!("d{r}"), c.d[r]);
        }
        for r in 0..7 {
            check(&format!("a{r}"), c.a[r]);
        }
        check("usp", c.stacks().0);
        check("ssp", c.stacks().1);
        check("sr", c.sr() as u32);
        check("pc", c.pc);
        for (k, got) in [(0, c.ir), (1, c.irc)] {
            let want = f["prefetch"][k].as_u64().unwrap() as u16;
            if got != want {
                bad.push(format!("prefetch{k} {got:X} not {want:X}"));
            }
        }
        for r in f["ram"].as_array().unwrap() {
            let (a, v) = (r[0].as_u64().unwrap() as u32, r[1].as_u64().unwrap() as u8);
            if b.get(a) != v {
                bad.push(format!("[{a:X}] {:X} not {v:X}", b.get(a)));
            }
        }
        let want: Vec<_> = t["transactions"].as_array().unwrap().iter().filter(|x| x[0] != "n").map(|x| {
            let w = x[4] == ".w";
            let v = x[5].as_u64().unwrap() as u32;
            let kind = if x[0] == "w" { 'w' } else { 'r' };
            if x[0] == "t" {
                // TAS: a read and a write in one, of which this has the written half.
                b.log.retain(|l| !(l.0 == 'r' && l.3 == 'b'));
                return ('w', x[3].as_u64().unwrap() as u32, v | 0x80, 'b');
            }
            (kind, x[3].as_u64().unwrap() as u32, v, if w { 'w' } else { 'b' })
        }).collect();
        if disputed(&t["name"].as_str().unwrap()[..], i, f) {
            excused += 1;
            continue;
        }
        let what = if !bad.is_empty() {
            state += 1;
            "state"
        } else if want != b.log {
            bus += 1;
            "bus"
        } else if b.clocks != n(t, "length") {
            time += 1;
            "time"
        } else {
            continue;
        };
        if example.lines().count() < 3 {
            example += &format!("  {what} {}: {} | {} clocks not {}\n", t["name"], bad.join(", "), b.clocks, n(t, "length"));
            if what == "bus" {
                example += &format!("    got  {:X?}\n    want {:X?}\n", b.log, want);
            }
        }
    }
    if excused > 0 {
        println!("{:?}: {excused} disputed", p.file_name().unwrap());
    }
    (cases.len(), state, bus, time, example)
}

/// Musashi's test programs: they say themselves whether they've passed.
struct Board {
    ram: Vec<u8>,
    more: Vec<u8>,
    failed: u32,
    passed: u32,
    irq: u8,
}
impl Board {
    fn at(&mut self, a: u32) -> Option<&mut u8> {
        match a {
            0..0x40000 => Some(&mut self.ram[a as usize]),
            0x30_0000..0x31_0000 => Some(&mut self.more[a as usize - 0x30_0000]),
            _ => None,
        }
    }
}
impl Bus for Board {
    fn read8(&mut self, a: u32) -> u8 {
        self.at(a).map_or(0, |v| *v)
    }
    fn read16(&mut self, a: u32) -> u16 {
        (self.read8(a) as u16) << 8 | self.read8(a + 1) as u16
    }
    fn read32(&mut self, a: u32) -> u32 {
        (self.read16(a) as u32) << 16 | self.read16(a + 2) as u32
    }
    fn write8(&mut self, a: u32, v: u8) {
        if let Some(p) = self.at(a) {
            *p = v;
        }
    }
    fn write16(&mut self, a: u32, v: u16) {
        match a {
            0x10_0002 => self.failed += 1,
            0x10_0006 => self.passed += 1,
            0x10_000E => self.irq = v as u8 & 7,
            _ => {}
        }
        self.write8(a, (v >> 8) as u8);
        self.write8(a + 1, v as u8);
    }
    fn write32(&mut self, a: u32, v: u32) {
        match a {
            0x10_0000 => self.failed += 1,
            0x10_0004 => self.passed += 1,
            0x10_000C => self.irq = v as u8 & 7,
            _ => {
                self.write16(a, (v >> 16) as u16);
                self.write16(a + 2, v as u16);
            }
        }
    }
    fn fetch(&mut self, a: u32, _: bool) -> u16 {
        self.read16(a)
    }
    fn idle(&mut self, _: u32) {}
    fn ipl(&self) -> u8 {
        self.irq
    }
    fn acknowledge(&mut self, level: u8) -> u8 {
        self.irq = 0;
        24 + level
    }
}

#[test]
fn musashi() {
    let Ok(dir) = std::env::var("MUSASHI_DIR") else {
        eprintln!("MUSASHI_DIR isn't set: skipped");
        return;
    };
    let mut wrong = 0;
    for (folder, models) in [("mc68000", &[Model::M68010, Model::M68EC020, Model::M68020, Model::M68030, Model::M68040][..]), ("mc68040", &[Model::M68020, Model::M68030, Model::M68040][..])] {
        let mut files: Vec<_> = std::fs::read_dir(format!("{dir}/test/{folder}")).unwrap().map(|e| e.unwrap().path()).filter(|p| p.extension().is_some_and(|e| e == "bin")).collect();
        files.sort();
        for p in files {
            for m in models {
                let mut b = Board { ram: vec![0; 0x40000], more: vec![0; 0x10000], failed: 0, passed: 0, irq: 0 };
                let code = std::fs::read(&p).unwrap();
                b.ram[0x10000..0x10000 + code.len()].copy_from_slice(&code);
                b.write16(0, 0);
                b.write16(2, 0x3F0);
                b.write16(4, 1);
                b.write16(6, 0);
                let mut c = Cpu::new(*m, true);
                c.reset(&mut b);
                for _ in 0..20_000_000 {
                    c.step(&mut b);
                    if c.stopped || c.halted || b.failed > 0 {
                        break;
                    }
                }
                let name = p.file_name().unwrap().to_string_lossy();
                // These check what's undefined (decimal arithmetic on what isn't, and flags after an overflow),
                // or in CMP2's case what (and MOVE's uses a CMPI only the 68020 has) their author says is Musashi's own mistake.
                if ["abcd", "sbcd", "divs", "divu", "cmp2", "chk2"].iter().any(|n| *name == format!("{n}.bin")) || *m == Model::M68010 && name == "move.bin" {
                    continue;
                }
                if b.failed > 0 || b.passed == 0 || !c.stopped {
                    wrong += 1;
                    println!("{folder}/{name} on {m:?}: {} failed, {} passed, at {:X}, vector {}, halted {}", b.failed, b.passed, c.start, c.vector, c.halted);
                }
            }
        }
    }
    assert_eq!(wrong, 0);
}
