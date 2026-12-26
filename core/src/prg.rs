//! The ST's programs: a header, the code, the data, the names if they were
//! left in, and which longs need the address it's loaded at adding.

use crate::asm::{Kind, Program, Section};

pub fn is_executable(b: &[u8]) -> bool {
    b.starts_with(&[0x60, 0x1A]) && b.len() > 28
}

/// The order sections go in, and where each is from the start.
pub fn layout(p: &Program) -> Vec<u32> {
    let mut out = vec![0; p.sections.len()];
    let mut at = 0u32;
    for kind in [Kind::Code, Kind::Data, Kind::Bss] {
        for (i, s) in p.sections.iter().enumerate().filter(|(_, s)| s.kind == kind) {
            at = at.next_multiple_of(2);
            out[i] = at;
            at += s.size.max(s.data.len() as u32);
        }
    }
    out
}

/// Makes one, with its names if they're wanted.
pub fn write(p: &Program, names: bool) -> Vec<u8> {
    let bases = layout(p);
    let placed = p.place(&bases);
    let mut body: Vec<u8> = vec![];
    let mut sizes = [0u32; 3];
    let mut relocs = vec![];
    let mut end = 0;
    for (k, kind) in [Kind::Code, Kind::Data, Kind::Bss].into_iter().enumerate() {
        for (i, s) in p.sections.iter().enumerate().filter(|(_, s)| s.kind == kind) {
            end = bases[i] + s.size.max(s.data.len() as u32);
            if kind != Kind::Bss {
                body.resize(bases[i] as usize, 0);
                body.extend(&placed[i].1);
                body.resize(end as usize, 0);
                relocs.extend(s.relocs.iter().map(|r| bases[i] + r.0));
            }
        }
        end = end.next_multiple_of(2);
        if kind != Kind::Bss {
            body.resize(end as usize, 0);
        }
        sizes[k] = end;
    }
    let (text, data, bss) = (sizes[0], sizes[1] - sizes[0], sizes[2] - sizes[1]);
    let mut symbols: Vec<u8> = vec![];
    if names {
        for (n, s, at) in p.labels.iter().filter(|l| l.1.is_some() && !l.0.contains('$')) {
            let s = s.unwrap();
            let (flag, base) = match p.sections[s].kind { Kind::Code => (0x0200, 0), Kind::Data => (0x0400, text), Kind::Bss => (0x0100, text + data) };
            let n = crate::fs::to_latin(n);
            // GST's way of having names longer than eight characters.
            let long = n.len() > 8;
            let mut e = n[..n.len().min(8)].to_vec();
            e.resize(8, 0);
            symbols.extend(e);
            symbols.extend((0x8000u16 | flag | if long { 0x48 } else { 0 }).to_be_bytes());
            symbols.extend((bases[s] + at - base).to_be_bytes());
            if long {
                let mut e = n[8..n.len().min(22)].to_vec();
                e.resize(14, 0);
                symbols.extend(e);
            }
        }
    }
    let mut out = vec![0x60, 0x1A];
    for v in [text, data, bss, symbols.len() as u32, 0, 0] {
        out.extend(v.to_be_bytes());
    }
    out.extend([0, 0]);
    out.extend(body);
    out.extend(symbols);
    relocs.sort();
    let mut it = relocs.into_iter();
    match it.next() {
        None => out.extend([0; 4]),
        Some(first) => {
            out.extend(first.to_be_bytes());
            let mut at = first;
            for r in it {
                let mut d = r - at;
                while d > 254 {
                    out.push(1);
                    d -= 254;
                }
                out.push(d as u8);
                at = r;
            }
            out.push(0);
        }
    }
    out
}

/// Reads one: always three sections.
pub fn read(b: &[u8]) -> Result<Program, String> {
    let bad = || "The program’s damaged.".to_string();
    if !is_executable(b) {
        return Err("It isn’t an ST program.".into());
    }
    let long = |at: usize| b.get(at..at + 4).map(|b| u32::from_be_bytes(b.try_into().unwrap())).ok_or_else(bad);
    let (text, data, bss, names) = (long(2)?, long(6)?, long(10)?, long(14)?);
    let whole = (text as u64 + data as u64) as usize;
    let body = b.get(28..28 + whole).ok_or_else(bad)?;
    if bss > 1 << 26 {
        return Err(bad());
    }
    let starts = [0, text, text + data];
    let of = |v: u32| if v >= starts[2] && (bss > 0 || v > starts[2]) { 2 } else if v >= starts[1] && data > 0 { 1 } else { 0 };
    let section = |name: &str, kind, d: &[u8], size| Section { name: name.into(), kind, data: d.to_vec(), size, ..Default::default() };
    let mut p = Program { sections: vec![section("text", Kind::Code, &body[..text as usize], 0), section("data", Kind::Data, &body[text as usize..], 0), section("bss", Kind::Bss, &[], bss)], ..Default::default() };

    // Its names: DRI's of eight characters, or GST's with the next entry for the rest.
    let table = b.get(28 + whole..28 + whole + names as usize).unwrap_or(&[]);
    let mut i = 0;
    while let Some(e) = table.get(i..i + 14) {
        i += 14;
        let mut n = e[..8].to_vec();
        let kind = u16::from_be_bytes([e[8], e[9]]);
        let v = u32::from_be_bytes(e[10..14].try_into().unwrap());
        if kind & 0x48 == 0x48 {
            n.extend(table.get(i..i + 14).unwrap_or(&[]));
            i += 14;
        }
        let n = crate::fs::latin(n.split(|c| *c == 0).next().unwrap());
        let s = match kind & 0x0700 { 0x0200 => 0, 0x0400 => 1, 0x0100 => 2, _ => continue };
        if n.is_empty() || kind & 0x80 != 0 {
            continue;
        }
        // (Some linkers count from the start of the program, and some from the start of its section.)
        let size = [text, data, bss][s];
        let v = if v >= size && v >= starts[s] && s > 0 { v - starts[s] } else { v };
        p.labels.push((n, Some(s), v));
    }

    let mut at = 28 + whole + names as usize;
    let absolute = b[26] != 0 || b[27] != 0;
    let first = if absolute { 0 } else { long(at).unwrap_or(0) };
    if first != 0 {
        at += 4;
        let mut r = first;
        loop {
            if r as usize + 4 > whole {
                return Err(bad());
            }
            let v = u32::from_be_bytes(body[r as usize..r as usize + 4].try_into().unwrap());
            let (s, to) = ((r >= text) as usize, of(v));
            let o = r - starts[s];
            // (One that's across the join can't be put in either.)
            if let Some(d) = p.sections[s].data.get_mut(o as usize..o as usize + 4) {
                d.copy_from_slice(&v.wrapping_sub(starts[to]).to_be_bytes());
                p.sections[s].relocs.push((o, to));
            }
            loop {
                match b.get(at) {
                    Some(0) | None => return Ok(p),
                    Some(1) => r += 254,
                    Some(d) => {
                        r += *d as u32;
                        at += 1;
                        break;
                    }
                }
                at += 1;
            }
        }
    }
    Ok(p)
}

/// Whether it draws windows, and so can't be run before there's a desktop.
pub fn uses_gem(b: &[u8]) -> bool {
    read(b).is_ok_and(|p| p.sections[0].data.chunks(2).any(|w| w == [0x4E, 0x42]))
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn there_and_back() {
        let src = "start: move.l #words,a0\n lea space,a1\n jsr a_long_way_off\n rts\n dcb.b 700,1\n even\na_long_way_off: move.l words+4,d0\n rts\n section d,data\nwords: dc.l start,space,words\n section b,bss\nspace: ds.l 20\n";
        let p = crate::asm::assemble(src, None, &crate::expr::Nothing).unwrap();
        let b = write(&p, true);
        let q = read(&b).unwrap();
        let at = |p: &Program| {
            let bases: Vec<u32> = layout(p).iter().map(|b| b + 0x12340).collect();
            (p.place(&bases).into_iter().filter(|x| !x.1.is_empty()).collect::<Vec<_>>(), p.labels.iter().filter_map(|l| l.1.map(|s| (l.0.clone(), bases[s] + l.2))).collect::<Vec<_>>())
        };
        let (a, b) = (at(&p), at(&q));
        assert_eq!(a.0, b.0);
        assert_eq!(a.1.len(), 4);
        for l in &a.1 {
            assert!(b.1.contains(l), "{l:?} {:?}", b.1);
        }
        assert!(!uses_gem(&write(&p, false)));
    }
}
