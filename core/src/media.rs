//! What files are: discs, in all their wrappings, hard discs, programs and source.

use crate::archive::{self, File};
use crate::asm::Program;
use crate::expr::Scope;
use crate::floppy::{self, Disc};
use crate::fs::{self, Place, Volume};
use crate::{asm, prg, rom};
use std::path::Path;

pub enum Media {
    Discs(Vec<Disc>),
    HardDisc,
    /// An ST program.
    Program(Vec<u8>),
    Source,
    /// Things from an archive that aren't discs: to go on one.
    Files(Vec<File>),
    State,
    Rom,
}

pub fn extension(n: &str) -> String {
    n.rsplit_once('.').map_or(String::new(), |e| e.1.to_lowercase())
}
pub fn stem(n: &str) -> String {
    let n = n.rsplit('/').next().unwrap_or(n);
    n.rsplit_once('.').map_or(n, |e| e.0).to_string()
}
pub fn read(path: &str) -> Result<(String, Vec<u8>), String> {
    let d = std::fs::read(path).map_err(|e| format!("“{path}” can’t be read: {e}."))?;
    Ok((path.rsplit('/').next().unwrap_or(path).to_string(), d))
}

/// One disc from a file's bytes, if that's what they are.
pub fn disc(name: &str, d: &[u8]) -> Option<Result<Disc, String>> {
    let ext = extension(name);
    let r = if d.starts_with(&[0x1F, 0x8B]) {
        match archive::gunzip(d) {
            Ok(v) => return disc(&stem(name), &v),
            Err(e) => Err(e),
        }
    } else if floppy::is_msa(d) || floppy::is_stx(d) || floppy::is_dim(d) || d.starts_with(b"CAPS") || matches!(ext.as_str(), "st" | "msa" | "stx" | "dim") || floppy::is_plain(d) && d.len() < 2 << 20 && !is_rom(d) {
        Disc::from_file(d)
    } else {
        return None;
    };
    Some(r.map(|mut x| {
        x.name = stem(name);
        x
    }))
}
fn is_rom(d: &[u8]) -> bool {
    rom::unwrap(d).is_ok_and(|v| rom::identify(&v).version > 0)
}

pub fn recognise(name: &str, d: &[u8], member: Option<&str>) -> Result<Media, String> {
    if d.starts_with(crate::session::STATE) {
        return Ok(Media::State);
    }
    if let Some(r) = disc(name, d) {
        return Ok(Media::Discs(vec![r?]));
    }
    if archive::is_archive(d) {
        let mut files = archive::files(d)?;
        if let Some(m) = member {
            files.retain(|f| f.name == m);
        }
        files.retain(|f| !f.name.starts_with("__MACOSX") && !f.name.ends_with(".DS_Store"));
        files.sort_by_key(|f| natural(&f.name));
        let discs: Vec<Disc> = files.iter().filter_map(|f| disc(&f.name, &f.data)).collect::<Result<_, _>>()?;
        if !discs.is_empty() {
            return Ok(Media::Discs(discs));
        }
        if files.is_empty() {
            return Err("There’s nothing in that archive.".into());
        }
        return Ok(Media::Files(files));
    }
    let ext = extension(name);
    if prg::is_executable(d) {
        return Ok(Media::Program(d.to_vec()));
    }
    if is_rom(d) {
        return Ok(Media::Rom);
    }
    if d.len() > 3 << 20 && !fs::places(&d.to_vec(), d.len() as u64 / 512).is_empty() || d.len() > 3 << 20 && fs::is_volume(d) || matches!(ext.as_str(), "ahd" | "hd" | "hdf" | "acsi") {
        return Ok(Media::HardDisc);
    }
    if matches!(ext.as_str(), "asm" | "s" | "i") {
        return Ok(Media::Source);
    }
    Err("MacST doesn’t know that sort of file. It can open floppy discs (ST, MSA, STX, DIM), hard discs, ST programs (PRG, TOS, TTP, APP), assembly source (ASM, S), its own saved states, and ZIP and LHA archives of any of them.".into())
}

/// So that disc 2 comes before disc 10.
fn natural(s: &str) -> Vec<(u64, String)> {
    let mut out = vec![];
    let s = s.to_lowercase();
    let mut it = s.chars().peekable();
    while it.peek().is_some() {
        let mut word = String::new();
        while let Some(c) = it.next_if(|c| !c.is_ascii_digit()) {
            word.push(c);
        }
        let mut n = 0u64;
        while let Some(c) = it.next_if(|c| c.is_ascii_digit()) {
            n = n.wrapping_mul(10).wrapping_add(c as u64 - 48);
        }
        // (The word matters first.)
        out.push((0, word));
        out.push((n, String::new()));
    }
    out
}

/// A floppy that starts a program. Those that don't draw windows are run before there's a desktop, which is
/// quicker; the others from it, if this TOS knows how (`desktop`).
pub fn program_disc(name: &str, program: &[u8], desktop: bool) -> Result<Disc, String> {
    let n = fs::fit(&format!("{}.PRG", stem(name).split_whitespace().collect::<String>().replace('.', "")));
    files_disc(&stem(name), &[File { name: n.clone(), data: program.to_vec() }], Some(&n), desktop && prg::uses_gem(program))
}
/// A floppy with files on, that runs one of them if there's one to run.
pub fn files_disc(label: &str, files: &[File], run: Option<&str>, desktop: bool) -> Result<Disc, String> {
    // (As big as they need: an ordinary drive can read eleven sectors to a track.)
    let needed: usize = files.iter().map(|f| f.data.len().next_multiple_of(1024) + 128).sum::<usize>() + if run.is_some() && !desktop { files.iter().find(|f| Some(f.name.as_str()) == run).map_or(0, |f| f.data.len()) } else { 0 };
    let mut disc = Disc::new(80, 2, if needed > 800_000 { 11 } else if needed > 720_000 { 10 } else { 9 });
    let blocks = disc.data.len() as u64 / 512;
    let mut v = Volume::format(&mut disc.data, &Place::floppy(blocks), &label.chars().take(11).collect::<String>())?;
    let only = files.len() == 1;
    for f in files {
        // (An only program goes straight where it's run from.)
        if !(only && run.is_some() && !desktop) {
            v.write_file(&f.name, &f.data, None)?;
        }
    }
    if let Some(f) = run.and_then(|r| files.iter().find(|f| f.name == r)) {
        if desktop {
            let path = format!("A:\\{}", f.name.split('/').map(fs::fit).collect::<Vec<_>>().join("\\"));
            let gem = !matches!(extension(&f.name).as_str(), "tos" | "ttp");
            v.write_file("DESKTOP.INF", settings(&path, gem).as_bytes(), None)?;
            v.write_file("EMUDESK.INF", format!("#R 02\r\n#E 1A E1 FF 00 00\r\n#Z {:02X} {path}@\r\n", gem as u8).as_bytes(), None)?;
        } else {
            let n = fs::fit(&format!("{}.PRG", stem(&f.name)));
            v.write_file(&format!("AUTO/{n}"), &f.data, None)?;
        }
    }
    disc.name = label.into();
    Ok(disc)
}
/// TOS's desktop's settings, with something to run first.
fn settings(path: &str, gem: bool) -> String {
    [
        "#a000000", "#b000000", "#c7770007000600070055200505552220770557075055507703111103", "#d", &format!("#Z {:02X} {path}@", gem as u8), "#E 18 01", "#W 00 00 00 07 26 0C 00 @", "#W 00 00 02 0B 26 09 00 @", "#W 00 00 0A 0F 1A 09 00 @", "#W 00 00 0E 01 1A 09 00 @",
        "#M 00 00 00 FF A FLOPPY DISK@ @", "#M 00 01 00 FF B FLOPPY DISK@ @", "#M 00 02 00 FF C HARD DISK@ @", "#T 00 03 02 FF   TRASH@ @", "#F FF 04   @ *.*@", "#D FF 01   @ *.*@", "#G 03 FF   *.APP@ @", "#G 03 FF   *.PRG@ @", "#P 03 FF   *.TTP@ @", "#F 03 04   *.TOS@ @", "",
    ].join("\r\n")
}
/// The program in an archive that's plainly the one to run.
pub fn main_program(files: &[File]) -> Option<String> {
    let programs: Vec<&File> = files.iter().filter(|f| prg::is_executable(&f.data) && matches!(extension(&f.name).as_str(), "prg" | "tos" | "app" | "ttp")).collect();
    match programs[..] {
        [f] => Some(f.name.clone()),
        _ => None,
    }
}

/// A floppy that loads a program made for a fixed address, and jumps to it. Where it starts comes too.
pub fn loader_disc(p: &Program, bases: &[u32], scope: &dyn Scope) -> Result<(Disc, u32), String> {
    let parts: Vec<(u32, Vec<u8>)> = p.place(bases).into_iter().filter(|x| !x.1.is_empty()).collect();
    let entry = parts.first().ok_or("There’s no code in it.")?.0;
    let from = parts.iter().map(|x| x.0).min().unwrap();
    let to = parts.iter().map(|x| x.0 + x.1.len() as u32).max().unwrap();
    if to - from > 700_000 {
        return Err("Its parts are too far from one another to load from a floppy.".into());
    }
    let mut image = vec![0u8; (to - from) as usize];
    for (at, b) in &parts {
        image[(at - from) as usize..][..b.len()].copy_from_slice(b);
    }
    let sectors = image.len().div_ceil(512);
    let boot = asm::assemble(&format!("
        bra.s   go
        dcb.b   28,0
go:     move.l  #{from},a3
        move.w  #{sectors},d3
        moveq   #1,d4
next:   moveq   #0,d0
        move.w  d4,d0
        divu    #9,d0
        move.l  d0,d1
        swap    d1
        moveq   #9,d5
        sub.w   d1,d5
        cmp.w   d3,d5
        ble.s   fits
        move.w  d3,d5
fits:   move.w  d5,-(sp)
        move.w  d0,d2
        and.w   #1,d2
        move.w  d2,-(sp)
        lsr.w   #1,d0
        move.w  d0,-(sp)
        addq.w  #1,d1
        move.w  d1,-(sp)
        clr.w   -(sp)
        clr.l   -(sp)
        move.l  a3,-(sp)
        move.w  #8,-(sp)
        trap    #14
        lea     20(sp),sp
        tst.w   d0
        bne.s   next
        add.w   d5,d4
        move.w  d5,d0
        mulu    #512,d0
        add.l   d0,a3
        sub.w   d5,d3
        bne.s   next
        jmp     {entry}
"), Some(0), scope)?;
    let mut d = Disc::blank(false);
    let b = &boot.sections[0].data;
    d.data[..b.len()].copy_from_slice(b);
    fs::seal_boot(&mut d.data);
    d.data[512..512 + image.len()].copy_from_slice(&image);
    Ok((d, entry))
}

/// Reads files and folders from the Mac, as they'd be on the ST.
pub fn gather(paths: &[String]) -> Result<Vec<File>, String> {
    fn go(p: &Path, within: &str, out: &mut Vec<File>) -> Result<(), String> {
        let name = p.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default();
        if name.starts_with('.') {
            return Ok(());
        }
        let to = if within.is_empty() { name } else { format!("{within}/{name}") };
        let bad = |e: std::io::Error| format!("“{}” can’t be read: {e}.", p.display());
        if p.is_dir() {
            let mut l: Vec<_> = std::fs::read_dir(p).map_err(bad)?.filter_map(|e| e.ok().map(|e| e.path())).collect();
            l.sort();
            out.push(File { name: to.clone() + "/", data: vec![] });
            for x in l {
                go(&x, &to, out)?;
            }
        } else {
            out.push(File { name: to, data: std::fs::read(p).map_err(bad)? });
        }
        Ok(())
    }
    let mut out = vec![];
    for p in paths {
        go(Path::new(p), "", &mut out)?;
    }
    Ok(out)
}
/// Puts files on a volume, in a folder.
pub fn put(v: &mut Volume, files: &[File], within: &str) -> Result<usize, String> {
    let mut n = 0;
    for f in files {
        let to = if within.is_empty() { f.name.clone() } else { format!("{}/{}", within.trim_matches('/'), f.name) };
        if f.name.ends_with('/') {
            v.make_directory(&to)?;
        } else {
            v.write_file(&to, &f.data, None)?;
            n += 1;
        }
    }
    Ok(n)
}

#[cfg(test)]
mod tests {
    #[test]
    fn in_order() {
        let mut v = vec!["Game Disk 10.st", "game disk 2.st", "Game Disk 1.st"];
        v.sort_by_key(|s| super::natural(s));
        assert_eq!(v, ["Game Disk 1.st", "game disk 2.st", "Game Disk 10.st"]);
    }
}
