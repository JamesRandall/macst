//! Atari's file system, which is nearly MS-DOS's: FAT12 on floppies, and
//! FAT16 in the partitions of hard discs, with sectors as big as it takes.
//! Enough to list it, take files out and put files in.

use std::time::{SystemTime, UNIX_EPOCH};

/// Somewhere with sectors of 512 bytes.
pub trait Device {
    fn read(&self, n: u64, out: &mut [u8]);
    fn write(&mut self, n: u64, data: &[u8]);
}
impl Device for Vec<u8> {
    fn read(&self, n: u64, out: &mut [u8]) {
        let at = n as usize * 512;
        match self.get(at..at + 512) {
            Some(b) => out.copy_from_slice(b),
            None => out.fill(0),
        }
    }
    fn write(&mut self, n: u64, data: &[u8]) {
        let at = n as usize * 512;
        if let Some(b) = self.get_mut(at..at + 512) {
            b.copy_from_slice(data);
        }
    }
}
impl Device for crate::hd::HardDisc {
    fn read(&self, n: u64, out: &mut [u8]) {
        crate::hd::HardDisc::read(self, n, out)
    }
    fn write(&mut self, n: u64, data: &[u8]) {
        crate::hd::HardDisc::write(self, n, data)
    }
}

type Res<T> = Result<T, String>;

/// Where a file system is on its disc.
#[derive(Clone, Debug, PartialEq)]
pub struct Place {
    /// The drive it'll be.
    pub name: String,
    /// `GEM`, `BGM`, or a DOS partition's number.
    pub kind: String,
    pub first: u64,
    /// Of 512 bytes.
    pub blocks: u64,
    pub boot: bool,
    pub floppy: bool,
}
impl Place {
    pub fn floppy(blocks: u64) -> Place {
        Place { name: "A".into(), kind: "floppy".into(), first: 0, blocks, boot: true, floppy: true }
    }
    fn hard(n: usize, kind: &str, first: u64, blocks: u64, boot: bool) -> Place {
        Place { name: ((b'C' + n.min(23) as u8) as char).to_string(), kind: kind.into(), first, blocks, boot, floppy: false }
    }
}

#[derive(Clone, Debug)]
pub struct Entry {
    /// From the root, with `/` between.
    pub path: String,
    pub directory: bool,
    pub length: u32,
    /// Seconds since 1970, by the clock on the wall.
    pub date: i64,
    pub attributes: u8,
    cluster: u32,
    /// Where its entry is: a logical sector, and how far into it.
    at: (u64, usize),
}
impl Entry {
    pub fn name(&self) -> &str {
        self.path.rsplit('/').next().unwrap()
    }
    /// Read-only, hidden, system, archive.
    pub fn flags(&self) -> String {
        [(1, 'r'), (2, 'h'), (4, 's'), (32, 'a')].iter().map(|(b, c)| if self.attributes & b != 0 { *c } else { '-' }).collect()
    }
}

/// The ST's characters above 127.
const HIGH: &str = "ÇüéâäàåçêëèïîìÄÅÉæÆôöòûùÿÖÜ¢£¥ßƒáíóúñÑªº¿⌐¬½¼¡«»ãõØøœŒÀÃÕ¨´†¶©®™ĳĲאבגדהוזחטיכלמנסעפצקרשתןךםףץ§∧∞αβΓπΣσµτΦΘΩδ∮φ∈∩≡±≥≤⌠⌡÷≈°•·√ⁿ²³¯";
pub fn latin(b: &[u8]) -> String {
    b.iter().map(|c| if *c < 128 { *c as char } else { HIGH.chars().nth(*c as usize - 128).unwrap_or('·') }).collect()
}
pub fn to_latin(s: &str) -> Vec<u8> {
    s.chars().map(|c| if c.is_ascii() { c as u8 } else { HIGH.chars().position(|h| h == c).map_or(b'?', |i| i as u8 + 128) }).collect()
}

pub fn now() -> i64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map_or(0, |d| d.as_secs() as i64)
}
/// Days from 1970 to a date.
pub fn days(y: i64, m: i64, d: i64) -> i64 {
    let y = if m <= 2 { y - 1 } else { y };
    let era = y.div_euclid(400);
    let yoe = y - era * 400;
    let doy = (153 * (if m > 2 { m - 3 } else { m + 9 }) + 2) / 5 + d - 1;
    era * 146_097 + yoe * 365 + yoe / 4 - yoe / 100 + doy - 719_468
}
/// Year, month, day, hour, minute and second.
pub fn when(t: i64) -> [i64; 6] {
    let (day, s) = (t.div_euclid(86400) + 719_468, t.rem_euclid(86400));
    let era = day.div_euclid(146_097);
    let doe = day - era * 146_097;
    let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146_096) / 365;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let m = if mp < 10 { mp + 3 } else { mp - 9 };
    [yoe + era * 400 + (m <= 2) as i64, m, doy - (153 * mp + 2) / 5 + 1, s / 3600, s / 60 % 60, s % 60]
}

fn le16(b: &[u8], at: usize) -> u32 {
    b[at] as u32 | (b[at + 1] as u32) << 8
}
fn put16(b: &mut [u8], at: usize, v: u32) {
    b[at..at + 2].copy_from_slice(&(v as u16).to_le_bytes());
}

/// `NAME.EXT` as it's kept: eight characters and three.
fn short(name: &str) -> Res<[u8; 11]> {
    let mut out = [b' '; 11];
    let up = to_latin(&name.to_uppercase());
    let dot = up.iter().rposition(|c| *c == b'.').filter(|d| *d > 0);
    let (stem, ext) = match dot { Some(d) => (&up[..d], &up[d + 1..]), None => (&up[..], &[][..]) };
    let ok = |c: u8| if c <= b' ' || b"\"*+,/:;<=>?[\\]|.".contains(&c) { b'_' } else { c };
    if stem.is_empty() {
        return Err("It needs a name.".into());
    }
    for (o, c) in out[..8].iter_mut().zip(stem) {
        *o = ok(*c);
    }
    for (o, c) in out[8..].iter_mut().zip(ext) {
        *o = ok(*c);
    }
    Ok(out)
}
fn long(b: &[u8]) -> String {
    let part = |b: &[u8]| latin(b).trim_end().to_string();
    let (n, e) = (part(&b[..8]), part(&b[8..11]));
    if e.is_empty() { n } else { format!("{n}.{e}") }
}
/// A name as the ST would have it: eight characters and three, in capitals.
pub fn fit(name: &str) -> String {
    short(name).map_or("_".into(), |n| long(&n))
}

pub struct Volume<'a> {
    dev: &'a mut dyn Device,
    first: u64,
    /// Bytes to a logical sector.
    size: usize,
    per: u32,
    fat: u64,
    fats: u64,
    spf: u64,
    root: u64,
    roots: usize,
    data: u64,
    clusters: u32,
    wide: bool,
}

impl<'a> Volume<'a> {
    pub fn open(dev: &'a mut dyn Device, p: &Place) -> Res<Volume<'a>> {
        let mut b = [0; 512];
        dev.read(p.first, &mut b);
        let size = le16(&b, 11) as usize;
        let (per, reserved, fats, roots, spf) = (b[13] as u32, le16(&b, 14) as u64, b[16] as u64, le16(&b, 17) as usize, le16(&b, 22) as u64);
        let mut total = le16(&b, 19) as u64;
        if total == 0 {
            total = le16(&b, 32) as u64 | (le16(&b, 34) as u64) << 16;
        }
        if !size.is_power_of_two() || !(512..=16384).contains(&size) || !per.is_power_of_two() || !(1..=2).contains(&fats) || roots == 0 || spf == 0 || total * size as u64 / 512 > p.blocks + 64 {
            return Err("There’s no file system on it that MacST knows.".into());
        }
        // (Some floppies say there's nothing before the FAT, but there is.)
        let reserved = reserved.max(1);
        let root = reserved + fats * spf;
        let data = root + (roots * 32).div_ceil(size) as u64;
        let clusters = (total.checked_sub(data).ok_or("Its boot sector doesn’t add up.")? / per as u64) as u32;
        let wide = !p.floppy && (p.kind != "1" || clusters > 4084);
        Ok(Volume { dev, first: p.first, size, per, fat: reserved, fats, spf, root, roots, data, clusters, wide })
    }

    /// Makes an empty one.
    pub fn format(dev: &'a mut dyn Device, p: &Place, name: &str) -> Res<Volume<'a>> {
        // TOS wants fewer than 32K clusters, of two sectors, so big partitions have big sectors.
        let mut size = 512u64;
        while !p.floppy && p.blocks * 512 / size > 32_000 * 2 && size < 16384 {
            size *= 2;
        }
        let total = p.blocks * 512 / size;
        let high = p.floppy && total > 2000;
        let roots = if p.floppy { if high { 224 } else { 112 } } else { 512u64 };
        let clusters = total / 2;
        let bytes = if p.floppy { (clusters + 2) * 3 / 2 + 1 } else { (clusters + 2) * 2 };
        let spf = bytes.div_ceil(size);
        let mut b = [0u8; 512];
        let serial = now() as u32;
        b[2..8].copy_from_slice(b"MacST ");
        b[8..11].copy_from_slice(&serial.to_le_bytes()[..3]);
        put16(&mut b, 11, size as u32);
        b[13] = 2;
        put16(&mut b, 14, 1);
        b[16] = 2;
        put16(&mut b, 17, roots as u32);
        if total < 65536 {
            put16(&mut b, 19, total as u32);
        }
        b[21] = if !p.floppy { 0xF8 } else if high { 0xF0 } else if total <= 720 { 0xF8 } else { 0xF9 };
        put16(&mut b, 22, spf as u32);
        let sides = if p.floppy && total <= 860 { 1 } else { 2 };
        put16(&mut b, 24, if p.floppy { (total / 80 / sides) as u32 } else { 32 });
        put16(&mut b, 26, sides as u32);
        // Empty, from the front to the end of the root directory.
        let zero = [0; 512];
        for n in 0..(1 + 2 * spf + roots * 32 / size) * size / 512 {
            dev.write(p.first + n, &zero);
        }
        dev.write(p.first, &b);
        let mut v = Volume::open(dev, p)?;
        let media = b[21] as u32 | 0xFF00;
        v.set_fat(0, media)?;
        v.set_fat(1, 0xFFFF)?;
        if !name.is_empty() {
            v.rename_disc(name)?;
        }
        Ok(v)
    }

    // MARK: Sectors and clusters

    fn get(&self, n: u64) -> Vec<u8> {
        let k = self.size as u64 / 512;
        let mut out = vec![0; self.size];
        for (i, b) in out.chunks_mut(512).enumerate() {
            self.dev.read(self.first + n * k + i as u64, b);
        }
        out
    }
    fn put(&mut self, n: u64, d: &[u8]) {
        let k = self.size as u64 / 512;
        for (i, b) in d.chunks(512).enumerate() {
            self.dev.write(self.first + n * k + i as u64, b);
        }
    }
    fn fat(&self, c: u32) -> u32 {
        let at = if self.wide { c as usize * 2 } else { c as usize * 3 / 2 };
        let byte = |at: usize| self.get(self.fat + (at / self.size) as u64)[at % self.size] as u32;
        if self.wide {
            let s = self.get(self.fat + (at / self.size) as u64);
            return le16(&s, at % self.size);
        }
        let v = byte(at) | byte(at + 1) << 8;
        let v = if c & 1 != 0 { v >> 4 } else { v & 0xFFF };
        if v >= 0xFF0 { v | 0xF000 } else { v }
    }
    /// The whole of the table, for going through it all.
    fn table(&self) -> Vec<u32> {
        let b: Vec<u8> = (0..self.spf).flat_map(|i| self.get(self.fat + i)).collect();
        (0..self.clusters + 2).map(|c| {
            let at = if self.wide { c as usize * 2 } else { c as usize * 3 / 2 };
            if at + 1 >= b.len() {
                return 0xFFFF;
            }
            let v = le16(&b, at);
            if self.wide {
                return v;
            }
            let v = if c & 1 != 0 { v >> 4 } else { v & 0xFFF };
            if v >= 0xFF0 { v | 0xF000 } else { v }
        }).collect()
    }
    fn set_fat(&mut self, c: u32, v: u32) -> Res<()> {
        let at = if self.wide { c as usize * 2 } else { c as usize * 3 / 2 };
        let bytes: Vec<(usize, u8, u8)> = if self.wide {
            vec![(at, 0xFF, v as u8), (at + 1, 0xFF, (v >> 8) as u8)]
        } else if c & 1 != 0 {
            vec![(at, 0xF0, (v << 4) as u8), (at + 1, 0xFF, (v >> 4) as u8)]
        } else {
            vec![(at, 0xFF, v as u8), (at + 1, 0x0F, (v >> 8) as u8 & 15)]
        };
        for f in 0..self.fats {
            for (at, mask, v) in &bytes {
                let n = self.fat + f * self.spf + (at / self.size) as u64;
                let mut s = self.get(n);
                let x = &mut s[at % self.size];
                *x = *x & !mask | v & mask;
                self.put(n, &s);
            }
        }
        Ok(())
    }
    fn sector_of(&self, c: u32) -> u64 {
        self.data + (c as u64 - 2) * self.per as u64
    }
    fn chain(&self, mut c: u32) -> Res<Vec<u32>> {
        let mut out = vec![];
        while (2..self.clusters + 2).contains(&c) {
            out.push(c);
            if out.len() > self.clusters as usize {
                return Err("The disc’s damaged: a file goes round in circles.".into());
            }
            c = self.fat(c);
        }
        Ok(out)
    }
    fn allocate(&mut self, n: usize) -> Res<Vec<u32>> {
        let free: Vec<u32> = self.table().iter().enumerate().skip(2).filter(|(_, v)| **v == 0).map(|(i, _)| i as u32).take(n).collect();
        if free.len() < n {
            return Err("There isn’t room on the disc.".into());
        }
        for (i, c) in free.iter().enumerate() {
            self.set_fat(*c, free.get(i + 1).copied().unwrap_or(0xFFFF))?;
        }
        Ok(free)
    }
    fn release(&mut self, c: u32) -> Res<()> {
        for c in self.chain(c)? {
            self.set_fat(c, 0)?;
        }
        Ok(())
    }

    // MARK: Directories

    /// The sectors of a directory: the root's cluster is 0.
    fn sectors(&self, cluster: u32) -> Res<Vec<u64>> {
        if cluster == 0 {
            return Ok((self.root..self.root + (self.roots * 32).div_ceil(self.size) as u64).collect());
        }
        Ok(self.chain(cluster)?.into_iter().flat_map(|c| (0..self.per as u64).map(move |i| (c, i))).map(|(c, i)| self.sector_of(c) + i).collect())
    }
    fn entries(&self, cluster: u32, within: &str) -> Res<Vec<Entry>> {
        let mut out = vec![];
        for n in self.sectors(cluster)? {
            for (i, e) in self.get(n).chunks(32).enumerate() {
                match e[0] {
                    0 => return Ok(out),
                    0xE5 | b'.' => continue,
                    _ => {}
                }
                let name = long(e);
                let (t, d) = (le16(e, 22) as i64, le16(e, 24) as i64);
                let date = days(1980 + (d >> 9), (d >> 5 & 15).max(1), (d & 31).max(1)) * 86400 + (t >> 11) * 3600 + (t >> 5 & 63) * 60 + (t & 31) * 2;
                out.push(Entry {
                    path: if within.is_empty() { name } else { format!("{within}/{name}") }, directory: e[11] & 16 != 0, length: le16(e, 28) | le16(e, 30) << 16, date, attributes: e[11], cluster: le16(e, 26), at: (n, i * 32),
                });
            }
        }
        Ok(out)
    }
    pub fn name(&self) -> Res<String> {
        Ok(self.entries(0, "")?.into_iter().find(|e| e.attributes & 0x18 == 8).map_or(String::new(), |e| e.path.replace('.', "")))
    }
    /// Bytes free, and in all.
    pub fn space(&mut self) -> Res<(u64, u64)> {
        let each = self.per as u64 * self.size as u64;
        let free = self.table()[2..].iter().filter(|v| **v == 0).count() as u64;
        Ok((free * each, self.clusters as u64 * each))
    }
    pub fn list(&self, path: &str) -> Res<Vec<Entry>> {
        let path = path.trim_matches(['/', '\\']);
        let c = if path.is_empty() { 0 } else { self.find(path)?.filter(|e| e.directory).ok_or(format!("There’s no folder called “{path}”."))?.cluster };
        Ok(self.entries(c, path)?.into_iter().filter(|e| e.attributes & 8 == 0).collect())
    }
    pub fn tree(&self) -> Res<Vec<Entry>> {
        fn go(v: &Volume, path: &str, depth: u32, out: &mut Vec<Entry>) -> Res<()> {
            for e in v.list(path)? {
                let (d, p) = (e.directory, e.path.clone());
                out.push(e);
                if d && depth < 20 && out.len() < 50_000 {
                    go(v, &p, depth + 1, out)?;
                }
            }
            Ok(())
        }
        let mut out = vec![];
        go(self, "", 0, &mut out)?;
        Ok(out)
    }
    fn find(&self, path: &str) -> Res<Option<Entry>> {
        let mut c = 0;
        let mut within = String::new();
        let parts: Vec<&str> = path.split(['/', '\\']).filter(|p| !p.is_empty()).collect();
        for (i, p) in parts.iter().enumerate() {
            let want = fit(p);
            let Some(e) = self.entries(c, &within)?.into_iter().find(|e| e.attributes & 8 == 0 && e.name() == want) else { return Ok(None) };
            if i + 1 == parts.len() {
                return Ok(Some(e));
            }
            if !e.directory {
                return Ok(None);
            }
            (c, within) = (e.cluster, e.path);
        }
        Ok(None)
    }
    pub fn read_file(&self, path: &str) -> Res<Vec<u8>> {
        let e = self.find(path)?.filter(|e| !e.directory).ok_or(format!("There’s no file called “{path}”."))?;
        let mut out = Vec::with_capacity(e.length as usize);
        for c in self.chain(e.cluster)? {
            for i in 0..self.per as u64 {
                out.extend(self.get(self.sector_of(c) + i));
            }
        }
        if out.len() < e.length as usize {
            return Err(format!("Part of “{path}” is missing."));
        }
        out.truncate(e.length as usize);
        Ok(out)
    }

    /// Splits a path into the folder it's in, which is made if it isn't there, and its name.
    fn parent(&mut self, path: &str) -> Res<(u32, String)> {
        let parts: Vec<&str> = path.split(['/', '\\']).filter(|p| !p.is_empty()).collect();
        let (last, folders) = parts.split_last().ok_or("It needs a name.")?;
        let c = if folders.is_empty() { 0 } else { self.make_directory(&folders.join("/"))? };
        Ok((c, last.to_string()))
    }
    fn add_entry(&mut self, cluster: u32, e: &[u8; 32]) -> Res<()> {
        for n in self.sectors(cluster)? {
            let mut s = self.get(n);
            if let Some(i) = s.chunks(32).position(|x| matches!(x[0], 0 | 0xE5)) {
                s[i * 32..][..32].copy_from_slice(e);
                self.put(n, &s);
                return Ok(());
            }
        }
        if cluster == 0 {
            return Err("There’s no room for more in the disc’s root directory: use a folder.".into());
        }
        let last = *self.chain(cluster)?.last().ok_or("The folder’s damaged.")?;
        let c = self.allocate(1)?[0];
        self.set_fat(last, c)?;
        let mut s = vec![0; self.size];
        for i in 1..self.per as u64 {
            self.put(self.sector_of(c) + i, &s);
        }
        s[..32].copy_from_slice(e);
        self.put(self.sector_of(c), &s);
        Ok(())
    }
    fn entry(name: &[u8; 11], attributes: u8, cluster: u32, length: u32, date: Option<i64>) -> [u8; 32] {
        let mut e = [0; 32];
        e[..11].copy_from_slice(name);
        e[11] = attributes;
        let [y, m, d, h, n, s] = when(date.unwrap_or_else(now));
        put16(&mut e, 22, (h << 11 | n << 5 | s / 2) as u32);
        put16(&mut e, 24, ((y - 1980).clamp(0, 119) << 9 | m << 5 | d) as u32);
        put16(&mut e, 26, cluster);
        e[28..32].copy_from_slice(&length.to_le_bytes());
        e
    }

    /// Makes a folder, and any it's in. Says which cluster it's at.
    pub fn make_directory(&mut self, path: &str) -> Res<u32> {
        if let Some(e) = self.find(path)? {
            return if e.directory { Ok(e.cluster) } else { Err(format!("“{path}” is a file, not a folder.")) };
        }
        let (parent, name) = self.parent(path)?;
        let c = self.allocate(1)?[0];
        let mut s = vec![0; self.size];
        for i in 1..self.per as u64 {
            self.put(self.sector_of(c) + i, &s);
        }
        s[..32].copy_from_slice(&Self::entry(b".          ", 16, c, 0, None));
        s[32..64].copy_from_slice(&Self::entry(b"..         ", 16, parent, 0, None));
        self.put(self.sector_of(c), &s);
        self.add_entry(parent, &Self::entry(&short(&name)?, 16, c, 0, None))?;
        Ok(c)
    }
    pub fn write_file(&mut self, path: &str, data: &[u8], date: Option<i64>) -> Res<()> {
        if let Some(e) = self.find(path)? {
            if e.directory {
                return Err(format!("“{path}” is a folder."));
            }
            self.delete(path)?;
        }
        let (parent, name) = self.parent(path)?;
        let each = self.per as usize * self.size;
        let c = self.allocate(data.len().div_ceil(each))?;
        for (c, d) in c.iter().zip(data.chunks(each)) {
            for (i, s) in d.chunks(self.size).enumerate() {
                let mut b = s.to_vec();
                b.resize(self.size, 0);
                self.put(self.sector_of(*c) + i as u64, &b);
            }
        }
        let r = self.add_entry(parent, &Self::entry(&short(&name)?, 0, c.first().copied().unwrap_or(0), data.len() as u32, date));
        if let (Err(_), Some(c)) = (&r, c.first()) {
            self.release(*c)?;
        }
        r
    }
    /// Deletes a file, or a folder with all that's in it.
    pub fn delete(&mut self, path: &str) -> Res<()> {
        let e = self.find(path)?.ok_or(format!("There’s nothing called “{path}”."))?;
        if e.directory {
            for x in self.list(path)? {
                self.delete(&x.path)?;
            }
        }
        self.release(e.cluster)?;
        let mut s = self.get(e.at.0);
        s[e.at.1] = 0xE5;
        self.put(e.at.0, &s);
        Ok(())
    }
    /// Gives something another name. With no path, it's the disc's.
    pub fn rename(&mut self, path: &str, to: &str) -> Res<()> {
        if path.trim_matches('/').is_empty() {
            return self.rename_disc(to);
        }
        let e = self.find(path)?.ok_or(format!("There’s nothing called “{path}”."))?;
        let within = e.path.rsplit_once('/').map_or(String::new(), |p| format!("{}/", p.0));
        let new = fit(to);
        if new != e.name() && self.find(&format!("{within}{new}"))?.is_some() {
            return Err(format!("There’s already something called “{new}”."));
        }
        let mut s = self.get(e.at.0);
        s[e.at.1..e.at.1 + 11].copy_from_slice(&short(to)?);
        self.put(e.at.0, &s);
        Ok(())
    }
    pub fn rename_disc(&mut self, to: &str) -> Res<()> {
        let mut name = [b' '; 11];
        for (o, c) in name.iter_mut().zip(to_latin(&to.to_uppercase())) {
            *o = if c < b' ' || b"\"*+,/:;<=>?[\\]|.".contains(&c) { b'_' } else { c };
        }
        if let Some(e) = self.entries(0, "")?.into_iter().find(|e| e.attributes & 0x18 == 8) {
            let mut s = self.get(e.at.0);
            s[e.at.1..e.at.1 + 11].copy_from_slice(&name);
            self.put(e.at.0, &s);
            return Ok(());
        }
        self.add_entry(0, &Self::entry(&name, 8, 0, 0, None))
    }
}

/// Whether a boot sector will be run: its words add up to 1234.
pub fn boots(b: &[u8]) -> bool {
    b.len() >= 512 && b[..512].chunks(2).fold(0u16, |s, w| s.wrapping_add(u16::from_be_bytes([w[0], w[1]]))) == 0x1234
}
pub fn seal_boot(b: &mut [u8]) {
    let s = b[..510].chunks(2).fold(0u16, |s, w| s.wrapping_add(u16::from_be_bytes([w[0], w[1]])));
    b[510..512].copy_from_slice(&0x1234u16.wrapping_sub(s).to_be_bytes());
}

/// Whether a sector starts a file system.
pub fn is_volume(b: &[u8]) -> bool {
    let size = le16(b, 11);
    size.is_power_of_two() && (512..=16384).contains(&size) && b[13].is_power_of_two() && (1..=2).contains(&b[16]) && le16(b, 17) > 0 && le16(b, 22) > 0
}

fn be32(b: &[u8], at: usize) -> u64 {
    b[at..at + 4].iter().fold(0, |v, b| v << 8 | *b as u64)
}
/// The file systems on a disc: itself, or its partitions, by Atari's table or a PC's.
pub fn places(dev: &dyn Device, blocks: u64) -> Vec<Place> {
    let mut b = [0; 512];
    dev.read(0, &mut b);
    if blocks < 6000 {
        return if is_volume(&b) { vec![Place::floppy(blocks)] } else { vec![] };
    }
    let mut out: Vec<Place> = vec![];
    let text = |b: &[u8]| b.iter().all(|c| c.is_ascii_alphanumeric());
    let fits = |first: u64, n: u64| first > 0 && n > 0 && first + n <= blocks + 64;
    if (0..4).any(|i| b[0x1C6 + i * 12] & 1 != 0 && text(&b[0x1C7 + i * 12..0x1CA + i * 12]) && fits(be32(&b, 0x1CA + i * 12), be32(&b, 0x1CE + i * 12))) {
        for i in 0..4 {
            let e = &b[0x1C6 + i * 12..0x1D2 + i * 12];
            if e[0] & 1 == 0 {
                continue;
            }
            let (kind, first, n) = (latin(&e[1..4]), be32(e, 4), be32(e, 8));
            if kind != "XGM" {
                if fits(first, n) {
                    out.push(Place::hard(out.len(), &kind, first, n, e[0] & 0x80 != 0));
                }
                continue;
            }
            // A chain of tables, each with one partition and where the next is.
            let mut at = first;
            for _ in 0..30 {
                let mut x = [0; 512];
                dev.read(at, &mut x);
                let mut next = None;
                for k in 0..4 {
                    let e = &x[0x1C6 + k * 12..0x1D2 + k * 12];
                    if e[0] & 1 == 0 {
                        continue;
                    }
                    let (kind, f, n) = (latin(&e[1..4]), be32(e, 4), be32(e, 8));
                    if kind == "XGM" {
                        next = Some(first + f);
                    } else if fits(at + f, n) {
                        out.push(Place::hard(out.len(), &kind, at + f, n, e[0] & 0x80 != 0));
                    }
                }
                match next.filter(|n| *n > at) { Some(n) => at = n, None => break }
            }
        }
        return out;
    }
    if b[510..] == [0x55, 0xAA] {
        let l32 = |b: &[u8], at: usize| le16(b, at) as u64 | (le16(b, at + 2) as u64) << 16;
        for i in 0..4 {
            let e = &b[0x1BE + i * 16..0x1CE + i * 16];
            let (kind, first, n) = (e[4], l32(e, 8), l32(e, 12));
            match kind {
                1 | 4 | 6 | 0xE if fits(first, n) => out.push(Place::hard(out.len(), &kind.to_string(), first, n, e[0] & 0x80 != 0)),
                5 | 0xF => {
                    let mut at = first;
                    for _ in 0..30 {
                        let mut x = [0; 512];
                        dev.read(at, &mut x);
                        if x[510..] != [0x55, 0xAA] {
                            break;
                        }
                        let (k, f, n) = (x[0x1C2], l32(&x, 0x1C6), l32(&x, 0x1CA));
                        if matches!(k, 1 | 4 | 6 | 0xE) && fits(at + f, n) {
                            out.push(Place::hard(out.len(), &k.to_string(), at + f, n, false));
                        }
                        let next = l32(&x, 0x1D6);
                        if next == 0 {
                            break;
                        }
                        at = first + next;
                    }
                }
                _ => {}
            }
        }
    }
    out
}
/// Atari's partition table, for one partition after it of so many blocks. A driver, if there is one, goes in front.
pub fn table(blocks: u64, driver: &[u8]) -> Vec<u8> {
    let first = (1 + driver.len().div_ceil(512).saturating_sub(1)).next_multiple_of(2) as u64;
    let mut out = vec![0; first as usize * 512];
    out[..driver.len()].copy_from_slice(driver);
    let kind = if blocks * 512 <= 16 << 20 { b"GEM" } else { b"BGM" };
    out[0x1C2..0x1C6].copy_from_slice(&((first + blocks) as u32).to_be_bytes());
    out[0x1C6] = 0x81;
    out[0x1C7..0x1CA].copy_from_slice(kind);
    out[0x1CA..0x1CE].copy_from_slice(&(first as u32).to_be_bytes());
    out[0x1CE..0x1D2].copy_from_slice(&(blocks as u32).to_be_bytes());
    if !driver.is_empty() {
        seal_boot(&mut out);
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    fn exercise(mut b: Vec<u8>, p: Place, small: usize) {
        let mut v = Volume::format(&mut b, &p, "Test disc").unwrap();
        assert_eq!(v.name().unwrap(), "TEST DISC");
        let big: Vec<u8> = (0..small).map(|i| (i * 7 / 3) as u8).collect();
        let all = v.space().unwrap();
        v.write_file("Folder/Inside it/big.bin", &big, None).unwrap();
        v.write_file("README.TXT", b"Hello", Some(500_000_000)).unwrap();
        for i in 0..60 {
            v.write_file(&format!("many/f{i}"), &[i], None).unwrap();
        }
        let t = v.tree().unwrap();
        assert!(t.iter().any(|e| e.path == "FOLDER/INSIDE_I/BIG.BIN" && e.length as usize == small));
        assert!(t.iter().any(|e| e.path == "README.TXT" && e.date == 500_000_000), "{t:?}");
        assert_eq!(v.read_file("folder/inside it/BIG.BIN").unwrap(), big);
        assert_eq!(v.read_file("many/f59").unwrap(), [59]);
        v.rename("README.TXT", "new.txt").unwrap();
        assert!(v.rename("NEW.TXT", "many").is_err());
        for n in ["many", "folder", "new.txt"] {
            v.delete(n).unwrap();
        }
        assert_eq!(v.space().unwrap(), all);
        assert!(v.write_file("huge", &vec![0; all.1 as usize + 1], None).is_err());
        assert_eq!(v.space().unwrap(), all);
    }
    #[test]
    fn floppies() {
        for n in [720, 1440, 2880] {
            exercise(vec![0; n * 512], Place::floppy(n as u64), 200_000);
        }
    }
    #[test]
    fn partitions() {
        for mb in [8u64, 100] {
            let blocks = mb << 11;
            let mut b = table(blocks, &[]);
            b.resize(b.len() + blocks as usize * 512, 0);
            let n = b.len() as u64 / 512;
            let p = places(&b, n);
            assert_eq!((p.len(), p[0].name.as_str(), p[0].blocks), (1, "C", blocks));
            exercise(b, p[0].clone(), 1_000_000);
        }
    }
    #[test]
    fn dates() {
        assert_eq!(when(days(1985, 6, 1) * 86400 + 3661), [1985, 6, 1, 1, 1, 1]);
        assert_eq!(HIGH.chars().count(), 128);
    }
}
