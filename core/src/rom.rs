//! Knowing one TOS from another. They say what they are in their first 48 bytes.

#[derive(Clone, Debug, Default, PartialEq)]
pub struct Info {
    pub name: String,
    pub version: u16,
    /// Day, month and year.
    pub date: String,
    /// Where it's from: `UK`, `US` and so on.
    pub country: &'static str,
    /// Models it's for, the best first.
    pub models: Vec<&'static str>,
    pub crc: u32,
    /// It's the one that's given away with MacST.
    pub emutos: bool,
    /// It's as big as it should be.
    pub sound: bool,
    pub size: usize,
}

const COUNTRIES: [&str; 17] = ["US", "Germany", "France", "UK", "Spain", "Italy", "Sweden", "Switzerland (French)", "Switzerland (German)", "Turkey", "Finland", "Norway", "Denmark", "Saudi Arabia", "Holland", "Czech Republic", "Hungary"];

fn word(b: &[u8], i: usize) -> u16 {
    b.get(i..i + 2).map_or(0, |w| u16::from_be_bytes([w[0], w[1]]))
}
fn long(b: &[u8], i: usize) -> u32 {
    (word(b, i) as u32) << 16 | word(b, i + 2) as u32
}
/// Whether it starts as they all do: a branch over a header that says where it goes.
fn is_tos(b: &[u8]) -> bool {
    b.len() > 48 && b[0] == 0x60 && matches!(long(b, 8), 0xFC_0000 | 0xE0_0000 | 0xE4_0000) && (1..5).contains(&(word(b, 2) >> 8))
}
/// Where it goes.
pub fn address(b: &[u8]) -> u32 {
    if is_tos(b) { long(b, 8) } else if b.len() <= 192 << 10 { 0xFC_0000 } else { 0xE0_0000 }
}

/// Puts right what isn't a plain image: swapped bytes, and what's too long.
pub fn unwrap(b: &[u8]) -> Result<Vec<u8>, String> {
    let mut v = b.to_vec();
    if !is_tos(&v) {
        // (Copied for an EPROM programmer.)
        let s: Vec<u8> = v.chunks_exact(2).flat_map(|c| [c[1], c[0]]).collect();
        if is_tos(&s) {
            v = s;
        }
    }
    // One for FC0000 is 192K, whatever comes after it in the file.
    if is_tos(&v) && address(&v) == 0xFC_0000 && v.len() > 192 << 10 {
        v.truncate(192 << 10);
    }
    if ![192 << 10, 256 << 10, 512 << 10].contains(&v.len()) {
        return Err(format!("A TOS ROM is 192K, 256K or 512K: this is {} bytes.", v.len()));
    }
    Ok(v)
}

/// Whether it's one that a machine here can start with.
pub fn is_known(i: &Info) -> bool {
    !i.models.is_empty()
}

pub fn identify(b: &[u8]) -> Info {
    let mut c = flate2::Crc::new();
    c.update(b);
    let mut i = Info { crc: c.sum(), size: b.len(), ..Default::default() };
    if !is_tos(b) {
        i.name = format!("Unknown ROM ({:08X})", i.crc);
        return i;
    }
    i.version = word(b, 2);
    let d = long(b, 0x18);
    i.date = format!("{:02x}.{:02x}.{:04x}", d >> 16 & 0xFF, d >> 24, d & 0xFFFF);
    let conf = word(b, 0x1C);
    i.country = if conf >> 1 == 127 { "all countries" } else { COUNTRIES.get(conf as usize >> 1).copied().unwrap_or("somewhere") };
    let low = address(b) == 0xFC_0000;
    i.sound = b.len() == if low { 192 << 10 } else if i.version >> 8 >= 3 { 512 << 10 } else { b.len() };
    i.emutos = b.windows(6).any(|w| w == b"EmuTOS");
    let st = ["520stfm", "1040stfm", "520st", "megast"];
    let ste = ["1040ste", "520ste"];
    if i.emutos {
        i.name = format!("EmuTOS {}K ({})", b.len() >> 10, i.country);
        i.models = if low { st.to_vec() } else { [&ste[..], &["megaste"], &st].concat() };
        i.sound = true;
        return i;
    }
    i.name = format!("TOS {:x}.{:02x} ({})", i.version >> 8, i.version & 0xFF, i.country);
    i.models = match i.version {
        0x100 => vec!["520st", "520stfm", "1040stfm"],
        0x102 | 0x104 => st.to_vec(),
        0x106 | 0x162 => ste.to_vec(),
        0x205 => vec!["megaste", "1040ste", "520ste"],
        0x206..=0x2FF => [&["megaste", "1040ste", "520ste", "megast"][..], &st[..3]].concat(),
        // (The TT's and the Falcon's.)
        _ => vec![],
    };
    i
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn knows_them() {
        let mut b = vec![0u8; 192 << 10];
        b[..12].copy_from_slice(&[0x60, 0x2E, 1, 4, 0, 0xFC, 0, 0x30, 0, 0xFC, 0, 0]);
        b[0x18..0x1E].copy_from_slice(&[4, 6, 0x19, 0x89, 0, 7]);
        let i = identify(&b);
        assert_eq!((i.name.as_str(), i.date.as_str(), i.sound, address(&b)), ("TOS 1.04 (UK)", "06.04.1989", true, 0xFC_0000));
        let s: Vec<u8> = b.chunks(2).flat_map(|c| [c[1], c[0]]).collect();
        assert_eq!(unwrap(&s).unwrap(), b);
        b.resize(256 << 10, 0xFF);
        assert_eq!(unwrap(&b).unwrap().len(), 192 << 10);
    }
}
