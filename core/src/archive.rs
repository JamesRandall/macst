//! What ST files come wrapped in: ZIP, gzip and LHA.

use std::io::Read;

type Res<T> = Result<T, String>;

pub struct File {
    pub name: String,
    pub data: Vec<u8>,
}

fn le(b: &[u8], at: usize, n: usize) -> Option<usize> {
    b.get(at..at + n).map(|b| b.iter().rev().fold(0, |v, b| v << 8 | *b as usize))
}
const MOST: u64 = 1 << 30;

pub fn is_archive(b: &[u8]) -> bool {
    b.starts_with(b"PK\x03\x04") || is_lha(b)
}
/// CRC-16, as ARC has it.
fn crc16(b: &[u8]) -> usize {
    b.iter().fold(0u16, |c, b| {
        let mut c = c ^ *b as u16;
        for _ in 0..8 {
            c = if c & 1 != 0 { c >> 1 ^ 0xA001 } else { c >> 1 };
        }
        c
    }) as usize
}
fn is_lha(b: &[u8]) -> bool {
    b.len() > 22 && b[2] == b'-' && b[3] == b'l' && matches!(b[4], b'h' | b'z') && b[6] == b'-'
}
/// Everything in a ZIP or LHA.
pub fn files(b: &[u8]) -> Res<Vec<File>> {
    if is_lha(b) { lha(b) } else { zip(b) }
}

pub fn gunzip(b: &[u8]) -> Res<Vec<u8>> {
    let mut out = vec![];
    flate2::read::MultiGzDecoder::new(b).take(MOST).read_to_end(&mut out).map_err(|_| "It’s compressed, but damaged.")?;
    Ok(out)
}

fn zip(b: &[u8]) -> Res<Vec<File>> {
    let bad = || "The ZIP’s damaged.".to_string();
    let end = (0..=b.len().saturating_sub(22)).rev().take(70_000).find(|i| b[*i..].starts_with(b"PK\x05\x06")).ok_or_else(bad)?;
    let n = le(b, end + 10, 2).ok_or_else(bad)?;
    let mut at = le(b, end + 16, 4).ok_or_else(bad)?;
    let mut out = vec![];
    for _ in 0..n {
        if b.get(at..at + 4) != Some(b"PK\x01\x02") {
            return Err(bad());
        }
        let f = |o, n| le(b, at + o, n).ok_or_else(bad);
        let (method, packed, size, name, extra, comment, local) = (f(10, 2)?, f(20, 4)?, f(24, 4)?, f(28, 2)?, f(30, 2)?, f(32, 2)?, f(42, 4)?);
        let raw = b.get(at + 46..at + 46 + name).ok_or_else(bad)?;
        let name_text = String::from_utf8(raw.to_vec()).unwrap_or_else(|_| crate::fs::latin(raw));
        at += 46 + name + extra + comment;
        if name_text.ends_with('/') || name_text.starts_with("__MACOSX") {
            continue;
        }
        let from = local + 30 + le(b, local + 26, 2).ok_or_else(bad)? + le(b, local + 28, 2).ok_or_else(bad)?;
        let d = b.get(from..from + packed).ok_or_else(bad)?;
        let data = match method {
            0 => d.to_vec(),
            8 => {
                let mut v = vec![];
                flate2::read::DeflateDecoder::new(d).take((size as u64).min(MOST)).read_to_end(&mut v).map_err(|_| bad())?;
                v
            }
            _ => return Err("The ZIP’s compressed in a way that isn’t supported.".into()),
        };
        out.push(File { name: name_text, data });
    }
    Ok(out)
}

// MARK: Bits, and Huffman codes

struct Bits<'a> {
    b: &'a [u8],
    at: usize,
}
impl Bits<'_> {
    /// The next so many, without taking them. (There are noughts after the end.)
    fn peek(&self, n: u32) -> u32 {
        if n == 0 {
            return 0;
        }
        let i = self.at / 8;
        let v = (0..4).fold(0u64, |v, k| v << 8 | self.b.get(i + k).copied().unwrap_or(0) as u64) << 32;
        (v << (self.at % 8) >> (64 - n)) as u32
    }
    fn take(&mut self, n: u32) -> u32 {
        let v = self.peek(n);
        self.at += n as usize;
        v
    }
    fn over(&self) -> bool {
        self.at > self.b.len() * 8 + 64
    }
}

/// Codes of given lengths, in order: to be looked up sixteen bits at a time.
struct Codes {
    /// The length, and what it means.
    look: Vec<(u8, u16)>,
}
impl Codes {
    fn one(v: u16) -> Codes {
        Codes { look: vec![(0, v); 65536] }
    }
    fn new(lengths: &[u8]) -> Res<Codes> {
        let mut look = vec![];
        for n in 1..=16u8 {
            for (i, l) in lengths.iter().enumerate() {
                if *l == n {
                    look.resize(look.len() + (1usize << (16 - n)), (n, i as u16));
                }
            }
        }
        if look.len() > 65536 {
            return Err("It’s damaged: the codes don’t make sense.".into());
        }
        look.resize(65536, (16, 0));
        Ok(Codes { look })
    }
    fn next(&self, b: &mut Bits) -> u16 {
        let (n, v) = self.look[b.peek(16) as usize];
        b.at += n as usize;
        v
    }
}

// MARK: LHA

/// The `-lh4-` to `-lh7-` methods.
fn lzh(b: &[u8], size: usize, window: u32) -> Res<Vec<u8>> {
    let (np, pbits) = if window > 14 { (window as usize + 1, 5) } else { (14, 4) };
    let mut b = Bits { b, at: 0 };
    let mut out: Vec<u8> = Vec::with_capacity(size);
    let mut left = 0;
    let (mut c, mut p) = (Codes::one(0), Codes::one(0));
    fn lengths(b: &mut Bits, n: usize, bits: u32, special: usize) -> Res<Codes> {
        let count = b.take(bits) as usize;
        if count == 0 {
            return Ok(Codes::one(b.take(bits) as u16));
        }
        let mut l = vec![0u8; n.max(count) + 4];
        let mut i = 0;
        while i < count {
            let mut k = b.take(3);
            if k == 7 {
                while b.take(1) != 0 && k < 17 {
                    k += 1;
                }
            }
            l[i] = k as u8;
            i += 1;
            if i == special {
                i += b.take(2) as usize;
            }
        }
        l.truncate(n.max(count));
        Codes::new(&l)
    }
    while out.len() < size {
        if b.over() {
            return Err("It’s damaged: it stops short.".into());
        }
        if left == 0 {
            left = b.take(16);
            if left == 0 {
                left = 65536;
            }
            let t = lengths(&mut b, 19, 5, 3)?;
            let count = b.take(9) as usize;
            c = if count == 0 {
                Codes::one(b.take(9) as u16)
            } else {
                let mut l = vec![0u8; 510.max(count)];
                let mut i = 0;
                while i < count {
                    match t.next(&mut b) {
                        0 => i += 1,
                        1 => i += b.take(4) as usize + 3,
                        2 => i += b.take(9) as usize + 20,
                        n => {
                            l[i] = n as u8 - 2;
                            i += 1;
                        }
                    }
                }
                Codes::new(&l)?
            };
            p = lengths(&mut b, np, pbits, 99)?;
        }
        left -= 1;
        let v = c.next(&mut b) as usize;
        if v < 256 {
            out.push(v as u8);
            continue;
        }
        let n = v - 256 + 3;
        let d = match p.next(&mut b) as u32 {
            0 => 0,
            k => (1 << (k - 1)) + b.take(k - 1) as usize,
        } + 1;
        for _ in 0..n {
            // (Before the beginning, it's spaces.)
            let v = if d <= out.len() { out[out.len() - d] } else { b' ' };
            out.push(v);
        }
    }
    out.truncate(size);
    Ok(out)
}

fn lha(b: &[u8]) -> Res<Vec<File>> {
    let mut out = vec![];
    let mut at = 0;
    while at + 22 < b.len() && b[at] != 0 && is_lha(&b[at..]) {
        let h = &b[at..];
        let method = &h[2..7];
        let level = h[20];
        let (mut packed, size) = (le(h, 7, 4).unwrap(), le(h, 11, 4).unwrap());
        let mut name = String::new();
        let mut dir = String::new();
        let from;
        let crc = if level < 2 { 22 + h[21] as usize } else { 21 };
        let extensions = |mut i: usize, width: usize, name: &mut String, dir: &mut String| -> usize {
            // Each says how long the next is, at its end.
            loop {
                let Some(n) = le(h, i - width, width).filter(|n| *n > width && i + n <= h.len()) else { return i };
                let e = &h[i..i + n - width];
                match e[0] {
                    1 => *name = crate::fs::latin(&e[1..]),
                    2 => *dir = e[1..].iter().map(|c| if *c == 0xFF { '/' } else { *c as char }).collect(),
                    _ => {}
                }
                i += n;
            }
        };
        match level {
            0 | 1 => {
                let n = h[21] as usize;
                let raw = h.get(22..22 + n).ok_or("The archive’s damaged.")?;
                // (After a nought there's the ST's comment.)
                name = crate::fs::latin(raw.split(|c| *c == 0).next().unwrap());
                let end = h[0] as usize + 2;
                from = if level == 1 {
                    let i = extensions(end, 2, &mut name, &mut dir);
                    packed = packed.saturating_sub(i - end);
                    i
                } else {
                    end
                };
            }
            2 => {
                extensions(26, 2, &mut name, &mut dir);
                from = le(h, 0, 2).unwrap();
            }
            _ => return Err("The archive’s newer than is supported.".into()),
        }
        let d = h.get(from..from + packed).ok_or("The archive’s damaged: it stops short.")?;
        let name = dir + &name.replace('\\', "/");
        if method != b"-lhd-" && (size as u64) < MOST {
            let data = match method {
                b"-lh0-" | b"-lz4-" => d.to_vec(),
                b"-lh4-" => lzh(d, size, 12)?,
                b"-lh5-" => lzh(d, size, 13)?,
                b"-lh6-" => lzh(d, size, 15)?,
                b"-lh7-" => lzh(d, size, 16)?,
                b"-lh1-" => lh1(d, size)?,
                _ => return Err(format!("“{name}” is packed with {}, which isn’t supported.", String::from_utf8_lossy(method))),
            };
            if le(h, crc, 2) != Some(crc16(&data)) {
                return Err(format!("The archive’s damaged: “{name}” doesn’t add up."));
            }
            out.push(File { name, data });
        }
        at += from + packed;
    }
    Ok(out)
}

// MARK: LZHUF: codes that change as they go, for -lh1- and DMS's deep

struct Adaptive {
    freq: Vec<u32>,
    parent: Vec<usize>,
    son: Vec<usize>,
    chars: usize,
    /// How often before it's all halved.
    most: u32,
}
impl Adaptive {
    fn new(chars: usize) -> Adaptive {
        let t = chars * 2 - 1;
        let mut a = Adaptive { freq: vec![0; t + 1], parent: vec![0; t + chars], son: vec![0; t], chars, most: 0x8000 };
        for i in 0..chars {
            a.freq[i] = 1;
            a.son[i] = i + t;
            a.parent[i + t] = i;
        }
        let (mut i, mut j) = (0, chars);
        while j < t {
            a.freq[j] = a.freq[i] + a.freq[i + 1];
            a.son[j] = i;
            a.parent[i] = j;
            a.parent[i + 1] = j;
            i += 2;
            j += 1;
        }
        a.freq[t] = 0xFFFF;
        a.parent[t - 1] = 0;
        a
    }
    fn halve(&mut self) {
        let t = self.chars * 2 - 1;
        let mut j = 0;
        for i in 0..t {
            if self.son[i] >= t {
                self.freq[j] = self.freq[i].div_ceil(2);
                self.son[j] = self.son[i];
                j += 1;
            }
        }
        let (mut i, mut j) = (0, self.chars);
        while j < t {
            let f = self.freq[i] + self.freq[i + 1];
            let mut k = j;
            while k > 0 && f < self.freq[k - 1] {
                k -= 1;
            }
            self.freq.copy_within(k..j, k + 1);
            self.freq[k] = f;
            self.son.copy_within(k..j, k + 1);
            self.son[k] = i;
            i += 2;
            j += 1;
        }
        for i in 0..t {
            let k = self.son[i];
            self.parent[k] = i;
            if k < t {
                self.parent[k + 1] = i;
            }
        }
    }
    fn next(&mut self, b: &mut Bits) -> usize {
        let t = self.chars * 2 - 1;
        let root = t - 1;
        let mut c = self.son[root];
        while c < t {
            c = self.son[c + b.take(1) as usize];
        }
        let v = c - t;
        if self.freq[root] == self.most {
            self.halve();
        }
        let mut c = self.parent[v + t];
        loop {
            self.freq[c] += 1;
            let k = self.freq[c];
            let mut l = c + 1;
            if k > self.freq[l] {
                while k > self.freq[l + 1] {
                    l += 1;
                }
                self.freq[c] = self.freq[l];
                self.freq[l] = k;
                let i = self.son[c];
                self.parent[i] = l;
                if i < t {
                    self.parent[i + 1] = l;
                }
                let j = self.son[l];
                self.son[l] = i;
                self.parent[j] = c;
                if j < t {
                    self.parent[j + 1] = c;
                }
                self.son[c] = j;
                c = l;
            }
            c = self.parent[c];
            if c == 0 {
                return v;
            }
        }
    }
}
/// The top six bits of a distance: how long the code for each starting byte is, and what it means.
fn upper(i: u32) -> (u32, u32) {
    // Lengths 3 to 8, with so many codes of each.
    let (mut from, mut code) = (0, 0);
    for (n, count) in [(3, 1), (4, 3), (5, 8), (6, 12), (7, 24), (8, 16)] {
        let each = 1 << (8 - n);
        if i < from + count * each {
            return (n, code + (i - from) / each);
        }
        from += count * each;
        code += count;
    }
    unreachable!()
}
fn distance(b: &mut Bits) -> usize {
    let (n, c) = upper(b.peek(8));
    b.at += n as usize;
    (c << 6 | b.take(6)) as usize
}
fn lh1(b: &[u8], size: usize) -> Res<Vec<u8>> {
    let mut b = Bits { b, at: 0 };
    let mut a = Adaptive::new(314);
    let mut out: Vec<u8> = Vec::with_capacity(size);
    while out.len() < size {
        if b.over() {
            return Err("It’s damaged: it stops short.".into());
        }
        let c = a.next(&mut b);
        if c < 256 {
            out.push(c as u8);
        } else {
            let d = distance(&mut b) + 1;
            for _ in 0..c - 253 {
                let v = if d <= out.len() { out[out.len() - d] } else { b' ' };
                out.push(v);
            }
        }
    }
    out.truncate(size);
    Ok(out)
}
