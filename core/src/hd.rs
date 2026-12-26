//! Hard discs: images that change in memory, and get written to their files
//! when it suits. What a file held when it was opened is remembered, so the
//! machine can be taken back in time and its discs with it.

use std::collections::HashMap;
use std::fs::File;
use std::sync::{Arc, Mutex};

pub type Block = Arc<[u8]>;

#[cfg(unix)]
fn read_at(f: &File, out: &mut [u8], at: u64) -> std::io::Result<()> {
    std::os::unix::fs::FileExt::read_exact_at(f, out, at)
}
#[cfg(unix)]
fn write_at(f: &File, b: &[u8], at: u64) -> std::io::Result<()> {
    std::os::unix::fs::FileExt::write_all_at(f, b, at)
}
// (In a browser, which hasn't got those.)
#[cfg(not(unix))]
fn read_at(mut f: &File, out: &mut [u8], at: u64) -> std::io::Result<()> {
    use std::io::{Read, Seek, SeekFrom};
    f.seek(SeekFrom::Start(at))?;
    f.read_exact(out)
}
#[cfg(not(unix))]
fn write_at(mut f: &File, b: &[u8], at: u64) -> std::io::Result<()> {
    use std::io::{Seek, SeekFrom, Write};
    f.seek(SeekFrom::Start(at))?;
    f.write_all(b)
}

enum Source {
    Memory(Vec<u8>),
    File(File),
}

/// The file, and what's been done to it since.
struct Shared {
    source: Source,
    /// What was there to begin with, of blocks that have been written.
    originals: HashMap<u64, Block>,
    /// What's there now.
    written: HashMap<u64, Block>,
}

#[derive(Clone)]
pub struct HardDisc {
    pub name: String,
    pub path: Option<String>,
    pub read_only: bool,
    blocks: u64,
    /// Blocks before the image's own: a made-up partition table, for images that are only a partition.
    front: Arc<Vec<u8>>,
    pub changes: Arc<HashMap<u64, Block>>,
    shared: Arc<Mutex<Shared>>,
    pub reads: u64,
    pub writes: u64,
}

impl HardDisc {
    pub fn open(path: &str) -> Result<HardDisc, String> {
        let options = std::fs::OpenOptions::new().read(true).write(true).open(path);
        let (file, read_only) = match options {
            Ok(f) => (f, false),
            Err(_) => (File::open(path).map_err(|e| format!("“{path}” can’t be opened: {e}."))?, true),
        };
        let length = file.metadata().map_err(|e| e.to_string())?.len();
        let name = path.rsplit('/').next().unwrap_or(path).to_string();
        let mut d = HardDisc::with(Source::File(file), length, name)?;
        d.path = Some(path.into());
        d.read_only = read_only;
        Ok(d)
    }
    pub fn from_bytes(data: Vec<u8>, name: &str) -> Result<HardDisc, String> {
        let n = data.len() as u64;
        HardDisc::with(Source::Memory(data), n, name.into())
    }
    fn with(source: Source, length: u64, name: String) -> Result<HardDisc, String> {
        if length < 64 * 1024 {
            return Err("That’s too small to be a hard disc image.".into());
        }
        let mut d = HardDisc {
            name, path: None, read_only: false, blocks: length / 512, front: Arc::new(vec![]), changes: Arc::default(), shared: Arc::new(Mutex::new(Shared { source, originals: HashMap::new(), written: HashMap::new() })), reads: 0, writes: 0,
        };
        // Is it only a partition, without a table?
        let mut b = [0; 512];
        d.read(0, &mut b);
        if crate::fs::is_volume(&b) && crate::fs::places(&d, d.blocks).is_empty() {
            let front = crate::fs::table(d.blocks, &[]);
            d.blocks += front.len() as u64 / 512;
            d.front = Arc::new(front);
        }
        Ok(d)
    }

    pub fn blocks(&self) -> u64 {
        self.blocks
    }
    pub fn read(&self, n: u64, out: &mut [u8]) {
        if let Some(b) = self.changes.get(&n) {
            out.copy_from_slice(b);
            return;
        }
        self.original(n, out);
    }
    fn original(&self, n: u64, out: &mut [u8]) {
        let front = self.front.len() as u64 / 512;
        if n < front {
            out.copy_from_slice(&self.front[n as usize * 512..][..512]);
            return;
        }
        let n = n - front;
        let s = self.shared.lock().unwrap();
        if let Some(b) = s.originals.get(&n) {
            out.copy_from_slice(b);
            return;
        }
        s.fetch(n, out);
    }
    pub fn write(&mut self, n: u64, data: &[u8]) {
        if n < self.blocks && !self.read_only {
            Arc::make_mut(&mut self.changes).insert(n, data.into());
            self.writes += 1;
        }
    }
    /// Whether there's anything the file hasn't got.
    pub fn unsaved(&self) -> bool {
        let s = self.shared.lock().unwrap();
        let front = self.front.len() as u64 / 512;
        self.changes.iter().any(|(n, b)| *n >= front && s.written.get(&(n - front)).is_none_or(|w| !Arc::ptr_eq(w, b) && w != b)) || s.written.len() > self.changes.len()
    }
    /// Makes the file what the disc is now.
    pub fn save(&self) -> Result<usize, String> {
        let mut s = self.shared.lock().unwrap();
        let front = self.front.len() as u64 / 512;
        let mut todo: Vec<(u64, Block)> = vec![];
        for (n, b) in self.changes.iter() {
            let Some(n) = n.checked_sub(front) else { continue };
            if s.written.get(&n).is_none_or(|w| w != b) {
                todo.push((n, b.clone()));
            }
        }
        // And whatever's been undone by going back in time.
        for n in s.written.keys() {
            if !self.changes.contains_key(&(n + front)) && s.written[n] != s.originals[n] {
                todo.push((*n, s.originals[n].clone()));
            }
        }
        todo.sort_by_key(|t| t.0);
        for (n, b) in &todo {
            if !s.originals.contains_key(n) {
                let mut was = [0; 512];
                s.fetch(*n, &mut was);
                s.originals.insert(*n, was.as_slice().into());
            }
            if let Source::File(f) = &s.source {
                write_at(f, b, n * 512).map_err(|e| format!("“{}” couldn’t be written to: {e}.", self.name))?;
            }
            s.written.insert(*n, b.clone());
        }
        if let (Source::File(f), false) = (&s.source, todo.is_empty()) {
            let _ = f.sync_data();
        }
        Ok(todo.len())
    }
    /// The whole image as it is.
    pub fn image(&self) -> Vec<u8> {
        let front = self.front.len() as u64 / 512;
        let mut out = vec![0; ((self.blocks - front) * 512) as usize];
        for (i, b) in out.chunks_mut(512).enumerate() {
            self.read(i as u64 + front, b);
        }
        out
    }
}
impl Shared {
    fn fetch(&self, n: u64, out: &mut [u8]) {
        out.fill(0);
        match &self.source {
            Source::Memory(m) => {
                let at = n as usize * 512;
                if let Some(b) = m.get(at..at + 512) {
                    out.copy_from_slice(b);
                }
            }
            Source::File(f) => {
                let _ = read_at(f, out, n * 512);
            }
        }
    }
}
