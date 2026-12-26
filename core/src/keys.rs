//! The keyboard's keys: their codes, their names, and what types what.

pub const SHIFT: u8 = 0x2A;

/// Names agents and the app use. Characters are where they are in Britain and America.
pub const KEYS: [(&str, u8); 95] = [
    ("ESC", 0x01), ("1", 0x02), ("2", 0x03), ("3", 0x04), ("4", 0x05), ("5", 0x06), ("6", 0x07), ("7", 0x08), ("8", 0x09), ("9", 0x0A), ("0", 0x0B), ("-", 0x0C), ("=", 0x0D), ("BACKSPACE", 0x0E),
    ("TAB", 0x0F), ("Q", 0x10), ("W", 0x11), ("E", 0x12), ("R", 0x13), ("T", 0x14), ("Y", 0x15), ("U", 0x16), ("I", 0x17), ("O", 0x18), ("P", 0x19), ("[", 0x1A), ("]", 0x1B), ("RETURN", 0x1C),
    ("CTRL", 0x1D), ("A", 0x1E), ("S", 0x1F), ("D", 0x20), ("F", 0x21), ("G", 0x22), ("H", 0x23), ("J", 0x24), ("K", 0x25), ("L", 0x26), (";", 0x27), ("'", 0x28), ("`", 0x29),
    ("LSHIFT", 0x2A), ("HASH", 0x2B), ("Z", 0x2C), ("X", 0x2D), ("C", 0x2E), ("V", 0x2F), ("B", 0x30), ("N", 0x31), ("M", 0x32), (",", 0x33), (".", 0x34), ("/", 0x35), ("RSHIFT", 0x36),
    ("ALT", 0x38), ("SPACE", 0x39), ("CAPSLOCK", 0x3A), ("F1", 0x3B), ("F2", 0x3C), ("F3", 0x3D), ("F4", 0x3E), ("F5", 0x3F), ("F6", 0x40), ("F7", 0x41), ("F8", 0x42), ("F9", 0x43), ("F10", 0x44),
    ("HOME", 0x47), ("UP", 0x48), ("NUM-", 0x4A), ("LEFT", 0x4B), ("RIGHT", 0x4D), ("NUM+", 0x4E), ("DOWN", 0x50), ("INSERT", 0x52), ("DEL", 0x53), ("LESS", 0x60), ("UNDO", 0x61), ("HELP", 0x62),
    ("NUM(", 0x63), ("NUM)", 0x64), ("NUM/", 0x65), ("NUM*", 0x66), ("NUM7", 0x67), ("NUM8", 0x68), ("NUM9", 0x69), ("NUM4", 0x6A), ("NUM5", 0x6B), ("NUM6", 0x6C), ("NUM1", 0x6D), ("NUM2", 0x6E), ("NUM3", 0x6F), ("NUM0", 0x70), ("NUM.", 0x71), ("ENTER", 0x72),
];

pub fn named(n: &str) -> Option<u8> {
    let n = n.to_uppercase();
    let n = match n.as_str() {
        "SHIFT" => "LSHIFT",
        "ALTERNATE" | "LALT" | "RALT" => "ALT",
        "CONTROL" => "CTRL",
        "ESCAPE" => "ESC",
        "DELETE" => "DEL",
        "CLR" | "CLRHOME" => "HOME",
        "#" | "\\" => "HASH",
        " " => "SPACE",
        "\n" => "RETURN",
        n => n,
    };
    KEYS.iter().find(|k| k.0 == n).map(|k| k.1)
}

/// The key that types a character, and whether with shift. What's where depends on whose machine it is.
pub fn for_character(c: char, british: bool) -> Option<(u8, bool)> {
    if c.is_ascii_alphabetic() {
        return named(&c.to_string()).map(|k| (k, c.is_ascii_uppercase()));
    }
    let (shifted, on) = if british { ("!\"£$%^&*()_+{}:@<>?~", "1234567890-=[];',./#") } else { ("!@#$%^&*()_+{}:\"<>?~|", "1234567890-=[];',./`#") };
    if let Some(i) = shifted.chars().position(|s| s == c) {
        return named(&on.chars().nth(i)?.to_string()).map(|k| (k, true));
    }
    match c {
        '\r' => Some((0x1C, false)),
        '\t' => Some((0x0F, false)),
        '\u{1B}' => Some((0x01, false)),
        '\u{8}' => Some((0x0E, false)),
        '\\' if british => Some((0x60, false)),
        '|' if british => Some((0x60, true)),
        '#' if !british => Some((0x04, true)),
        _ => named(&c.to_string()).map(|k| (k, false)),
    }
}

#[cfg(test)]
mod tests {
    #[test]
    fn types() {
        for british in [true, false] {
            for c in ' '..='~' {
                assert!(super::for_character(c, british).is_some(), "{c}");
            }
        }
        assert_eq!(super::for_character('"', true), Some((3, true)));
        assert_eq!(super::for_character('"', false), Some((0x28, true)));
        assert_eq!(super::for_character('a', true), Some((0x1E, false)));
    }
}
