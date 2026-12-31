//! A whole machine, driven as the app and agents drive it. It boots EmuTOS, which can be given away.

use st_core::machine::Stop;
use st_core::session::{lone_command, Session};
use serde_json::{json, Value};
use std::path::PathBuf;

fn rom(big: bool) -> String {
    format!("{}/../resources/roms/etos{}uk.img", env!("CARGO_MANIFEST_DIR"), if big { 256 } else { 192 })
}
fn new(mut a: Value) -> Session {
    a["rom"] = json!(rom(a["model"].as_str().is_some_and(|m| m.ends_with("ste"))));
    let mut s = Session::new(&a).unwrap();
    s.st.board.fdc.fast = true;
    s
}
fn folder(n: &str) -> PathBuf {
    let d = std::env::temp_dir().join(format!("macst-test-{}-{n}", std::process::id()));
    std::fs::create_dir_all(&d).unwrap();
    d
}
fn seconds(s: &mut Session, t: f64) -> bool {
    let end = s.st.board.now + (t * 8_021_248.0) as u64;
    while s.st.board.now < end {
        if s.run(end - s.st.board.now) == Stop::Debugger {
            return true;
        }
    }
    false
}
fn command(s: &mut Session, n: &str, a: Value) -> Value {
    s.command(n, &a).unwrap_or_else(|e| panic!("{n} {a}: {e}"))
}
fn stop(s: &mut Session, t: f64) -> Value {
    assert!(seconds(s, t), "it didn't stop");
    command(s, "stop_reason", json!({}))
}

const PROGRAM: &str = "
start:  moveq   #0,d7
        pea     hello
        move.w  #9,-(sp)
        trap    #1
        addq.l  #6,sp
        move.l  #here,base
loop:   addq.l  #1,d7
        bsr.s   work
        move.l  d7,count
        cmp.l   #1000,d7
        bne.s   loop
here:   bra.s   here
work:   move.l  d7,d0
        lsl.l   #2,d0
        rts
        section data,data
hello:  dc.b    27,'E','Hello from the test',13,10,0
        even
        section vars,bss
base:   ds.l    1
count:  ds.l    1
";

/// A program that prints something and stays there.
fn hello(text: &str) -> Vec<u8> {
    let p = st_core::asm::assemble(&PROGRAM.replace("Hello from the test", text), None, &st_core::expr::Nothing).unwrap();
    st_core::prg::write(&p, false)
}

#[test]
fn debugs_a_program() {
    let d = folder("program");
    let p = d.join("Test.s");
    std::fs::write(&p, PROGRAM).unwrap();
    let path = p.to_str().unwrap();
    let mut s = new(json!({"model": "1040stfm"}));
    // A breakpoint on a line, before it's anywhere.
    let line = PROGRAM.lines().position(|l| l.starts_with("work:")).unwrap() + 1;
    let r = command(&mut s, "open", json!({"path": path, "stopAtStart": true}));
    assert_eq!(r["kind"], "source");
    let b = command(&mut s, "add_breakpoint", json!({"file": path, "line": line, "condition": "d7 == 5"}));
    assert_eq!(b["waiting"], true);
    let r = stop(&mut s, 60.0);
    assert_eq!(r["text"], "The program’s about to start.");
    let st = command(&mut s, "status", json!({}));
    assert_eq!(st["place"], "start");
    let l = command(&mut s, "disassemble", json!({"count": 4}));
    assert_eq!(l[0]["text"], "moveq   #0,d7");
    // Into system calls, and over them.
    command(&mut s, "step", json!({"kind": "into", "count": 3}));
    stop(&mut s, 1.0);
    let l = command(&mut s, "disassemble", json!({"count": 1}));
    assert_eq!(l[0]["note"], "Cconws (GEMDOS 9)", "{l}");
    command(&mut s, "step", json!({"kind": "over"}));
    stop(&mut s, 1.0);
    let l = command(&mut s, "disassemble", json!({"count": 1}));
    assert!(l[0]["text"].as_str().unwrap().contains("#6,a7"), "{l}");
    // The breakpoint has an address now.
    let r = stop(&mut s, 5.0);
    assert_eq!(r["kind"], "breakpoint", "{r}");
    assert_eq!(command(&mut s, "evaluate", json!({"expression": "d7"}))["value"], 5);
    assert_eq!(command(&mut s, "evaluate", json!({"expression": "l[count]"}))["value"], 4);
    let c = command(&mut s, "call_stack", json!({}));
    assert_eq!(c[0]["name"], "work");
    assert!(c[1]["name"].as_str().unwrap().starts_with("loop"), "{c}");
    // Back an instruction, and on again.
    let was = command(&mut s, "registers", json!({}));
    let b = command(&mut s, "back", json!({}));
    assert!(b["place"].as_str().unwrap().starts_with("loop"), "{b}");
    command(&mut s, "step", json!({"kind": "into"}));
    stop(&mut s, 1.0);
    assert_eq!(command(&mut s, "registers", json!({})), was);
    command(&mut s, "step", json!({"kind": "out"}));
    stop(&mut s, 1.0);
    assert!(command(&mut s, "status", json!({}))["place"].as_str().unwrap().starts_with("loop"));
    // Something being written.
    command(&mut s, "delete_breakpoint", json!({"all": true}));
    command(&mut s, "add_breakpoint", json!({"kind": "write", "address": "count", "length": 4, "condition": "d7 == 700"}));
    let r = stop(&mut s, 5.0);
    assert!(r["text"].as_str().unwrap().contains("wrote"), "{r}");
    assert_eq!(command(&mut s, "evaluate", json!({"expression": "l[count]"}))["value"], 700);
    command(&mut s, "update_breakpoint", json!({"id": 2, "condition": "d7 == 650"}));
    let r = command(&mut s, "reverse_continue", json!({}));
    assert!(r["reason"]["text"].as_str().unwrap().contains("wrote"), "{r}");
    assert_eq!(command(&mut s, "evaluate", json!({"expression": "l[count]"}))["value"], 650);
    // And what it prints.
    command(&mut s, "delete_breakpoint", json!({"all": true}));
    seconds(&mut s, 2.0);
    let t = command(&mut s, "screen_text", json!({}));
    assert!(t["text"].as_str().unwrap().contains("Hello from the test"), "{t}");
    let sys = command(&mut s, "system", json!({}));
    assert_eq!(sys["programs"][0]["text"], command(&mut s, "evaluate", json!({"expression": "start"}))["value"], "{sys}");
    assert!(sys["memory"].as_array().unwrap().len() > 1, "{sys}");
    std::fs::remove_dir_all(d).unwrap();
}

/// A program that's opened and then taken back to where it was isn't still being waited for.
#[test]
fn resumes_a_program() {
    let d = folder("resume");
    let p = d.join("Test.s");
    std::fs::write(&p, PROGRAM).unwrap();
    let path = p.to_str().unwrap();
    let mut s = new(json!({"model": "1040stfm"}));
    command(&mut s, "open", json!({"path": path}));
    seconds(&mut s, 12.0);
    let at = command(&mut s, "evaluate", json!({"expression": "count"}))["value"].clone();
    let state = s.save_state();
    let mut t = new(json!({"model": "1040stfm"}));
    command(&mut t, "open", json!({"path": path}));
    seconds(&mut t, 0.5);
    assert_eq!(command(&mut t, "status", json!({}))["waitingForProgram"], true);
    t.load_state(&state).unwrap();
    assert_eq!(command(&mut t, "status", json!({}))["waitingForProgram"], false);
    assert_eq!(command(&mut t, "evaluate", json!({"expression": "count"}))["value"], at);
    // One that isn't in the state isn't waited for either.
    let mut u = new(json!({"model": "1040stfm"}));
    seconds(&mut u, 1.0);
    let empty = u.save_state();
    command(&mut t, "open", json!({"path": path}));
    t.load_state(&empty).unwrap();
    assert_eq!(command(&mut t, "status", json!({}))["waitingForProgram"], false);
    std::fs::remove_dir_all(d).unwrap();
}

#[test]
fn states_and_rewinding_are_exact() {
    let mut s = new(json!({"model": "1040stfm"}));
    seconds(&mut s, 12.0);
    let now = s.st.board.now;
    let state = s.save_state();
    let after = |s: &mut Session| {
        seconds(s, 1.5);
        (s.st.board.now, s.st.cpu.d, s.st.cpu.a, s.st.cpu.pc, s.st.board.ram.data.clone(), s.st.board.video.finished.pixels.clone())
    };
    command(&mut s, "keys", json!({"keys": ["A"]}));
    let one = after(&mut s);
    command(&mut s, "keys", json!({"keys": []}));
    seconds(&mut s, 3.0);
    // Back, with the same key pressed at the same time.
    command(&mut s, "go_to", json!({"at": now}));
    assert!(s.st.board.now >= now && s.st.board.now < now + 200);
    let end = one.0;
    while s.st.board.now < end {
        s.rewind.truncate(s.st.board.now);
        if s.st.board.now == now { break }
        s.run(end - s.st.board.now);
    }
    // From a state, in another machine.
    let mut t = new(json!({"model": "1040stfm"}));
    t.load_state(&state).unwrap();
    assert_eq!(t.st.board.now, now);
    command(&mut t, "keys", json!({"keys": ["A"]}));
    let two = after(&mut t);
    assert!(one == two, "a state led somewhere else");
    assert!(new(json!({"model": "1040ste"})).load_state(&state).is_err());
    // Rewinding through the same input gets to the same place.
    command(&mut t, "keys", json!({"keys": []}));
    seconds(&mut t, 2.0);
    command(&mut t, "go_to", json!({"at": two.0}));
    assert!(t.st.board.ram.data == two.4 && t.st.cpu.d == two.1, "rewinding led somewhere else");
}

#[test]
fn hard_discs_from_files() {
    let d = folder("hard");
    std::fs::create_dir_all(d.join("from/Stuff")).unwrap();
    std::fs::create_dir_all(d.join("from/AUTO")).unwrap();
    std::fs::write(d.join("from/Stuff/Read me"), "Hello\n").unwrap();
    std::fs::write(d.join("from/AUTO/HELLO.PRG"), hello("Started from the hard disc")).unwrap();
    let p = d.join("disc.img").to_str().unwrap().to_string();
    let from: Vec<String> = ["Stuff", "AUTO"].iter().map(|n| d.join("from").join(n).to_str().unwrap().into()).collect();
    lone_command("new_hard_disc", &json!({"path": p, "megabytes": 10, "label": "Work", "files": from})).unwrap();
    let l = lone_command("look", &json!({"path": p})).unwrap();
    assert_eq!(l["kind"], "hardDisc");
    assert_eq!(l["partitions"][0]["name"], "WORK", "{l}");
    lone_command("image", &json!({"path": p, "do": "write", "file": "Stuff/More", "text": "more"})).unwrap();
    let e = lone_command("image", &json!({"path": p, "do": "extract", "file": "STUFF/MORE"})).unwrap();
    assert_eq!(e["text"], "more");
    for model in ["1040stfm", "megaste"] {
        let mut s = new(json!({"model": model, "hardDiscs": [p]}));
        seconds(&mut s, 25.0);
        let t = command(&mut s, "screen_text", json!({}));
        assert!(t["text"].as_str().unwrap().contains("Started from the hard disc"), "{model}: {t}");
        assert!(command(&mut s, "system", json!({}))["drives"].as_str().unwrap().contains('C'));
        let state = s.save_state();
        s.load_state(&state).unwrap();
    }
    std::fs::remove_dir_all(d).unwrap();
}

#[test]
fn floppies() {
    let d = folder("floppy");
    let mut s = new(json!({"model": "1040stfm", "floppies": [1, 1]}));
    let v = command(&mut s, "disc", json!({"drive": 0, "do": "blank", "label": "Mine"}));
    assert_eq!((v["name"].as_str(), v["boots"].as_bool()), (Some("MINE"), Some(false)), "{v}");
    let program = d.join("Hello.prg");
    std::fs::write(&program, hello("From a floppy")).unwrap();
    let v = command(&mut s, "disc", json!({"drive": 0, "do": "add", "from": program.to_str().unwrap(), "within": "AUTO"}));
    assert_eq!(v["boots"], true, "{v}");
    command(&mut s, "disc", json!({"drive": "B:", "do": "blank", "label": "Other"}));
    for (f, n) in [("x.st", 737_280), ("x.msa", 0)] {
        let path = d.join(f).to_str().unwrap().to_string();
        command(&mut s, "disc", json!({"drive": 0, "do": "save", "path": path}));
        let l = lone_command("look", &json!({"path": path})).unwrap();
        assert!(l["files"].as_array().unwrap().iter().any(|f| f["path"] == "AUTO/HELLO.PRG"), "{l}");
        let size = std::fs::metadata(&path).unwrap().len();
        assert!(if n > 0 { size == n } else { size < 100_000 });
    }
    command(&mut s, "power_cycle", json!({}));
    seconds(&mut s, 15.0);
    let t = command(&mut s, "screen_text", json!({}));
    assert!(t["text"].as_str().unwrap().contains("From a floppy"), "{t}");
    // An absolute program, from a boot sector.
    let p = d.join("Abs.s");
    std::fs::write(&p, "\torg $40000\nstart:\tmove.w #$070,$ffff8240.w\n\tdcb.b 20000,$4e\n\tdcb.b 20000,$71\n.l:\tbra.s .l\n").unwrap();
    command(&mut s, "open", json!({"path": p.to_str().unwrap(), "stopAtStart": true}));
    stop(&mut s, 20.0);
    assert_eq!(command(&mut s, "status", json!({}))["place"], "start");
    assert_eq!(s.st.board.peek16(0x40006 + 40000), 0x60FE);
    std::fs::remove_dir_all(d).unwrap();
}

#[test]
fn floppies_are_kept_in_files() {
    let d = folder("kept");
    let path = |n: &str| d.join(n).to_str().unwrap().to_string();
    lone_command("new_disc", &json!({"path": path("a.st"), "label": "One"})).unwrap();
    let mut s = new(json!({"model": "1040stfm"}));
    let copies = path("copies");
    std::fs::create_dir_all(&copies).unwrap();
    let names = |p: &str| lone_command("look", &json!({"path": p})).unwrap()["files"].as_array().unwrap().iter().map(|f| f["path"].as_str().unwrap().to_string()).collect::<Vec<_>>();
    // Written where it is.
    command(&mut s, "open", json!({"path": path("a.st"), "copies": copies}));
    seconds(&mut s, 1.0);
    let now = s.st.board.now;
    seconds(&mut s, 1.0);
    command(&mut s, "disc", json!({"do": "write", "file": "New", "text": "x"}));
    assert_eq!(s.unsaved(), 1);
    assert_eq!(command(&mut s, "save_floppies", json!({}))["files"][0], path("a.st"));
    assert_eq!((s.unsaved(), names(&path("a.st"))), (0, vec!["NEW".to_string()]));
    // Going back to before it was means the file has to be as it was too.
    command(&mut s, "go_to", json!({"at": now}));
    assert_eq!(s.unsaved(), 1);
    command(&mut s, "save_floppies", json!({}));
    assert!(names(&path("a.st")).is_empty());
    // Not to be touched: a copy, which is used from then on.
    let a = json!({"path": path("a.st"), "copies": copies, "copy": true});
    command(&mut s, "open", a.clone());
    command(&mut s, "disc", json!({"do": "write", "file": "Other", "text": "x"}));
    command(&mut s, "disc", json!({"do": "eject"}));
    assert!(names(&path("a.st")).is_empty());
    assert_eq!(names(&path("copies/a.st")), ["OTHER"]);
    let v = command(&mut s, "open", a);
    assert_eq!(v["files"][0]["path"], "OTHER", "{v}");
    // A blank in its place: what was written's kept, and what's written next isn't put over it.
    command(&mut s, "disc", json!({"do": "write", "file": "Third", "text": "x"}));
    command(&mut s, "disc", json!({"do": "blank"}));
    let kept = std::fs::read(path("copies/a.st")).unwrap();
    assert_eq!(names(&path("copies/a.st")).len(), 2);
    command(&mut s, "disc", json!({"do": "write", "file": "Fourth", "text": "x"}));
    command(&mut s, "save_floppies", json!({}));
    assert_eq!(std::fs::read(path("copies/a.st")).unwrap(), kept);
    std::fs::remove_dir_all(d).unwrap();
}

#[test]
fn the_pointer_follows() {
    for a in [json!({"model": "1040stfm"}), json!({"model": "1040ste"}), json!({"model": "1040stfm", "mono": true})] {
        let mut s = new(a.clone());
        seconds(&mut s, 20.0);
        let f = &s.st.board.video.finished;
        let ((x0, y0, ..), (left, top), across) = (f.view(), f.origin(), if f.resolution == 0 { 2 } else { 1 });
        for (x, y) in [(150, 60), (500, 200), (300, 100), (302, 101), (90, 220), (400, 50)] {
            command(&mut s, "mouse", json!({"x": x, "y": y}));
            seconds(&mut s, 1.0);
            let at = st_core::inspect::pointer(&s.st, &mut 0).expect("no pointer");
            let at = (at.0 * across + left as i32 - x0 as i32, at.1 + top as i32 - y0 as i32);
            assert!((at.0 - x).abs() <= 3 && (at.1 - y).abs() <= 2, "{a}: {at:?} should be {:?}", (x, y));
        }
    }
}

/// Every arrangement of memory's found by the system.
#[test]
fn memory_sizes() {
    let tests: Vec<_> = [("1040stfm", 512), ("1040stfm", 2048), ("1040stfm", 2560), ("megast", 4096), ("1040ste", 512), ("1040ste", 1024), ("1040ste", 4096)]
        .into_iter()
        .map(|(model, k)| {
            std::thread::spawn(move || {
                let mut s = new(json!({"model": model, "memory": k}));
                seconds(&mut s, 4.0);
                assert_eq!(command(&mut s, "evaluate", json!({"expression": "l[phystop]"}))["value"], k * 1024, "{model} {k}K");
            })
        })
        .collect();
    for t in tests {
        t.join().unwrap();
    }
}

/// What's typed gets there, wherever the characters are on that keyboard.
#[test]
fn types() {
    let d = folder("types");
    let p = d.join("echo.s");
    std::fs::write(&p, "start: pea clear\n move.w #9,-(sp)\n trap #1\n addq.l #6,sp\nloop: move.w #1,-(sp)\n trap #1\n addq.l #2,sp\n bra.s loop\nclear: dc.b 27,'E',0\n").unwrap();
    let mut s = new(json!({"model": "1040stfm"}));
    command(&mut s, "open", json!({"path": p.to_str().unwrap()}));
    seconds(&mut s, 10.0);
    command(&mut s, "type", json!({"text": "Hello \"ST\" @ #1 ~\\| {ok}"}));
    seconds(&mut s, 4.0);
    let t = command(&mut s, "screen_text", json!({}));
    assert!(t["text"].as_str().unwrap().contains("Hello \"ST\" @ #1 ~\\| {ok}"), "{t}");
    std::fs::remove_dir_all(d).unwrap();
}
