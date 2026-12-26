//! What's inside the machine, for the debugger's windows and for agents: as JSON, and as the text on the screen.

use crate::board::Region;
use crate::cpu;
use crate::floppy::Disc;
use crate::hd::HardDisc;
use crate::machine::{ST, MODELS};
use crate::symbols::Symbols;
use crate::video::Frame;
use crate::{fs, names};
use serde_json::{json, Map, Value};
use std::collections::HashMap;

pub fn registers(c: &ST) -> Value {
    let z = &c.cpu;
    let mut v = Map::new();
    for i in 0..8 {
        v.insert(format!("d{i}"), json!(z.d[i]));
        v.insert(format!("a{i}"), json!(z.a[i]));
    }
    let (usp, isp, msp) = z.stacks();
    let flags: String = [(z.x, 'X'), (z.n, 'N'), (z.z, 'Z'), (z.v, 'V'), (z.c, 'C')].iter().map(|(b, n)| if *b { *n } else { '·' }).collect();
    for (n, x) in [("pc", json!(z.pc)), ("sr", json!(z.sr())), ("usp", json!(usp)), ("ssp", json!(isp)), ("flags", json!(flags)), ("supervisor", json!(z.s)), ("interruptMask", json!(z.mask)), ("stopped", json!(z.stopped)), ("halted", json!(z.halted)), ("model", json!(cpu::MODELS[z.model as usize].0))] {
        v.insert(n.into(), x);
    }
    if z.model >= cpu::Model::M68010 {
        v.insert("vbr".into(), json!(z.vbr));
    }
    if z.is_020() {
        v.insert("cacr".into(), json!(z.cacr));
        v.insert("msp".into(), json!(msp));
    }
    if let Some(f) = &z.fpu {
        v.insert("fp".into(), f.fp.iter().map(|x| json!(format!("{:?}", x.to_f64()))).collect());
        v.insert("fpcr".into(), json!(f.control));
        v.insert("fpsr".into(), json!(f.status));
    }
    Value::Object(v)
}

/// One of the chips' registers: as it reads, or if it can't be read, as it was last written.
fn register(c: &ST, a: u32, size: u8) -> u32 {
    (0..size as u32).fold(0, |v, i| v << 8 | c.board.peek8(a + i) as u32)
}
pub fn customs(c: &ST) -> Value {
    names::registers().filter(|r| c.board.region(r.1) == Region::Io).map(|(n, a, size)| json!({"name": n, "address": a & 0xFF_FFFF, "size": size, "value": register(c, a, size)})).collect()
}

pub fn hardware(c: &ST) -> Value {
    let b = &c.board;
    let v = &b.video;
    let m = &b.mfp;
    let p = &b.sound;
    let z = &b.blitter;
    let d = &p.dma;
    let f = &b.fdc;
    let r = &p.registers;
    let hz = c.config.hz();
    let name = ["low", "medium", "high", "none"][v.resolution as usize & 3];
    let (planes, bytes) = match v.resolution { 0 => (4, 160), 1 => (2, 160), _ => (1, 80) };
    let modes = b.ikbd.modes();
    let timer = |i: usize| {
        let t = &m.timers[i];
        let mode = match t.control { 0 => "stopped".into(), 8 => "counting events".into(), n if n > 8 => "pulse width".to_string(), n => format!("divided by {}", [0, 4, 10, 16, 50, 64, 100, 200][n as usize]) };
        let name = ["A", "B", "C", "D"][i];
        json!({"name": name, "control": t.control, "mode": mode, "reload": t.reload, "count": t.now(b.now), "hertz": t.hertz()})
    };
    let db = |v: u8, most: u8| (v.min(most) as i32 - most as i32) * 2;
    json!({
        "beam": {"line": v.line, "clock": v.clock, "frame": v.frame_number, "lines": v.lines(), "clocks": v.line_clocks, "hertz": v.frequency(), "showing": v.down && v.along},
        "video": {
            "base": v.base, "counter": v.counter, "resolution": name, "planes": planes, "bytes": bytes + v.line_offset as u32 * 2, "mono": v.mono, "ste": v.ste, "lineOffset": v.line_offset, "scroll": v.hscroll, "sync": v.sync,
            "colours": v.palette.iter().map(|p| v.web(*p)).collect::<Vec<_>>(), "palette": v.palette,
        },
        "interrupts": (0..16).rev().map(|n| {
            let on = |v: u16| v >> n & 1 != 0;
            json!({"number": n, "name": names::MFP[n], "vector": (m.vector & 0xF0) as usize | n, "address": b.peek32(((m.vector & 0xF0) as u32 | n as u32) * 4), "enabled": on(m.enable), "unmasked": on(m.mask), "pending": on(m.pending), "serving": on(m.service)})
        }).collect::<Vec<_>>(),
        "level": cpu::Bus::ipl(b), "pins": m.pins,
        "timers": (0..4).map(timer).collect::<Vec<_>>(),
        "sound": {
            "voices": (0..3).map(|i| {
                let volume = r[8 + i];
                json!({"period": p.period(i), "hertz": hz / 64.0 / p.period(i) as f64, "volume": volume & 15, "envelope": volume & 16 != 0, "tone": r[7] >> i & 1 == 0, "noise": r[7] >> (i + 3) & 1 == 0, "muted": p.muted >> i & 1 != 0})
            }).collect::<Vec<_>>(),
            "noisePeriod": r[6].max(1), "noiseHertz": hz / 64.0 / r[6].max(1) as f64, "envelopePeriod": p.envelope_period(), "envelopeHertz": hz / 1024.0 / p.envelope_period() as f64, "shape": r[13], "registers": r, "portA": r[14],
        },
        "dmaSound": {"present": d.ste, "playing": d.playing(), "repeating": d.control & 2 != 0, "start": d.start, "end": d.end, "counter": d.counter, "hertz": d.hertz(), "stereo": d.mode & 0x80 == 0, "master": db(d.mixer[0], 40), "left": db(d.mixer[1], 20), "right": db(d.mixer[2], 20), "bass": db(d.mixer[3], 12) + 12, "treble": db(d.mixer[4], 12) + 12, "muted": p.muted & 8 != 0},
        "blitter": {"present": b.has_blitter, "busy": z.busy(), "hog": z.hog(), "source": z.src, "destination": z.dst, "sourceX": z.src_x, "sourceY": z.src_y, "destinationX": z.dst_x, "destinationY": z.dst_y, "masks": z.masks, "width": z.x_count, "height": z.y_count, "hop": z.hop, "op": z.op, "skew": z.skew, "halftone": z.halftone, "blits": z.blits, "words": z.words},
        "disc": {"command": f.command, "status": f.status_now(b.now), "track": f.track, "sector": f.sector, "data": f.data, "dmaMode": f.mode, "dmaAddress": f.address, "dmaCount": f.count, "drive": f.selected, "side": f.side},
        "keyboard": {"mouse": modes.0, "joysticks": modes.1, "waiting": b.ikbd.pending()},
        "floppies": f.drives.iter().map(|d| json!({"fitted": d.present, "cylinder": d.cylinder, "motor": d.motor, "disc": d.disc.is_some()})).collect::<Vec<_>>(),
    })
}

/// What was written to the video chips' registers in the last whole frame, and where the picture had got to.
pub fn video_writes(c: &ST, symbols: &Symbols, max: usize) -> Vec<Value> {
    let v = &c.board.video;
    v.last_changes.iter().take(max).map(|w| {
        let mut out = json!({"line": w.line, "clock": w.clock, "address": w.address, "name": names::hardware(w.address).unwrap_or(format!("${:06X}", w.address)), "value": w.value, "pc": w.pc, "place": symbols.name(w.pc)});
        if (0xFF_8240..0xFF_8260).contains(&w.address) {
            out["colour"] = json!(v.web(w.value));
        }
        out
    }).collect()
}

pub fn machine(c: &ST) -> Value {
    let k = &c.config;
    let m = MODELS.iter().find(|m| m.name == k.model);
    let mut v = crate::session::describe_config(k);
    v["title"] = json!(m.map_or("ST", |m| m.title));
    v["hardDiscs"] = c.hard_discs().iter().map(|d| hard_disc(d, false)).collect();
    v["memory"] = json!(memory_map(c));
    v
}

pub fn memory_map(c: &ST) -> Vec<Value> {
    let b = &c.board;
    let mut out = vec![];
    let mut put = |name: &str, at: u32, n: usize| out.push(json!({"name": name, "address": at, "size": n}));
    put("Memory", 0, b.ram.len());
    put("TOS ROM", b.rom_at, b.rom.len());
    put("Cartridge port", 0xFA_0000, 0x20000);
    put("Video, disc and sound", 0xFF_8000, 0x1000);
    put("MFP", 0xFF_FA00, 0x40);
    put("Keyboard and MIDI", 0xFF_FC00, 8);
    out
}

/// What TOS says of itself: its version, its header, and whether there's one there at all.
fn header(c: &ST) -> Option<(u16, u32)> {
    let b = &c.board;
    let at = b.peek32(0x4F2);
    let base = b.peek32(at.wrapping_add(8));
    (at != 0 && b.is_memory(at) && b.is_memory(base) && b.peek8(at) == 0x60).then(|| (b.peek16(at + 2), at))
}
/// The program that's running's base page.
fn current(c: &ST) -> Option<u32> {
    let (version, at) = header(c)?;
    let b = &c.board;
    let run = if version >= 0x102 { b.peek32(at + 0x28) } else { 0x602C };
    let p = b.peek32(run);
    (p != 0 && b.is_memory(p) && b.peek32(p) == p).then_some(p)
}
/// GEMDOS's memory: each block's address, size and whose it is, or 0 if it's nobody's. Where its lists start isn't
/// written down, but one of them has to have the running program's own block on it.
fn pool(c: &ST, program: u32) -> Vec<(u32, u32, u32)> {
    let b = &c.board;
    let top = b.ram.len() as u32;
    let low = b.peek32(0x432).min(0x20000);
    let block = |m: u32| {
        if m & 1 != 0 || !(0x400..top - 16).contains(&m) {
            return None;
        }
        let (from, size, owner) = (b.peek32(m + 4), b.peek32(m + 8), b.peek32(m + 12));
        (size > 0 && size <= top && from <= top - size).then_some((from, size, owner))
    };
    let list = |mut m: u32| {
        let mut out = vec![];
        while m != 0 {
            out.push(block(m).filter(|_| out.len() < 300)?);
            m = b.peek32(m);
        }
        Some(out)
    };
    for at in (0x600..low).step_by(2) {
        let (free, used) = (b.peek32(at), b.peek32(at + 4));
        if used == 0 || block(used).is_none() || free != 0 && block(free).is_none() {
            continue;
        }
        let (Some(free), Some(used)) = (list(free), list(used)) else { continue };
        if used.iter().any(|u| u.0 == program) && !free.iter().any(|f| used.iter().any(|u| u.0 == f.0)) {
            let mut all: Vec<_> = free.into_iter().map(|f| (f.0, f.1, 0)).chain(used).collect();
            all.sort();
            return all;
        }
    }
    vec![]
}
/// What the operating system has: programs, memory, cookies and drives.
pub fn system(c: &ST) -> Value {
    let Some((version, at)) = header(c) else { return Value::Null };
    let b = &c.board;
    let l = |a: u32| b.peek32(a);
    let mut programs = vec![];
    let mut p = current(c);
    while let Some(at) = p.filter(|_| programs.len() < 20) {
        let n = (b.peek8(at + 128) as u32).min(124);
        let command: String = (0..n).map(|i| b.peek8(at + 129 + i) as char).take_while(|c| *c >= ' ').collect();
        programs.push(json!({"basePage": at, "text": l(at + 8), "textSize": l(at + 12), "data": l(at + 16), "dataSize": l(at + 20), "bss": l(at + 24), "bssSize": l(at + 28), "end": l(at + 4), "command": command, "running": programs.is_empty()}));
        p = Some(l(at + 36)).filter(|x| *x != 0 && *x != at && b.is_memory(*x) && l(*x) == *x);
    }
    let memory: Vec<Value> = current(c).map_or(vec![], |p| pool(c, p)).into_iter().map(|(from, size, owner)| json!({"from": from, "size": size, "free": owner == 0, "owner": owner})).collect();
    let mut cookies = vec![];
    let mut k = l(0x5A0);
    while k != 0 && k & 1 == 0 && b.is_memory(k) && l(k) != 0 && cookies.len() < 200 {
        cookies.push(json!({"name": (0..4).map(|i| b.peek8(k + i) as char).collect::<String>(), "value": l(k + 4)}));
        k += 8;
    }
    let drives: String = (0..26).filter(|i| l(0x4C2) >> i & 1 != 0).map(|i| (b'A' + i) as char).collect();
    let queue: Vec<u32> = (0..b.peek16(0x454).min(32) as u32).map(|i| l(l(0x456) + i * 4)).filter(|a| *a != 0).collect();
    let vectors: Vec<Value> = (2..80u32).filter(|v| *v < 48 || *v >= 64).map(|v| (v, l(v * 4) & 0xFF_FFFF)).filter(|(_, a)| *a != 0 && b.is_memory(*a) && *a < b.rom_at).map(|(v, a)| json!({"name": names::vector(v as u8), "vector": v, "address": a})).collect();
    json!({
        "name": crate::rom::identify(&b.rom).name, "version": format!("{:x}.{:02x}", version >> 8, version & 0xFF), "header": at, "programs": programs, "memory": memory, "cookies": cookies, "drives": drives, "vblQueue": queue, "vectors": vectors,
        "screen": l(0x44E), "membot": l(0x432), "memtop": l(0x436), "phystop": l(0x42E), "ticks": l(0x4BA), "resolution": b.peek8(0x44C),
    })
}

/// Where the mouse pointer is, from the graphics system's variables: in dots of its own screen.
/// They aren't at a fixed place, so they're known by what's in them. `at` is where they were last found.
pub fn pointer(c: &ST, at: &mut u32) -> Option<(i32, i32)> {
    let b = &c.board;
    let (planes, bytes, wide, high) = match b.video.resolution { 0 => (4, 160, 320, 200), 1 => (2, 160, 640, 200), _ => (1, 80, 640, 400) };
    let w = |a: usize| if a + 1 < b.ram.len() { b.ram.r16(a) } else { 0 };
    let right = |a: usize| w(a) == planes && w(a + 2) == bytes && w(a - 2) == bytes && w(a - 4) == high && w(a - 12) == wide;
    if *at == 0 || !right(*at as usize) {
        *at = (0x800..b.ram.len().min(0x20000)).step_by(2).find(|a| right(*a))? as u32;
    }
    let p = (w(*at as usize - 602) as i16 as i32, w(*at as usize - 600) as i16 as i32);
    ((0..wide as i32).contains(&p.0) && (0..high as i32).contains(&p.1)).then_some(p)
}

// MARK: Discs

pub fn entries(v: &fs::Volume) -> Value {
    v.tree().unwrap_or_default().iter().take(20_000).map(|e| json!({"path": e.path, "directory": e.directory, "size": e.length, "date": e.date, "flags": e.flags()})).collect()
}
pub fn volume(dev: &mut dyn fs::Device, p: &fs::Place, files: bool) -> Value {
    let mut out = json!({"device": p.name, "format": if p.floppy { "FAT12".to_string() } else { format!("FAT16 ({})", p.kind) }, "bytes": p.blocks * 512, "boots": p.boot, "readable": false});
    match fs::Volume::open(dev, p) {
        Ok(mut v) => {
            out["readable"] = json!(true);
            out["name"] = json!(v.name().unwrap_or_default());
            if let Ok((free, all)) = v.space() {
                out["free"] = json!(free);
                out["capacity"] = json!(all);
            }
            if files {
                out["files"] = entries(&v);
            }
        }
        Err(e) => out["why"] = json!(e),
    }
    out
}
pub fn disc(d: &Disc) -> Value {
    let mut data = d.data.clone();
    let boots = fs::boots(&data);
    let mut v = match fs::places(&data, data.len() as u64 / 512).first().cloned() {
        Some(p) => volume(&mut data, &p, true),
        None => json!({"readable": false, "format": "Its own", "why": "There’s no file system on it: whatever’s there looks after itself."}),
    };
    // (Whether anything runs from it: its boot sector, or what's in its AUTO folder.)
    let auto = v["files"].as_array().is_some_and(|f| f.iter().any(|f| f["path"].as_str().is_some_and(|p| p.starts_with("AUTO/") && p.ends_with(".PRG"))));
    v["kind"] = json!("disc");
    v["label"] = json!(d.name);
    v["boots"] = json!(boots || auto);
    v["bootSector"] = json!(boots);
    v["tracks"] = json!(d.tracks);
    v["sides"] = json!(d.sides);
    v["sectors"] = json!(d.sectors);
    v["copyProtected"] = json!(d.is_odd());
    v["highDensity"] = json!(d.high_density());
    v["protected"] = json!(d.protected);
    v["changed"] = json!(d.changed);
    v
}
pub fn hard_disc(d: &HardDisc, files: bool) -> Value {
    let mut d = d.clone();
    let blocks = d.blocks();
    let places = fs::places(&d, blocks);
    let partitions: Vec<Value> = places.iter().map(|p| volume(&mut d, p, files)).collect();
    json!({"kind": "hardDisc", "name": d.name, "path": d.path, "bytes": blocks * 512, "readOnly": d.read_only, "unsaved": d.unsaved(), "partitions": partitions})
}

// MARK: The text on the screen

/// Shapes eight dots across, and as many down as the font has.
type Font = HashMap<u128, char>;
/// The system's own fonts, wherever they are in its ROM.
fn fonts(c: &ST) -> Vec<(usize, Font)> {
    let b = &c.board;
    let rom = &b.rom;
    let w = |i: usize| (rom[i] as usize) << 8 | rom[i + 1] as usize;
    let mut out: Vec<(usize, Font)> = vec![];
    for i in (0..rom.len().saturating_sub(90)).step_by(2) {
        let high = w(i + 82);
        if w(i + 80) != 256 || !(high == 8 || high == 16) || w(i + 36) != 0 || w(i + 38) != 255 || w(i + 52) != 8 || out.iter().any(|f| f.0 == high) {
            continue;
        }
        let data = (w(i + 76) as u32) << 16 | w(i + 78) as u32;
        if !b.is_memory(data) || !b.is_memory(data + 256 * high as u32 - 1) {
            continue;
        }
        let mut f = Font::new();
        for ch in (33..=255u32).rev() {
            let g = (0..high as u32).fold(0u128, |g, y| g << 8 | b.peek8(data + y * 256 + ch) as u128);
            if g != 0 {
                f.insert(g, fs::latin(&[ch as u8]).chars().next().unwrap());
            }
        }
        out.push((high, f));
    }
    out
}

pub fn screen_text(c: &ST) -> Vec<String> {
    let f = &c.board.video.finished;
    let fonts = fonts(c);
    let (left, _) = f.origin();
    // Dots are one across in medium and high resolution, and two in low.
    let ways: &[(usize, usize)] = match f.resolution { 2 => &[(1, 16), (1, 8)], 1 => &[(1, 8)], _ => &[(2, 8), (1, 8)] };
    for (dot, high) in ways {
        let Some((_, font)) = fonts.iter().find(|x| x.0 == *high) else { continue };
        let found = shapes(f, font, *dot, *high);
        if found.len() > 3 {
            return arrange(&found, 8 * dot, left);
        }
    }
    vec![]
}
/// Every place in the picture that's one of a font's shapes.
fn shapes(f: &Frame, font: &Font, dot: usize, high: usize) -> HashMap<(usize, usize), char> {
    let mut found = HashMap::new();
    let w = f.width / dot;
    let at = |x: usize, y: usize| f.pixels[y * f.width + x * dot];
    // Text is all of one colour, so look for shapes in each of those there are.
    let mut colours: HashMap<u32, usize> = HashMap::new();
    for y in 0..f.lines {
        for x in (0..w).step_by(3) {
            *colours.entry(at(x, y)).or_default() += 1;
        }
    }
    let mut common: Vec<_> = colours.into_iter().collect();
    common.sort_by_key(|c| std::cmp::Reverse(c.1));
    for (colour, _) in common.into_iter().take(12) {
        let mut lines: Vec<Vec<u8>> = vec![vec![0; w]; high];
        for y in 0..f.lines {
            // Each row as the eight dots from every place along it.
            let l = &mut lines[y % high];
            let mut v = 0u8;
            for x in (0..w).rev() {
                v = v >> 1 | if at(x, y) == colour { 0x80 } else { 0 };
                l[x] = v;
            }
            if y + 1 < high {
                continue;
            }
            let top = y + 1 - high;
            for x in 0..w - 8 {
                let g = (0..high).fold(0u128, |g, i| g << 8 | lines[(top + i) % high][x] as u128);
                if g != 0 {
                    if let Some(ch) = font.get(&g) {
                        found.entry((top, x * dot)).or_insert(*ch);
                    }
                }
            }
        }
    }
    found
}
/// Into lines: characters that are eight dots apart.
fn arrange(found: &HashMap<(usize, usize), char>, wide: usize, left: usize) -> Vec<String> {
    let mut keys: Vec<_> = found.keys().copied().collect();
    keys.sort();
    let plain = |c: char| !c.is_ascii_alphanumeric();
    // (Dots and dashes on their own are more likely part of a picture.)
    let near = |y: usize, x: usize| (1..4).any(|n| [x.wrapping_sub(n * wide), x + n * wide].iter().any(|x| found.get(&(y, *x)).is_some_and(|c| !plain(*c))));
    let mut out: Vec<(usize, String, usize)> = vec![];
    for (y, x) in keys {
        let ch = found[&(y, x)];
        if plain(ch) && !near(y, x) || !plain(ch) && !(1..12).any(|n| found.contains_key(&(y, x + n * wide)) || x >= n * wide && found.contains_key(&(y, x - n * wide))) {
            continue;
        }
        if out.last().is_some_and(|l| l.0 == y && x < l.2) {
            continue;
        }
        match out.last_mut().filter(|l| l.0 == y && (x - l.2) % wide == 0) {
            Some(l) => {
                l.1.extend(std::iter::repeat_n(' ', (x - l.2) / wide));
                l.1.push(ch);
                l.2 = x + wide;
            }
            None => {
                // (Keeping the margin.)
                let margin = x.saturating_sub(left) / wide;
                out.push((y, " ".repeat(margin) + &ch.to_string(), x + wide));
            }
        }
    }
    out.into_iter().map(|l| l.1).collect()
}
