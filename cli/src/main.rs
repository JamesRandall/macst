//! macst-cli: an ST without a window.

use st_core::machine::Stop;
use st_core::session::{config, lone_command, Session};
use st_core::{asm, expr, keys, media, png, prg};
use serde_json::{json, Value};
use std::path::Path;
use std::process::exit;

const HELP: &str = "\
macst-cli: an ST without a window.

  macst-cli run [FILE] [options]       Run a floppy (st, msa, stx, dim), a program (prg, tos), 68000 source (asm, s),
                                          or a ZIP or LHA archive of them
      --model NAME          520st, 520stfm, 1040stfm, megast, 520ste, 1040ste, megaste (1040stfm)
      --set NAME=VALUE      Something else about the machine: memory (KB), mono, ntsc, blitter, clock,
                            cpu, mhz, fpu. Repeatable
      --rom FILE            A TOS ROM (EmuTOS, which is built in, if there isn’t one)
      --disc FILE           Another floppy, for the next drive. Repeatable
      --hard FILE           A hard disc. Repeatable
      --seconds N           Emulated seconds to run (10)
      --type AT:TEXT        Type this at a time (\\n for RETURN). Repeatable
      --press AT:KEY[+KEY][:FOR]   Hold keys at a time, for so many seconds (0.1). Repeatable
      --stick AT:HOLD[+HOLD][:FOR] The same for the joystick: up, down, left, right, fire
      --screenshot FILE     Write the last frame, as a PNG
      --whole               The whole frame, with its borders and blanking
      --text                Print what’s on the screen at the end
      --wav FILE            Write the sound
      --state FILE          Write a save state at the end
      --from FILE           Start from a save state
      --log ADDRESS=TEXT    A log point: prints TEXT, with its {expressions}, each time ADDRESS runs
      --save-discs          Write what it changes on floppies and hard discs back to their files
  macst-cli info FILE                  What a file is, and what’s in it
  macst-cli extract IMAGE FILE TO      Copy a file or folder off a floppy or hard disc image
  macst-cli add IMAGE FILE [FOLDER]    Copy a file or folder onto one
  macst-cli new FILE.st [LABEL]        Make an empty floppy
  macst-cli newhd FILE.img MB [LABEL] [FILES…]   Make a hard disc, with files on it
  macst-cli assemble FILE.s OUT        Assemble to an ST program
  macst-cli models                     The machines there are
  macst-cli bench [FILE] [SECONDS] [MODEL]   How fast it runs";

fn fail<T>(e: impl std::fmt::Display) -> T {
    eprintln!("macst-cli: {e}");
    exit(1)
}
fn command(s: &mut Session, name: &str, a: Value) -> Value {
    s.command(name, &a).unwrap_or_else(fail)
}

/// EmuTOS, as a file for a machine to be made from: the big one for the STEs, and the one that fits a plain ST's.
fn built_in(machine: &Value) -> std::path::PathBuf {
    let c = config(machine).unwrap_or_else(fail);
    let rom: &[u8] = match (c.ste, c.ntsc) {
        (true, false) => include_bytes!("../../resources/roms/etos256uk.img"),
        (true, true) => include_bytes!("../../resources/roms/etos256us.img"),
        (false, false) => include_bytes!("../../resources/roms/etos192uk.img"),
        (false, true) => include_bytes!("../../resources/roms/etos192us.img"),
    };
    let f = std::env::temp_dir().join(format!("macst-cli-{}.img", std::process::id()));
    std::fs::write(&f, rom).unwrap_or_else(fail);
    f
}
fn session(mut machine: Value) -> Session {
    let mut mine = None;
    if machine["rom"].is_null() {
        let f = built_in(&machine);
        machine["rom"] = json!(f);
        mine = Some(f);
    }
    let s = Session::new(&machine);
    if let Some(f) = mine {
        let _ = std::fs::remove_file(f);
    }
    s.unwrap_or_else(fail)
}

fn main() {
    let a: Vec<String> = std::env::args().skip(1).collect();
    let arg = |i: usize| a.get(i).map(|s| s.as_str()).unwrap_or_else(|| { println!("{HELP}"); exit(2) });
    let print = |v: Result<Value, String>| println!("{}", serde_json::to_string_pretty(&v.unwrap_or_else(fail)).unwrap());
    match arg(0) {
        "run" => run(&a[1..], None),
        "bench" => {
            let mut b: Vec<String> = a[1..2.min(a.len())].to_vec();
            if let Some(m) = a.get(3) {
                b.extend(["--model".into(), m.clone()]);
            }
            run(&b, Some(a.get(2).and_then(|s| s.parse().ok()).unwrap_or(60.0)))
        }
        "info" => print(lone_command("look", &json!({"path": arg(1)}))),
        "models" => print(lone_command("models", &Value::Null)),
        "extract" => print(lone_command("image", &json!({"do": "extract", "path": arg(1), "file": arg(2), "to": arg(3)}))),
        "add" => print(lone_command("image", &json!({"do": "add", "path": arg(1), "from": arg(2), "within": a.get(3)}))),
        "new" => print(lone_command("new_disc", &json!({"path": arg(1), "label": a.get(2)}))),
        "newhd" => print(lone_command("new_hard_disc", &json!({"path": arg(1), "megabytes": arg(2).parse::<u64>().unwrap_or_else(fail), "label": a.get(3), "files": a.get(4..)}))),
        "assemble" => {
            let p = asm::assemble_file(Path::new(arg(1)), &expr::Nothing).unwrap_or_else(fail);
            let b = prg::write(&p, true);
            std::fs::write(arg(2), &b).unwrap_or_else(fail);
            println!("{} bytes", b.len());
        }
        "help" | "--help" | "-h" => println!("{HELP}"),
        c => fail(format!("There’s no “{c}” command. Try “macst-cli help”.")),
    }
}

/// AT:WHAT+WHAT:FOR
fn timed(p: &str, what: impl Fn(&str) -> u8) -> (f64, f64, Vec<u8>) {
    let w: Vec<&str> = p.split(':').collect();
    let at: f64 = w[0].parse().unwrap_or_else(fail);
    (at, at + w.get(2).map_or(0.1, |s| s.parse().unwrap_or_else(fail)), w.get(1).copied().unwrap_or("").split('+').map(what).collect())
}

fn run(a: &[String], bench: Option<f64>) {
    let (mut file, mut seconds) = (None, bench.unwrap_or(10.0));
    let (mut shot, mut wav, mut state, mut from) = (None, None, None, None);
    let (mut presses, mut sticks, mut typed, mut logs, mut discs, mut hard) = (vec![], vec![], vec![], vec![], vec![], vec![]);
    let (mut text, mut whole, mut save) = (false, false, false);
    let mut machine = json!({"model": "1040stfm"});
    let mut it = a.iter();
    while let Some(x) = it.next() {
        let mut next = || it.next().cloned().unwrap_or_else(|| fail(format!("{x} needs something after it.")));
        match x.as_str() {
            "--model" => machine["model"] = json!(next()),
            "--rom" => machine["rom"] = json!(next()),
            "--set" => {
                let n = next();
                let (k, v) = n.split_once('=').unwrap_or_else(|| fail("It’s --set NAME=VALUE."));
                machine[k] = serde_json::from_str(v).ok().filter(|_| k != "cpu").unwrap_or_else(|| json!(v));
            }
            "--disc" => discs.push(next()),
            "--hard" => hard.push(next()),
            "--seconds" => seconds = next().parse().unwrap_or_else(fail),
            "--screenshot" => shot = Some(next()),
            "--wav" => wav = Some(next()),
            "--state" => state = Some(next()),
            "--from" => from = Some(next()),
            "--type" => {
                let n = next();
                let (at, t) = n.split_once(':').unwrap_or_else(|| fail("It’s --type AT:TEXT."));
                typed.push((at.parse::<f64>().unwrap_or_else(fail), t.replace("\\n", "\n")));
            }
            "--log" => logs.push(next()),
            "--text" => text = true,
            "--whole" => whole = true,
            "--save-discs" => save = true,
            "--press" => presses.push(timed(&next(), |k| keys::named(k).unwrap_or_else(|| fail(format!("There’s no “{k}” key."))))),
            "--stick" => sticks.push(timed(&next(), |k| st_core::session::STICK.iter().position(|s| *s == k).unwrap_or_else(|| fail(format!("A joystick has no “{k}”."))) as u8)),
            o if o.starts_with("--") => fail(format!("There’s no {o} option.")),
            f => file = Some(f.to_string()),
        }
    }
    machine["hardDiscs"] = json!(hard);
    let fitted = discs.len() + file.is_some() as usize;
    if machine["floppies"].is_null() && fitted > 1 {
        machine["floppies"] = (0..2).map(|i| json!((i < fitted) as u8)).collect();
    }
    let mut s = session(machine);
    s.rewind.enabled = false;
    if let Some(f) = from {
        s.load_state(&std::fs::read(f).unwrap_or_else(fail)).unwrap_or_else(fail);
    } else {
        for (i, d) in discs.iter().enumerate() {
            command(&mut s, "open", json!({"path": d, "drive": i + file.is_some() as usize, "start": false}));
        }
        if let Some(f) = &file {
            let v = command(&mut s, "open", json!({"path": f, "start": discs.is_empty()}));
            if let Some(d) = v["discs"].as_array().filter(|d| d.len() > 1) {
                eprintln!("{} discs", d.len());
            }
        }
    }
    for l in logs {
        let (at, text) = l.split_once('=').unwrap_or_else(|| fail("A log point is ADDRESS=TEXT."));
        command(&mut s, "add_breakpoint", json!({"address": at, "log": text}));
    }
    let hz = s.st.config.hz();
    let begin = s.st.seconds();
    let start = std::time::Instant::now();
    let (mut sound, mut logged, mut held, mut bits) = (Vec::new(), 0, vec![], 0u16);
    while s.st.seconds() < begin + seconds {
        let t = s.st.seconds() - begin;
        let now: Vec<u8> = presses.iter().filter(|p| t >= p.0 && t < p.1).flat_map(|p| p.2.clone()).collect();
        if now != held {
            held.iter().filter(|k| !now.contains(k)).for_each(|k| s.key(*k, false));
            now.iter().for_each(|k| s.key(*k, true));
            held = now;
        }
        let b = sticks.iter().filter(|p| t >= p.0 && t < p.1).flat_map(|p| &p.2).fold(0, |v, b| v | 1 << b);
        if b != bits {
            bits = b;
            s.port(1, b);
        }
        typed.retain(|(at, text)| {
            if t >= *at {
                command(&mut s, "type", json!({"text": text}));
            }
            t < *at
        });
        if s.run((hz / 40.0) as u64) == Stop::Debugger {
            break;
        }
        let o = &mut s.st.board.sound.output;
        if wav.is_some() {
            sound.append(o);
        } else {
            o.clear();
        }
        for l in s.debug.log.iter().filter(|l| l.number > logged) {
            println!("{:10.4}  {}", l.at as f64 / hz, l.text);
        }
        logged = s.debug.log_total;
        if s.st.cpu.halted {
            eprintln!("The processor’s halted, at ${:X}.", s.st.cpu.pc);
            break;
        }
    }
    let took = start.elapsed().as_secs_f64();
    if bench.is_some() {
        println!("{seconds:.0} emulated seconds in {took:.2}: {:.1} times a real one’s speed.", seconds / took);
    }
    if let Some(p) = shot {
        let f = &s.st.board.video.finished;
        let (x0, y0, w, h) = if whole { (0, 0, f.width, f.lines) } else { f.view() };
        let px: Vec<u32> = (y0..y0 + h).flat_map(|y| f.pixels[y * f.width + x0..][..w].iter().copied()).collect();
        // (Its dots are twice as tall as they're wide, but for the mono monitor's.)
        std::fs::write(p, png::encode(&px, w, 1, if f.mono { 1 } else { 2 })).unwrap_or_else(fail);
    }
    if text {
        println!("{}", command(&mut s, "screen_text", json!({}))["text"].as_str().unwrap());
    }
    if let Some(p) = wav {
        let n = sound.len() as u32 * 2;
        let mut o = b"RIFF".to_vec();
        o.extend((n + 36).to_le_bytes());
        o.extend(b"WAVEfmt \x10\0\0\0\x01\0\x02\0");
        o.extend(48_000u32.to_le_bytes());
        o.extend(192_000u32.to_le_bytes());
        o.extend(b"\x04\0\x10\0data");
        o.extend(n.to_le_bytes());
        o.extend(sound.iter().flat_map(|v: &f32| ((v * 32767.0).clamp(-32768.0, 32767.0) as i16).to_le_bytes()));
        std::fs::write(p, o).unwrap_or_else(fail);
    }
    if let Some(p) = state {
        std::fs::write(p, s.save_state()).unwrap_or_else(fail);
    }
    if save {
        command(&mut s, "save_hard_discs", Value::Null);
        for (i, p) in file.iter().chain(&discs).enumerate().filter(|(i, p)| *i < 2 && matches!(media::extension(p).as_str(), "st" | "msa")) {
            if s.st.board.fdc.drives[i].disc.as_ref().is_some_and(|d| d.changed) {
                command(&mut s, "disc", json!({"drive": i, "do": "save", "path": p}));
            }
        }
    }
}
