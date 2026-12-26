//! The C API: see include/st.h.
//!
//! A session isn't thread-safe: whoever has it uses it from one thread at a time.

use st_core::inspect;
use st_core::machine::Stop;
use st_core::rewind::THUMB;
use st_core::session::{lone_command, Session};
use serde_json::{json, Value};
use std::ffi::{c_char, CStr, CString};
use std::slice;

fn string(s: String) -> *mut c_char {
    CString::new(s.replace('\0', "")).unwrap().into_raw()
}
fn word(p: *const c_char) -> String {
    if p.is_null() { String::new() } else { unsafe { CStr::from_ptr(p) }.to_string_lossy().into_owned() }
}
unsafe fn bytes<'a>(p: *const u8, n: usize) -> &'a [u8] {
    if p.is_null() || n == 0 { &[] } else { unsafe { slice::from_raw_parts(p, n) } }
}

#[repr(C)]
pub struct Frame {
    pixels: *const u32,
    width: u32,
    rows: u32,
    mono: bool,
    ntsc: bool,
    resolution: u8,
    view: [u16; 4],
    origin: [u16; 2],
    left: u16,
    right: u16,
    top: u16,
    bottom: u16,
    number: u64,
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn st_new(machine: *const c_char, error: *mut *mut c_char) -> *mut Session {
    let r = serde_json::from_str::<Value>(&word(machine)).map_err(|e| e.to_string()).and_then(|a| Session::new(&a));
    match r {
        Ok(s) => Box::into_raw(Box::new(s)),
        Err(e) => {
            if !error.is_null() {
                unsafe { *error = string(e) };
            }
            std::ptr::null_mut()
        }
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn st_free(s: *mut Session) {
    if !s.is_null() {
        drop(unsafe { Box::from_raw(s) });
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn st_string_free(s: *mut c_char) {
    if !s.is_null() {
        drop(unsafe { CString::from_raw(s) });
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn st_run(s: &mut Session, clocks: u64) -> i32 {
    match s.run(clocks) {
        Stop::Time => 0,
        Stop::Frame => 1,
        Stop::Debugger => 2,
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn st_now(s: &Session) -> u64 {
    s.st.board.now
}
#[unsafe(no_mangle)]
pub extern "C" fn st_hz(s: &Session) -> f64 {
    s.st.config.hz()
}
#[unsafe(no_mangle)]
pub extern "C" fn st_rate(s: &Session) -> f64 {
    let v = &s.st.board.video;
    s.st.config.hz() / (v.lines() as f64 * v.line_clocks as f64).max(1.0)
}

#[unsafe(no_mangle)]
pub extern "C" fn st_frame(s: &Session, out: &mut Frame) {
    let f = &s.st.board.video.finished;
    let (x, y, w, h) = f.view();
    let (left, top) = f.origin();
    *out = Frame {
        pixels: f.pixels.as_ptr(), width: f.width as u32, rows: f.lines as u32, mono: f.mono, ntsc: f.ntsc, resolution: f.resolution, view: [x as u16, y as u16, w as u16, h as u16], origin: [left as u16, top as u16],
        left: f.used.left, right: f.used.right, top: f.used.top, bottom: f.used.bottom, number: f.number,
    };
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn st_audio(s: &mut Session, out: *mut f32, max: usize) -> usize {
    let o = &mut s.st.board.sound.output;
    let n = o.len().min(max) & !1;
    unsafe { std::ptr::copy_nonoverlapping(o.as_ptr(), out, n) };
    o.clear();
    n
}
#[unsafe(no_mangle)]
pub unsafe extern "C" fn st_scope(s: &Session, out: *mut i8) {
    let out = unsafe { slice::from_raw_parts_mut(out, 4096) };
    out.fill(0);
    for (c, o) in s.st.board.sound.scope.iter().zip(out.chunks_mut(1024)) {
        for (v, o) in c.iter().zip(o) {
            *o = *v;
        }
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn st_key(s: &mut Session, code: u8, down: bool) {
    s.key(code, down);
}
#[unsafe(no_mangle)]
pub extern "C" fn st_mouse(s: &mut Session, dx: f64, dy: f64) {
    s.mouse(dx, dy);
}
#[unsafe(no_mangle)]
pub extern "C" fn st_point(s: &mut Session, x: f64, y: f64) {
    s.point(x, y);
}
#[unsafe(no_mangle)]
pub extern "C" fn st_port(s: &mut Session, port: u8, bits: u16) {
    s.port(port, bits);
}

#[unsafe(no_mangle)]
pub extern "C" fn st_lights(s: &mut Session) -> u32 {
    let (typing, hard) = (s.is_typing(), s.hard_light());
    let halted = s.st.cpu.halted;
    let b = &mut s.st.board;
    let motors = (0..2).fold(0, |v, i| v | ((b.fdc.drives[i].present && b.fdc.drives[i].motor) as u32) << i);
    b.power as u32 | motors << 1 | (b.fdc.writing() as u32) << 5 | (hard as u32) << 6 | (typing as u32) << 7 | (b.ikbd.caps as u32) << 8 | (halted as u32) << 9 | (s.debug.pending.is_some() as u32) << 10
}
#[unsafe(no_mangle)]
pub unsafe extern "C" fn st_steps(s: &Session, out: *mut u32) {
    for (i, d) in s.st.board.fdc.drives.iter().enumerate() {
        unsafe { *out.add(i) = d.steps };
    }
}
#[unsafe(no_mangle)]
pub extern "C" fn st_unsaved(s: &Session) -> u32 {
    s.unsaved() | (s.st.hard_discs().iter().any(|h| h.unsaved()) as u32) << 4
}
#[unsafe(no_mangle)]
pub extern "C" fn st_printed(s: &Session) -> u64 {
    s.st.board.printed_total
}
#[unsafe(no_mangle)]
pub unsafe extern "C" fn st_command(s: *mut Session, name: *const c_char, arguments: *const c_char) -> *mut c_char {
    let a: Value = serde_json::from_str(&word(arguments)).unwrap_or(Value::Null);
    let r = match unsafe { s.as_mut() } {
        Some(s) => s.command(&word(name), &a),
        None => lone_command(&word(name), &a),
    };
    string(match r {
        Ok(v) => json!({"ok": v}).to_string(),
        Err(e) => json!({"error": e}).to_string(),
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn st_peek(s: &Session, address: u32, out: *mut u8, length: usize) {
    s.peek(address, unsafe { slice::from_raw_parts_mut(out, length) });
}
#[unsafe(no_mangle)]
pub unsafe extern "C" fn st_poke(s: &mut Session, address: u32, data: *const u8, length: usize) -> bool {
    s.write(address, unsafe { bytes(data, length) }).is_ok()
}

#[unsafe(no_mangle)]
pub extern "C" fn st_save_state(s: &mut Session, length: &mut usize) -> *mut u8 {
    let v = s.save_state();
    *length = v.len();
    Box::into_raw(v.into_boxed_slice()) as *mut u8
}
#[unsafe(no_mangle)]
pub unsafe extern "C" fn st_bytes_free(p: *mut u8, length: usize) {
    if !p.is_null() {
        drop(unsafe { Box::from_raw(std::ptr::slice_from_raw_parts_mut(p, length)) });
    }
}
#[unsafe(no_mangle)]
pub unsafe extern "C" fn st_load_state(s: &mut Session, data: *const u8, length: usize) -> *mut c_char {
    match s.load_state(unsafe { bytes(data, length) }) {
        Ok(()) => std::ptr::null_mut(),
        Err(e) => string(e),
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn st_thumbnail(s: &Session, index: usize, out: *mut u32) -> u64 {
    match s.rewind.snapshots.get(index) {
        Some(p) => {
            unsafe { std::ptr::copy_nonoverlapping(p.thumbnail.as_ptr(), out, THUMB.0 * THUMB.1) };
            p.at
        }
        None => 0,
    }
}
/// The screen as text. Free it with st_string_free.
#[unsafe(no_mangle)]
pub extern "C" fn st_screen_text(s: &Session) -> *mut c_char {
    string(inspect::screen_text(&s.st).join("\n"))
}
