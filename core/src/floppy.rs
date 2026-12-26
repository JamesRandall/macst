//! Floppy discs, and what they're kept in: plain images (ST), Atari's own
//! packed ones (MSA), FastCopy's (DIM) and Pasti's (STX), which keep what
//! copy protection needs.

use std::collections::BTreeMap;
use std::sync::Arc;

pub const SECTOR: usize = 512;

/// A sector of a track that isn't laid out as the ST's own format is.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct Odd {
    /// What its header says: track, side, number and size.
    pub id: [u8; 4],
    pub data: Vec<u8>,
    /// Bits that read differently each time.
    pub fuzzy: Vec<u8>,
    /// What the controller says of it: 8 for a bad sum, 16 for no data, 32 for deleted.
    pub status: u8,
    /// Where on the track it starts, in bytes.
    pub at: u32,
    /// How long it takes to read, in microseconds: 0 for the usual.
    pub time: u32,
}
#[derive(Clone, Debug, Default, PartialEq)]
pub struct Track {
    pub sectors: Vec<Odd>,
    /// All of it, as Read Track finds it, if that's been kept.
    pub image: Vec<u8>,
    pub length: u32,
}

#[derive(Clone, Default)]
pub struct Disc {
    pub data: Vec<u8>,
    pub tracks: usize,
    pub sides: usize,
    /// Sectors to a track: 9, 10 or 11, or 18 and up for high density.
    pub sectors: usize,
    /// Protected tracks, by twice the track and the side.
    pub odd: Arc<BTreeMap<u16, Track>>,
    /// The file they came from, which is as it's kept.
    original: Arc<Vec<u8>>,
    pub protected: bool,
    pub changed: bool,
    pub name: String,
    /// Where it's kept.
    pub file: Option<String>,
}

fn le16(b: &[u8], at: usize) -> usize {
    b.get(at..at + 2).map_or(0, |b| b[0] as usize | (b[1] as usize) << 8)
}
fn le32(b: &[u8], at: usize) -> usize {
    le16(b, at) | le16(b, at + 2) << 16
}
fn be16(b: &[u8], at: usize) -> usize {
    b.get(at..at + 2).map_or(0, |b| (b[0] as usize) << 8 | b[1] as usize)
}

pub fn is_msa(b: &[u8]) -> bool {
    b.starts_with(&[0x0E, 0x0F]) && b.len() > 10 && (1..=40).contains(&be16(b, 2)) && be16(b, 4) < 2 && be16(b, 8) < 90
}
pub fn is_dim(b: &[u8]) -> bool {
    b.starts_with(&[0x42, 0x42]) && b.len() > 32 && b.len() % 512 == 32
}
pub fn is_stx(b: &[u8]) -> bool {
    b.starts_with(b"RSY\0")
}
/// Tracks, sides and sectors, from an image's size and what its boot sector says.
fn shape(b: &[u8]) -> Option<(usize, usize, usize)> {
    let n = b.len() / SECTOR;
    let fits = |s: usize, h: usize| s > 0 && h > 0 && n % (s * h) == 0 && (35..=86).contains(&(n / (s * h)));
    let (s, h, total) = (le16(b, 24), le16(b, 26), le16(b, 19));
    if total == n && (1..=40).contains(&s) && (1..=2).contains(&h) && fits(s, h) {
        return Some((n / (s * h), h, s));
    }
    // One side's 80 tracks of 11 at most.
    let sides = if n <= 86 * 11 && n < 82 * 9 * 2 && !fits_both(n) { [1, 2] } else { [2, 1] };
    for h in sides {
        for s in [9, 10, 11, 18, 21, 8, 36] {
            if fits(s, h) && (78..=86).contains(&(n / (s * h))) {
                return Some((n / (s * h), h, s));
            }
        }
    }
    [(9, 1), (9, 2), (10, 2), (8, 1)].iter().find(|(s, h)| fits(*s, *h)).map(|&(s, h)| (n / (s * h), h, s))
}
fn fits_both(n: usize) -> bool {
    n >= 1280
}
pub fn is_plain(b: &[u8]) -> bool {
    b.len() % SECTOR == 0 && b.len() >= 300_000 && shape(b).is_some()
}

impl Disc {
    pub fn new(tracks: usize, sides: usize, sectors: usize) -> Disc {
        Disc { data: vec![0; tracks * sides * sectors * SECTOR], tracks, sides, sectors, ..Default::default() }
    }
    pub fn blank(high: bool) -> Disc {
        Disc::new(80, 2, if high { 18 } else { 9 })
    }
    pub fn from_file(b: &[u8]) -> Result<Disc, String> {
        if is_stx(b) {
            return Disc::pasti(b);
        }
        if is_msa(b) {
            return Disc::msa(b);
        }
        let b = if is_dim(b) { &b[32..] } else { b };
        if b.starts_with(b"CAPS") {
            return Err("This is an IPF image, which needs a decoder that can’t be included. An ST, MSA or STX image of the same disc will work.".into());
        }
        if b.len() % SECTOR != 0 {
            return Err("That isn’t an Atari ST disc image: it isn’t a whole number of sectors.".into());
        }
        let (tracks, sides, sectors) = shape(b).ok_or("That isn’t the size of any Atari ST disc.")?;
        Ok(Disc { data: b.to_vec(), tracks, sides, sectors, ..Default::default() })
    }
    fn msa(b: &[u8]) -> Result<Disc, String> {
        let bad = || "This MSA image is damaged.".to_string();
        let (sectors, sides, first, last) = (be16(b, 2), be16(b, 4) + 1, be16(b, 6), be16(b, 8));
        let mut d = Disc::new((last + 1).max(80), sides, sectors);
        let size = sectors * SECTOR;
        let mut at = 10;
        for t in first..=last {
            for h in 0..sides {
                let n = be16(b, at);
                let body = b.get(at + 2..at + 2 + n).ok_or_else(bad)?;
                at += 2 + n;
                let out = &mut d.data[(t * sides + h) * size..][..size];
                if n == size {
                    out.copy_from_slice(body);
                    continue;
                }
                // Runs: E5, what of, and how many.
                let (mut i, mut o) = (0, 0);
                while i < n && o < size {
                    if body[i] == 0xE5 {
                        let (v, k) = (*body.get(i + 1).ok_or_else(bad)?, be16(body, i + 2));
                        out.get_mut(o..o + k).ok_or_else(bad)?.fill(v);
                        o += k;
                        i += 4;
                    } else {
                        out[o] = body[i];
                        o += 1;
                        i += 1;
                    }
                }
                if o != size {
                    return Err(bad());
                }
            }
        }
        Ok(d)
    }
    fn to_msa(&self) -> Vec<u8> {
        let mut out = vec![0x0E, 0x0F];
        for v in [self.sectors, self.sides - 1, 0, self.tracks - 1] {
            out.extend((v as u16).to_be_bytes());
        }
        for t in self.data.chunks(self.sectors * SECTOR) {
            let mut p = vec![];
            let mut i = 0;
            while i < t.len() {
                let n = t[i..].iter().take_while(|b| **b == t[i]).count();
                if n > 4 || t[i] == 0xE5 {
                    p.extend([0xE5, t[i], (n >> 8) as u8, n as u8]);
                } else {
                    p.extend(&t[i..i + n]);
                }
                i += n;
            }
            let body = if p.len() < t.len() { &p[..] } else { t };
            out.extend((body.len() as u16).to_be_bytes());
            out.extend(body);
        }
        out
    }
    /// Pasti's: each track's sectors with their headers, timings and fuzzy bits.
    fn pasti(b: &[u8]) -> Result<Disc, String> {
        let bad = || "This STX image is damaged.".to_string();
        let count = *b.get(10).ok_or_else(bad)? as usize;
        let newer = b[11] == 2;
        let mut odd = BTreeMap::new();
        let mut at = 16;
        for _ in 0..count {
            let size = le32(b, at);
            let r = b.get(at..at + size.max(16)).ok_or_else(bad)?;
            at += size.max(16);
            let (fuzzy, sectors, flags, length, number) = (le32(r, 4), le16(r, 8), le16(r, 10), le16(r, 12), r[14]);
            let mut t = Track { length: if length > 1000 { length as u32 } else { 6250 }, ..Default::default() };
            if flags & 1 == 0 {
                // Plain sectors, one after another.
                for s in 0..sectors {
                    let d = r.get(16 + s * SECTOR..16 + (s + 1) * SECTOR).ok_or_else(bad)?;
                    t.sectors.push(Odd { id: [number & 0x7F, number >> 7, s as u8 + 1, 2], data: d.to_vec(), at: place(s, sectors), ..Default::default() });
                }
            } else {
                let mut mask = 16 + sectors * 16;
                let start = mask + fuzzy;
                if flags & 0x40 != 0 {
                    let from = start + if flags & 0x80 != 0 { 4 } else { 2 };
                    let n = le16(r, from - 2);
                    t.image = r.get(from..(from + n).min(r.len())).unwrap_or(&[]).to_vec();
                }
                for s in 0..sectors {
                    let h = &r[16 + s * 16..32 + s * 16];
                    let (offset, bit, time, id, status) = (le32(h, 0), le16(h, 4), le16(h, 6), [h[8], h[9], h[10], h[11]], h[14]);
                    let n = 128usize << (id[3] & 3);
                    let mut o = Odd { id, status: status & 0x38, at: bit as u32 / 16, time: if newer || status & 1 != 0 { time as u32 } else { 0 }, ..Default::default() };
                    if status & 0x10 == 0 {
                        o.data = r.get(start + offset..start + offset + n).ok_or_else(bad)?.to_vec();
                    }
                    if status & 0x80 != 0 {
                        o.fuzzy = r.get(mask..mask + n).ok_or_else(bad)?.to_vec();
                        mask += n;
                    }
                    t.sectors.push(o);
                }
            }
            odd.insert((number & 0x7F) as u16 * 2 | (number >> 7) as u16, t);
        }
        // What there is of a plain disc in it, so its files can be seen.
        let sides = 1 + odd.keys().any(|k| k & 1 != 0) as usize;
        let sectors = odd.get(&0).map_or(9, |t| t.sectors.len()).clamp(9, 11);
        let mut d = Disc::new(80.max(odd.keys().max().map_or(0, |k| *k as usize / 2 + 1)), sides, sectors);
        for (k, t) in &odd {
            for s in t.sectors.iter().filter(|s| s.data.len() == SECTOR) {
                if let Some(o) = d.offset(*k as usize / 2, *k as usize & 1, s.id[2] as usize) {
                    d.data[o..o + SECTOR].copy_from_slice(&s.data);
                }
            }
        }
        (d.odd, d.original, d.protected) = (Arc::new(odd), Arc::new(b.to_vec()), true);
        Ok(d)
    }

    /// As a file: MSA if that's what it's called, or the plain sort, unless it's one that can't be.
    pub fn to_file(&self, name: &str) -> Vec<u8> {
        if self.is_odd() {
            self.original.to_vec()
        } else if name.to_lowercase().ends_with(".msa") {
            self.to_msa()
        } else {
            self.data.clone()
        }
    }
    pub fn is_odd(&self) -> bool {
        !self.odd.is_empty()
    }
    pub fn high_density(&self) -> bool {
        self.sectors >= 16
    }
    fn offset(&self, track: usize, side: usize, sector: usize) -> Option<usize> {
        (track < self.tracks && side < self.sides && (1..=self.sectors).contains(&sector)).then(|| ((track * self.sides + side) * self.sectors + sector - 1) * SECTOR)
    }
    /// A track as the head finds it: nothing, if there's nothing there.
    pub fn track(&self, track: usize, side: usize) -> Track {
        if self.is_odd() {
            return self.odd.get(&((track * 2 + side) as u16)).cloned().unwrap_or(Track { length: 6250, ..Default::default() });
        }
        if track >= self.tracks || side >= self.sides {
            return Track { length: 6250, ..Default::default() };
        }
        let n = self.sectors;
        let sectors = (1..=n).map(|s| {
            let o = self.offset(track, side, s).unwrap();
            Odd { id: [track as u8, side as u8, s as u8, 2], data: self.data[o..o + SECTOR].to_vec(), at: place(s - 1, n), ..Default::default() }
        });
        Track { sectors: sectors.collect(), image: vec![], length: if n >= 16 { 12500 } else { 6250.max(place(n, n)) } }
    }
    /// Whether there was anywhere to put it.
    pub fn write(&mut self, track: usize, side: usize, sector: usize, d: &[u8]) -> bool {
        let Some(o) = self.offset(track, side, sector).filter(|_| !self.is_odd()) else { return false };
        self.data[o..o + d.len().min(SECTOR)].copy_from_slice(&d[..d.len().min(SECTOR)]);
        self.changed = true;
        true
    }
    /// A whole track's been written, which is what formatting is. The disc has one shape, so it's
    /// changed to suit if this is how it's going to be from now on.
    pub fn format(&mut self, track: usize, side: usize, sectors: &[Odd]) {
        if self.is_odd() || track >= 86 {
            return;
        }
        let good: Vec<&Odd> = sectors.iter().filter(|s| s.data.len() == SECTOR && s.id[2] > 0 && s.id[2] < 40).collect();
        let most = good.iter().map(|s| s.id[2] as usize).max().unwrap_or(0);
        let want = (self.tracks.max(track + 1), self.sides.max(side + 1), if track == 0 && side == 0 && most > 0 { most } else { self.sectors.max(most) });
        if want != (self.tracks, self.sides, self.sectors) {
            let mut n = Disc::new(want.0, want.1, want.2);
            for t in 0..self.tracks {
                for h in 0..self.sides {
                    for s in 1..=self.sectors.min(want.2) {
                        let (from, to) = (self.offset(t, h, s).unwrap(), n.offset(t, h, s).unwrap());
                        n.data[to..to + SECTOR].copy_from_slice(&self.data[from..from + SECTOR]);
                    }
                }
            }
            (self.data, self.tracks, self.sides, self.sectors) = (n.data, n.tracks, n.sides, n.sectors);
        }
        for s in good {
            self.write(track, side, s.id[2] as usize, &s.data);
        }
        self.changed = true;
    }
}

/// Where a sector's header is, in a track of so many.
fn place(s: usize, count: usize) -> u32 {
    let (first, each) = match count { 0..=9 => (72, 614), 10 => (60, 614), 11 => (12, 566), 12..=20 => (80, 654), _ => (20, 570) };
    (first + s * each) as u32
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn packs() {
        let mut d = Disc::blank(false);
        for (i, b) in d.data.iter_mut().enumerate() {
            *b = if i % 3000 < 1500 { 0xE5 } else { (i * 7 / 5) as u8 };
        }
        let m = d.to_file("x.msa");
        let e = Disc::from_file(&m).unwrap();
        assert!(is_msa(&m) && e.data == d.data && (e.tracks, e.sides, e.sectors) == (80, 2, 9));
    }
    #[test]
    fn shapes() {
        for (n, s) in [(368_640, (80, 1, 9)), (737_280, (80, 2, 9)), (819_200, (80, 2, 10)), (901_120, (80, 2, 11)), (1_474_560, (80, 2, 18)), (409_600, (80, 1, 10)), (839_680, (82, 2, 10)), (755_712, (82, 2, 9))] {
            assert_eq!(shape(&vec![0; n]), Some(s), "{n}");
        }
    }
}
