//! What Atari called things: the chips' registers, the system's variables, and its calls.

/// Registers: a name, an address in the last 32K, and how many bytes.
const REGISTERS: &[(&str, u16, u8)] = &[
    ("MEMCONF", 0x8001, 1), ("VBASEHI", 0x8201, 1), ("VBASEMID", 0x8203, 1), ("VCOUNTHI", 0x8205, 1), ("VCOUNTMID", 0x8207, 1), ("VCOUNTLO", 0x8209, 1), ("SYNCMODE", 0x820A, 1), ("VBASELO", 0x820D, 1), ("LINEWID", 0x820F, 1),
    ("COLOR0", 0x8240, 2), ("COLOR1", 0x8242, 2), ("COLOR2", 0x8244, 2), ("COLOR3", 0x8246, 2), ("COLOR4", 0x8248, 2), ("COLOR5", 0x824A, 2), ("COLOR6", 0x824C, 2), ("COLOR7", 0x824E, 2),
    ("COLOR8", 0x8250, 2), ("COLOR9", 0x8252, 2), ("COLOR10", 0x8254, 2), ("COLOR11", 0x8256, 2), ("COLOR12", 0x8258, 2), ("COLOR13", 0x825A, 2), ("COLOR14", 0x825C, 2), ("COLOR15", 0x825E, 2),
    ("SHIFTMD", 0x8260, 1), ("HSCROLL", 0x8265, 1), ("DISKCTL", 0x8604, 2), ("DMAMODE", 0x8606, 2), ("DMAHIGH", 0x8609, 1), ("DMAMID", 0x860B, 1), ("DMALOW", 0x860D, 1), ("PSGSELECT", 0x8800, 1), ("PSGWRITE", 0x8802, 1),
    ("SNDCTL", 0x8901, 1), ("SNDSTARTHI", 0x8903, 1), ("SNDSTARTMID", 0x8905, 1), ("SNDSTARTLO", 0x8907, 1), ("SNDCOUNTHI", 0x8909, 1), ("SNDCOUNTMID", 0x890B, 1), ("SNDCOUNTLO", 0x890D, 1), ("SNDENDHI", 0x890F, 1), ("SNDENDMID", 0x8911, 1), ("SNDENDLO", 0x8913, 1), ("SNDMODE", 0x8921, 1), ("MWDATA", 0x8922, 2), ("MWMASK", 0x8924, 2),
    ("HALFTONE", 0x8A00, 2), ("SRCXINC", 0x8A20, 2), ("SRCYINC", 0x8A22, 2), ("SRCADDR", 0x8A24, 4), ("ENDMASK1", 0x8A28, 2), ("ENDMASK2", 0x8A2A, 2), ("ENDMASK3", 0x8A2C, 2), ("DSTXINC", 0x8A2E, 2), ("DSTYINC", 0x8A30, 2), ("DSTADDR", 0x8A32, 4), ("XCOUNT", 0x8A36, 2), ("YCOUNT", 0x8A38, 2), ("BLITHOP", 0x8A3A, 1), ("BLITOP", 0x8A3B, 1), ("BLITCTL", 0x8A3C, 1), ("BLITSKEW", 0x8A3D, 1),
    ("MSTESPEED", 0x8E21, 1),
    ("GPIP", 0xFA01, 1), ("AER", 0xFA03, 1), ("DDR", 0xFA05, 1), ("IERA", 0xFA07, 1), ("IERB", 0xFA09, 1), ("IPRA", 0xFA0B, 1), ("IPRB", 0xFA0D, 1), ("ISRA", 0xFA0F, 1), ("ISRB", 0xFA11, 1), ("IMRA", 0xFA13, 1), ("IMRB", 0xFA15, 1), ("VR", 0xFA17, 1),
    ("TACR", 0xFA19, 1), ("TBCR", 0xFA1B, 1), ("TCDCR", 0xFA1D, 1), ("TADR", 0xFA1F, 1), ("TBDR", 0xFA21, 1), ("TCDR", 0xFA23, 1), ("TDDR", 0xFA25, 1), ("SCR", 0xFA27, 1), ("UCR", 0xFA29, 1), ("RSR", 0xFA2B, 1), ("TSR", 0xFA2D, 1), ("UDR", 0xFA2F, 1),
    ("KEYCTL", 0xFC00, 1), ("KEYBD", 0xFC02, 1), ("MIDICTL", 0xFC04, 1), ("MIDI", 0xFC06, 1),
];
/// The system's variables, which stay where they are in every TOS.
const VARIABLES: &[(&str, u16)] = &[
    ("etv_timer", 0x400), ("etv_critic", 0x404), ("etv_term", 0x408), ("memvalid", 0x420), ("memcntlr", 0x424), ("resvalid", 0x426), ("resvector", 0x42A), ("phystop", 0x42E), ("_membot", 0x432), ("_memtop", 0x436), ("memval2", 0x43A), ("flock", 0x43E), ("seekrate", 0x440), ("_timer_ms", 0x442),
    ("_fverify", 0x444), ("_bootdev", 0x446), ("palmode", 0x448), ("defshiftmd", 0x44A), ("sshiftmd", 0x44C), ("_v_bas_ad", 0x44E), ("vblsem", 0x452), ("nvbls", 0x454), ("_vblqueue", 0x456), ("colorptr", 0x45A), ("screenpt", 0x45E), ("_vbclock", 0x462), ("_frclock", 0x466), ("hdv_init", 0x46A),
    ("swv_vec", 0x46E), ("hdv_bpb", 0x472), ("hdv_rw", 0x476), ("hdv_boot", 0x47A), ("hdv_mediach", 0x47E), ("_cmdload", 0x482), ("conterm", 0x484), ("themd", 0x48E), ("savptr", 0x4A2), ("_nflops", 0x4A6), ("con_state", 0x4A8), ("sav_row", 0x4AC), ("sav_context", 0x4AE), ("_bufl", 0x4B2), ("_hz_200", 0x4BA),
    ("the_env", 0x4BE), ("_drvbits", 0x4C2), ("_dskbufp", 0x4C6), ("_autopath", 0x4CA), ("_vbl_list", 0x4CE), ("_dumpflg", 0x4EE), ("_sysbase", 0x4F2), ("_shell_p", 0x4F6), ("end_os", 0x4FA), ("exec_os", 0x4FE), ("_p_cookies", 0x5A0),
];
/// What the registers are, in order: name, address and bytes.
pub fn registers() -> impl Iterator<Item = (&'static str, u32, u8)> {
    REGISTERS.iter().map(|r| (r.0, 0xFFFF_0000 | r.1 as u32, r.2))
}
/// Whatever's at an address in the chips, or the system's own memory.
pub fn hardware(a: u32) -> Option<String> {
    let low = a as u16;
    if a >= 0xFF_8000 && (a >> 24 == 0 || a >> 24 == 0xFF) && a >> 16 & 0xFF == 0xFF {
        return REGISTERS.iter().find(|r| r.1 == low).map(|r| r.0.into());
    }
    (a < 0x600).then(|| VARIABLES.iter().find(|r| r.1 == low).map(|r| r.0.into())).flatten()
}
pub fn address(name: &str) -> Option<u32> {
    REGISTERS.iter().find(|r| r.0.eq_ignore_ascii_case(name)).map(|r| 0xFFFF_0000 | r.1 as u32).or_else(|| VARIABLES.iter().find(|r| r.0.eq_ignore_ascii_case(name)).map(|r| r.1 as u32))
}
/// Every name there is, for searching.
pub fn all() -> impl Iterator<Item = (String, u32)> {
    registers().map(|r| (r.0.to_string(), r.1)).chain(VARIABLES.iter().map(|v| (v.0.to_string(), v.1 as u32)))
}

const GEMDOS: &[(u16, &str)] = &[
    (0, "Pterm0"), (1, "Cconin"), (2, "Cconout"), (3, "Cauxin"), (4, "Cauxout"), (5, "Cprnout"), (6, "Crawio"), (7, "Crawcin"), (8, "Cnecin"), (9, "Cconws"), (10, "Cconrs"), (11, "Cconis"), (14, "Dsetdrv"), (16, "Cconos"), (17, "Cprnos"), (18, "Cauxis"), (19, "Cauxos"), (20, "Maddalt"), (25, "Dgetdrv"), (26, "Fsetdta"), (32, "Super"),
    (42, "Tgetdate"), (43, "Tsetdate"), (44, "Tgettime"), (45, "Tsettime"), (47, "Fgetdta"), (48, "Sversion"), (49, "Ptermres"), (54, "Dfree"), (57, "Dcreate"), (58, "Ddelete"), (59, "Dsetpath"), (60, "Fcreate"), (61, "Fopen"), (62, "Fclose"), (63, "Fread"), (64, "Fwrite"), (65, "Fdelete"), (66, "Fseek"), (67, "Fattrib"), (68, "Mxalloc"), (69, "Fdup"), (70, "Fforce"),
    (71, "Dgetpath"), (72, "Malloc"), (73, "Mfree"), (74, "Mshrink"), (75, "Pexec"), (76, "Pterm"), (78, "Fsfirst"), (79, "Fsnext"), (86, "Frename"), (87, "Fdatime"),
];
const BIOS: [&str; 12] = ["Getmpb", "Bconstat", "Bconin", "Bconout", "Rwabs", "Setexc", "Tickcal", "Getbpb", "Bcostat", "Mediach", "Drvmap", "Kbshift"];
const XBIOS: [&str; 40] = [
    "Initmous", "Ssbrk", "Physbase", "Logbase", "Getrez", "Setscreen", "Setpalette", "Setcolor", "Floprd", "Flopwr", "Flopfmt", "Used-by-BIOS", "Midiws", "Mfpint", "Iorec", "Rsconf", "Keytbl", "Random", "Protobt", "Flopver", "Scrdmp", "Cursconf", "Settime", "Gettime", "Bioskeys", "Ikbdws", "Jdisint", "Jenabint", "Giaccess", "Offgibit",
    "Ongibit", "Xbtimer", "Dosound", "Setprt", "Kbdvbase", "Kbrate", "Prtblk", "Vsync", "Supexec", "Puntaes",
];
/// The call a trap makes, with its number: 1, 13 and 14 are GEMDOS, the BIOS and the XBIOS.
pub fn call(trap: u8, n: u16) -> Option<String> {
    let (name, of) = match trap {
        1 => (GEMDOS.iter().find(|g| g.0 == n).map(|g| g.1), "GEMDOS"),
        13 => (BIOS.get(n as usize).copied(), "BIOS"),
        14 => (if n == 64 { Some("Blitmode") } else { XBIOS.get(n as usize).copied() }, "XBIOS"),
        _ => return None,
    };
    Some(name.map_or(format!("{of} {n}"), |c| format!("{c} ({of} {n})")))
}

const VECTORS: [&str; 48] = [
    "reset (stack)", "reset", "bus error", "address error", "illegal instruction", "division by zero", "CHK", "TRAPV", "privilege violation", "trace", "line A", "line F", "", "coprocessor protocol", "format error", "uninitialised interrupt",
    "", "", "", "", "", "", "", "", "spurious interrupt", "level 1 interrupt", "the horizontal blank", "level 3 interrupt", "the vertical blank", "level 5 interrupt", "level 6 interrupt", "level 7 interrupt",
    "TRAP #0", "TRAP #1 (GEMDOS)", "TRAP #2 (GEM)", "TRAP #3", "TRAP #4", "TRAP #5", "TRAP #6", "TRAP #7", "TRAP #8", "TRAP #9", "TRAP #10", "TRAP #11", "TRAP #12", "TRAP #13 (BIOS)", "TRAP #14 (XBIOS)", "TRAP #15",
];
/// The MFP's sixteen, from vector 64 as TOS has them.
pub const MFP: [&str; 16] = ["printer", "carrier detect", "clear to send", "blitter", "timer D", "timer C", "keyboard and MIDI", "disc", "timer B", "send error", "sent", "receive error", "received", "timer A", "ring", "monitor"];
pub fn vector(n: u8) -> String {
    match VECTORS.get(n as usize) {
        Some(v) if !v.is_empty() => (*v).into(),
        _ if (64..80).contains(&n) => format!("the MFP’s {} interrupt", MFP[n as usize - 64]),
        _ => format!("exception {n}"),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn right_places() {
        for (n, a) in [("COLOR15", 0xFFFF825E), ("SHIFTMD", 0xFFFF8260), ("TBDR", 0xFFFFFA21), ("_hz_200", 0x4BA), ("KEYBD", 0xFFFFFC02)] {
            assert_eq!(address(n), Some(a), "{n}");
            assert_eq!(hardware(a).as_deref(), Some(n));
            assert_eq!(hardware(a & 0xFF_FFFF).as_deref(), Some(n));
        }
        for (t, n, c) in [(1, 9, "Cconws (GEMDOS 9)"), (14, 38, "Supexec (XBIOS 38)"), (14, 37, "Vsync (XBIOS 37)"), (13, 11, "Kbshift (BIOS 11)")] {
            assert_eq!(call(t, n).as_deref(), Some(c));
        }
    }
}
