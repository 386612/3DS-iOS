//! The title's DLC: the data packs a game opens by content index (RomFS
//! archives), kept as decrypted CIAs beside the game's data.
//!
//! The app discovers them itself and hands their paths to
//! [`zk_set_dlc_paths`](crate::zk_set_dlc_paths); the next
//! [`zk_create`](crate::zk_create) or [`zk_create_presented`](crate::presenter) then
//! checks every file against the base game before the loader sees it:
//!
//! * the file must be a decrypted DLC CIA (the title id's high half is
//!   `0004008C`); an encrypted one, a base game or an update CIA is refused,
//!   because those carry executable code and DLC is data-only (AOT-only is
//!   unchanged: DLC bytes are only ever read through its RomFS, never run);
//! * the DLC title id's **low 32 bits** must equal the base game's (the same
//!   rule the loader's `same_game` uses for an update or DLC, since a game,
//!   its update and its DLC differ only in the title id's high half);
//! * every content the TMD lists that the file holds must have a readable,
//!   decrypted RomFS; a file that holds none of its contents (an interrupted
//!   download) is refused.
//!
//! A refused file never fails the load: the base game runs without it, the
//! reason goes to stderr and [`zk_dlc_status`](crate::zk_dlc_status) reports it,
//! so the app can show which files were left out and why.
//!
//! The runtime never discovers DLC by itself (it has no app data directory
//! contract of its own): the app owns the folder layout, exactly as it does for
//! the update CIA.

use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::Mutex;

use zakuro_core::System;
use zakuro_fs::{Content, Dlc, FsError, NcchHeader, RomFs};

/// The DLC paths the app offered for the next load, in the order it gave them.
///
/// Process-wide like the update path and the renderer switches: set it before
/// `zk_create`/`zk_create_presented` and the load reads it. It stays set for
/// later loads until [`store_paths`] replaces it (an empty list clears it).
static DLC_PATHS: Mutex<Vec<PathBuf>> = Mutex::new(Vec::new());

/// The most DLC files one title may attach. A title's DLC is one or a few
/// CIAs; the cap keeps a broken caller from asking the runtime to open an
/// unbounded number of files (each content is a mapped archive).
pub(crate) const MAX_DLC_FILES: usize = 64;

/// Replaces the paths the next load attaches, or clears them with an empty
/// list. Called by `zk_set_dlc_paths` after it has validated the arguments.
pub(crate) fn store_paths(paths: Vec<PathBuf>) {
    match DLC_PATHS.lock() {
        Ok(mut slot) => *slot = paths,
        Err(poisoned) => *poisoned.into_inner() = paths,
    }
}

/// The paths the next load should check, in the order they were given.
pub(crate) fn pending_paths() -> Vec<PathBuf> {
    match DLC_PATHS.lock() {
        Ok(slot) => slot.clone(),
        Err(poisoned) => poisoned.into_inner().clone(),
    }
}

/// What the preflight made of the paths: the files the loader may attach, one
/// line per file left out, and one per accepted file worth a note.
#[derive(Default)]
pub(crate) struct Preflight {
    /// The base game's program id, when its headers could be read.
    pub(crate) base_program_id: Option<u64>,
    /// The files to hand the loader, duplicates and refusals removed.
    pub(crate) accepted: Vec<PathBuf>,
    /// One line per file that will not be attached: the path and the reason.
    pub(crate) rejected: Vec<String>,
    /// One line per accepted file that is incomplete or was listed twice.
    pub(crate) noted: Vec<String>,
}

/// Checks every offered DLC file against the base game before the loader reads
/// it, so only files that are the game's own, decrypted and readable reach
/// `Config.dlc`.
pub(crate) fn preflight(rom: &Path, paths: &[PathBuf]) -> Preflight {
    let mut result = Preflight::default();
    let base_program_id = match zakuro_fs::rom_program_id(rom) {
        Ok(program_id) => program_id,
        Err(error) => {
            result.rejected.push(format!(
                "the base game's title id can not be read ({error}), so no DLC is attached"
            ));
            return result;
        }
    };
    result.base_program_id = Some(base_program_id);

    // Canonical paths of the files already taken, and the DLC titles they carry
    // (a file listing the same title twice would shadow the first one).
    let mut seen_paths: Vec<PathBuf> = Vec::new();
    let mut seen_titles: Vec<u64> = Vec::new();
    for path in paths {
        let canonical = std::fs::canonicalize(path).unwrap_or_else(|_| path.clone());
        if seen_paths.iter().any(|seen| *seen == canonical) {
            result.noted.push(format!(
                "{}: the same file is listed more than once, it is attached once",
                path.display()
            ));
            continue;
        }
        seen_paths.push(canonical);
        match check_file(base_program_id, path) {
            Ok(check) => {
                if seen_titles.contains(&check.title_id) {
                    result.rejected.push(format!(
                        "{}: the DLC {:016X} is already attached from an earlier file; one file per DLC title is attached",
                        path.display(),
                        check.title_id
                    ));
                    continue;
                }
                seen_titles.push(check.title_id);
                result.accepted.push(path.clone());
                result.noted.extend(check.notes(path));
            }
            Err(reason) => result.rejected.push(format!("{}: {reason}", path.display())),
        }
    }
    result
}

/// What one DLC file offers once checked: its title, version and content
/// indexes, the indexes it holds and the ones its TMD lists but the file leaves
/// out.
struct DlcCheck {
    title_id: u64,
    version: u16,
    contents: usize,
    held: Vec<u16>,
    missing: Vec<u16>,
}

impl DlcCheck {
    /// One line per accepted file the app might want to know more about.
    fn notes(&self, path: &Path) -> Vec<String> {
        let mut notes = Vec::new();
        if !self.missing.is_empty() {
            notes.push(format!(
                "{}: DLC {:016X} v{} holds {} of its {} contents; missing indexes {:?} (the game may ask for them)",
                path.display(),
                self.title_id,
                zakuro_fs::version_name(self.version),
                self.held.len(),
                self.contents,
                self.missing,
            ));
        }
        notes
    }
}

/// Checks one DLC file against the base game: a decrypted DLC CIA of the same
/// game whose held contents all have a readable RomFS.
fn check_file(base_program_id: u64, path: &Path) -> Result<DlcCheck, String> {
    if !path.exists() {
        return Err("the file does not exist".to_owned());
    }
    if !path.is_file() {
        return Err("it is not a regular file".to_owned());
    }
    // `Dlc::load` refuses encrypted contents (a TMD content flag), anything that
    // is not a DLC title, and damaged archives; it is the loader's own reader.
    let dlc = Dlc::load(path).map_err(refusal)?;
    if !zakuro_core::loader::same_game(dlc.title_id, base_program_id) {
        return Err(format!(
            "it is DLC for title {:016X} (low half {:08X}), not for this game {:016X} (low half {:08X})",
            dlc.title_id,
            dlc.title_id & 0xFFFF_FFFF,
            base_program_id,
            base_program_id & 0xFFFF_FFFF,
        ));
    }
    if dlc.contents.is_empty() {
        return Err("its TMD lists no contents, so there is nothing to attach".to_owned());
    }
    let mut held = Vec::new();
    let mut missing = Vec::new();
    let mut unreadable = Vec::new();
    for content in &dlc.contents {
        if content.offset.is_none() {
            missing.push(content.index);
            continue;
        }
        held.push(content.index);
        if let Err(reason) = check_content(&dlc, content) {
            unreadable.push(format!("content {} {reason}", content.index));
        }
    }
    if held.is_empty() {
        return Err(format!(
            "it holds none of the {} contents its TMD lists (an incomplete download?)",
            dlc.contents.len()
        ));
    }
    if !unreadable.is_empty() {
        return Err(format!(
            "{}/{} of the contents it holds can not be read: {}",
            unreadable.len(),
            held.len(),
            unreadable.join("; "),
        ));
    }
    Ok(DlcCheck {
        title_id: dlc.title_id,
        version: dlc.version,
        contents: dlc.contents.len(),
        held,
        missing,
    })
}

/// Turns a reader error into a reason for the app, naming the cases the data
/// contract cares about: encrypted files and base/update CIAs offered as DLC.
fn refusal(error: FsError) -> String {
    match error {
        FsError::EncryptedCia => {
            "the .cia is encrypted, DLC must be a decrypted CIA".to_owned()
        }
        FsError::Encrypted(method) => format!(
            "a content is still encrypted (crypto method 0x{method:02X}), DLC must be a decrypted CIA"
        ),
        FsError::BadCia(reason) => match reason {
            "it is not DLC" => {
                "it is a base game or update CIA (executable code), not DLC; DLC is data-only"
                    .to_owned()
            }
            "DLC comes as a CIA" => "it is not a .cia file".to_owned(),
            other => format!("it is not a DLC CIA ({other})"),
        },
        other => format!("it can not be read as DLC ({other})"),
    }
}

/// Checks one content's NCCH has a readable, decrypted RomFS and no executable
/// code (DLC contents are data archives, not programs).
///
/// The file's first window is mapped by the reader, but a DLC may be bigger
/// than that on a streamed ROM; `RomImage::read_at` reads the headers through
/// the file, so a large DLC is not refused for being past the mapped window.
fn check_content(dlc: &Dlc, content: &Content) -> Result<(), String> {
    let offset = content
        .offset
        .ok_or_else(|| "has no data in the file".to_owned())?;
    let image = dlc.image();
    let header = image
        .read_at(offset, NcchHeader::SIZE)
        .map_err(|error| format!("starts past the end of the file ({error})"))?;
    let ncch = NcchHeader::parse(&header)
        .map_err(|error| format!("is not an NCCH archive ({error})"))?;
    if ncch.is_executable() {
        return Err(
            "carries executable code (an executable NCCH); DLC must be data-only".to_owned(),
        );
    }
    if !ncch.has_romfs() {
        return Err("has no RomFS".to_owned());
    }
    if !ncch.is_decrypted() && ncch.crypto_method() != 0 {
        return Err(format!(
            "is still encrypted (crypto method 0x{:02X}), decrypt it first",
            ncch.crypto_method()
        ));
    }
    // A file small enough for the mapped window parses whole here; otherwise
    // the RomFS headers are checked through the reader.
    if dlc.romfs(content.index).is_some() {
        return Ok(());
    }
    let ivfc = image
        .read_at(offset + ncch.romfs_offset, 0x1000)
        .map_err(|error| format!("its RomFS header can not be read ({error})"))?;
    let level3 = RomFs::level3_offset(&ivfc)
        .map_err(|error| format!("its RomFS header is malformed ({error})"))?;
    let level3_header = image
        .read_at(offset + ncch.romfs_offset + level3, 0x28)
        .map_err(|error| format!("its RomFS level 3 header can not be read ({error})"))?;
    if level3_header.len() < 0x28
        || u32::from_le_bytes([level3_header[0], level3_header[1], level3_header[2], level3_header[3]])
            != 0x28
    {
        return Err("its RomFS level 3 header is malformed".to_owned());
    }
    Ok(())
}

/// The report [`zk_dlc_status`](crate::zk_dlc_status) returns for a loaded
/// system: what attached and what was left out, in one line.
pub(crate) fn report(system: &System, rejected: &[String], noted: &[String]) -> String {
    let mut text = if system.dlc.is_empty() {
        "no DLC attached".to_owned()
    } else {
        let mut text = format!("{} DLC attached", system.dlc.len());
        for dlc in &system.dlc {
            let held: Vec<String> = dlc
                .contents
                .iter()
                .filter(|content| content.offset.is_some())
                .map(|content| content.index.to_string())
                .collect();
            text.push_str(&format!(
                "; {:016X} v{} from {} ({} of {} contents, indexes [{}])",
                dlc.title_id,
                zakuro_fs::version_name(dlc.version),
                dlc.image().path().display(),
                held.len(),
                dlc.contents.len(),
                held.join(","),
            ));
        }
        text
    };
    if !rejected.is_empty() {
        text.push_str("; left out: ");
        text.push_str(&rejected.join("; "));
    }
    if !noted.is_empty() {
        text.push_str("; note: ");
        text.push_str(&noted.join("; "));
    }
    text
}

/// The reports of the systems `zk_create` made, by handle, so
/// `zk_dlc_status` answers for the load that made the handle even after the
/// pending paths changed. The map is keyed by the Box the handle points at and
/// an entry is dropped by `zk_destroy`.
static REPORTS: Mutex<Option<HashMap<usize, String>>> = Mutex::new(None);

/// Records `report` for the system at `handle`.
pub(crate) fn remember_report(handle: usize, report: String) {
    let mut slot = match REPORTS.lock() {
        Ok(slot) => slot,
        Err(poisoned) => poisoned.into_inner(),
    };
    slot.get_or_insert_with(HashMap::new).insert(handle, report);
}

/// The report recorded for the system at `handle`, if the load made one (a
/// load with no DLC paths set records none).
pub(crate) fn report_for(handle: usize) -> Option<String> {
    let slot = match REPORTS.lock() {
        Ok(slot) => slot,
        Err(poisoned) => poisoned.into_inner(),
    };
    slot.as_ref().and_then(|reports| reports.get(&handle).cloned())
}

/// Serializes the tests that touch the process-wide pending paths, the report
/// map or a loaded system, which the parallel test harness would otherwise
/// interleave (the real app has one serial runtime queue instead).
#[cfg(test)]
pub(crate) static TEST_LOCK: Mutex<()> = Mutex::new(());

/// Takes [`TEST_LOCK`] for a test that touches process-wide DLC state.
#[cfg(test)]
pub(crate) fn test_lock() -> std::sync::MutexGuard<'static, ()> {
    TEST_LOCK
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
}

/// Forgets the report of the system at `handle`; `zk_destroy` calls this so a
/// freed handle can not answer for a later system.
pub(crate) fn forget_report(handle: usize) {
    let mut slot = match REPORTS.lock() {
        Ok(slot) => slot,
        Err(poisoned) => poisoned.into_inner(),
    };
    if let Some(reports) = slot.as_mut() {
        reports.remove(&handle);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use zakuro_fs::testing::{cia, ncch, write};

    /// the fixture game's title id, no real game has it
    const GAME: u64 = 0x0004_0000_0FF3_DE01;
    const DLC: u64 = 0x0004_008C_0FF3_DE01;

    /// the offsets in the testing crate's CIA layout that make a file's TMD
    /// describe an encrypted content, for the "encrypted file" test
    fn make_content_encrypted(mut data: Vec<u8>) -> Vec<u8> {
        // the TMD starts on the 0x40 boundary after the 0x2020 header (0x2040),
        // its body after the 0x140 signature, and its content records after 64
        // content info records (0xC4 + 64 * 0x24); record + 0x06 holds the
        // content's type flags
        let record = 0x2040 + 0x140 + 0xC4 + 64 * 0x24;
        data[record + 0x06..record + 0x08].copy_from_slice(&1u16.to_be_bytes());
        data
    }

    /// a valid decrypted DLC CIA of the fixture game, holding one content with a RomFS
    fn dlc_cia(indexes: &[(u16, Option<Vec<u8>>)]) -> Vec<u8> {
        let contents: Vec<(u16, Option<&[u8]>)> = indexes
            .iter()
            .map(|(index, data)| (*index, data.as_deref()))
            .collect();
        cia(DLC, 0x0410, &contents)
    }

    /// a synthetic base game ROM (a decrypted CXI) of the fixture title; the
    /// name is unique per call so the parallel test threads do not share (and
    /// delete) one file
    fn base_rom() -> PathBuf {
        static NEXT: std::sync::atomic::AtomicU32 = std::sync::atomic::AtomicU32::new(0);
        let n = NEXT.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
        write("dlc", &format!("game-{n}.cxi"), &ncch(GAME, Some(&[1; 8]), &[]))
    }

    /// an accepted decrypted DLC attaches and reports its title/version/indexes
    #[test]
    fn a_decrypted_dlc_of_the_game_is_accepted() {
        let rom = base_rom();
        let content = ncch(DLC, None, &[("d.bin", b"y")]);
        let path = write("dlc", "dlc.cia", &dlc_cia(&[(0, Some(content))]));
        let report = preflight(&rom, &[path.clone()]);
        assert_eq!(report.base_program_id, Some(GAME));
        assert_eq!(report.accepted, vec![path.clone()]);
        assert!(report.rejected.is_empty(), "unexpected: {:?}", report.rejected);
        assert!(report.noted.is_empty(), "unexpected: {:?}", report.noted);
        std::fs::remove_file(path).unwrap();
        std::fs::remove_file(rom).unwrap();
    }

    /// an encrypted DLC is refused and says so
    #[test]
    fn an_encrypted_dlc_is_refused() {
        let rom = base_rom();
        let content = ncch(DLC, None, &[("d.bin", b"y")]);
        let encrypted = make_content_encrypted(dlc_cia(&[(0, Some(content))]));
        let path = write("dlc", "encrypted.cia", &encrypted);
        let report = preflight(&rom, &[path.clone()]);
        assert!(report.accepted.is_empty());
        assert_eq!(report.rejected.len(), 1);
        assert!(
            report.rejected[0].contains("encrypted"),
            "unexpected: {:?}",
            report.rejected
        );
        std::fs::remove_file(path).unwrap();
        std::fs::remove_file(rom).unwrap();
    }

    /// DLC of another game is refused on its low half, the loader's own match rule
    #[test]
    fn dlc_of_another_game_is_refused() {
        let rom = base_rom();
        let other = 0x0004_008C_0FF3_DE02u64;
        let content = ncch(other, None, &[("d.bin", b"y")]);
        let path = write(
            "dlc",
            "other.cia",
            &cia(other, 1, &[(0, Some(content.as_slice()))]),
        );
        let report = preflight(&rom, &[path.clone()]);
        assert!(report.accepted.is_empty());
        assert_eq!(report.rejected.len(), 1);
        assert!(
            report.rejected[0].contains("low half"),
            "unexpected: {:?}",
            report.rejected
        );
        std::fs::remove_file(path).unwrap();
        std::fs::remove_file(rom).unwrap();
    }

    /// a base game or update CIA offered as DLC is refused: it carries executable code
    #[test]
    fn a_game_cia_offered_as_dlc_is_refused() {
        let rom = base_rom();
        let game_cia = cia(GAME, 0, &[(0, Some(ncch(GAME, Some(&[1; 8]), &[]).as_slice()))]);
        let path = write("dlc", "game.cia", &game_cia);
        let report = preflight(&rom, &[path.clone()]);
        assert!(report.accepted.is_empty());
        assert_eq!(report.rejected.len(), 1);
        assert!(
            report.rejected[0].contains("not DLC"),
            "unexpected: {:?}",
            report.rejected
        );
        std::fs::remove_file(path).unwrap();
        std::fs::remove_file(rom).unwrap();
    }

    /// a file that holds none of the contents its TMD lists is refused as incomplete
    #[test]
    fn a_dlc_missing_all_its_contents_is_refused() {
        let rom = base_rom();
        let path = write("dlc", "empty.cia", &dlc_cia(&[(0, None)]));
        let report = preflight(&rom, &[path.clone()]);
        assert!(report.accepted.is_empty());
        assert_eq!(report.rejected.len(), 1);
        assert!(
            report.rejected[0].contains("holds none"),
            "unexpected: {:?}",
            report.rejected
        );
        std::fs::remove_file(path).unwrap();
        std::fs::remove_file(rom).unwrap();
    }

    /// a DLC missing some of its contents still attaches, with a note
    #[test]
    fn a_partly_held_dlc_attaches_with_a_note() {
        let rom = base_rom();
        let content = ncch(DLC, None, &[("d.bin", b"y")]);
        let path = write(
            "dlc",
            "partial.cia",
            &dlc_cia(&[(0, Some(content)), (1, None)]),
        );
        let report = preflight(&rom, &[path.clone()]);
        assert_eq!(report.accepted, vec![path.clone()]);
        assert!(report.rejected.is_empty(), "unexpected: {:?}", report.rejected);
        assert_eq!(report.noted.len(), 1, "unexpected: {:?}", report.noted);
        assert!(
            report.noted[0].contains("missing indexes [1]"),
            "unexpected: {:?}",
            report.noted
        );
        std::fs::remove_file(path).unwrap();
        std::fs::remove_file(rom).unwrap();
    }

    /// the same file listed twice attaches once
    #[test]
    fn a_duplicate_path_attaches_once() {
        let rom = base_rom();
        let content = ncch(DLC, None, &[("d.bin", b"y")]);
        let path = write("dlc", "twice.cia", &dlc_cia(&[(0, Some(content))]));
        let report = preflight(&rom, &[path.clone(), path.clone()]);
        assert_eq!(report.accepted, vec![path.clone()]);
        assert!(report.rejected.is_empty(), "unexpected: {:?}", report.rejected);
        assert!(
            report.noted.iter().any(|note| note.contains("more than once")),
            "unexpected: {:?}",
            report.noted
        );
        std::fs::remove_file(path).unwrap();
        std::fs::remove_file(rom).unwrap();
    }

    /// two files carrying the same DLC title attach one (the first), the other is refused
    #[test]
    fn two_files_of_the_same_dlc_title_attach_one() {
        let rom = base_rom();
        let first = write("dlc", "first.cia", &dlc_cia(&[(0, Some(ncch(DLC, None, &[("a.bin", b"a")])))]));
        let second = write("dlc", "second.cia", &dlc_cia(&[(0, Some(ncch(DLC, None, &[("b.bin", b"b")])))]));
        let report = preflight(&rom, &[first.clone(), second.clone()]);
        assert_eq!(report.accepted, vec![first.clone()]);
        assert_eq!(report.rejected.len(), 1);
        assert!(
            report.rejected[0].contains("already attached"),
            "unexpected: {:?}",
            report.rejected
        );
        std::fs::remove_file(first).unwrap();
        std::fs::remove_file(second).unwrap();
        std::fs::remove_file(rom).unwrap();
    }

    /// a content whose NCCH is still encrypted is refused even if its TMD flags say decrypted
    #[test]
    fn an_encrypted_content_is_refused() {
        let rom = base_rom();
        let mut content = ncch(DLC, None, &[("d.bin", b"y")]);
        // clear the "stored in the clear" flag (0x18F bit 2) and set a crypto method
        // (0x18B) so the reader sees an encrypted partition
        content[0x18F] &= !0x04;
        content[0x18B] = 0x0A;
        let path = write("dlc", "enc-content.cia", &dlc_cia(&[(0, Some(content))]));
        let report = preflight(&rom, &[path.clone()]);
        assert!(report.accepted.is_empty());
        assert_eq!(report.rejected.len(), 1);
        assert!(
            report.rejected[0].contains("encrypted"),
            "unexpected: {:?}",
            report.rejected
        );
        std::fs::remove_file(path).unwrap();
        std::fs::remove_file(rom).unwrap();
    }

    /// a DLC content marked executable (a program, not a data archive) is refused
    #[test]
    fn an_executable_content_is_refused() {
        let rom = base_rom();
        let mut content = ncch(DLC, None, &[("d.bin", b"y")]);
        // the NCCH flags' executable bit lives in flags[5], bit 0x02 (header 0x18D)
        content[0x18D] |= 0x02;
        let path = write("dlc", "code.cia", &dlc_cia(&[(0, Some(content))]));
        let report = preflight(&rom, &[path.clone()]);
        assert!(report.accepted.is_empty());
        assert_eq!(report.rejected.len(), 1);
        assert!(
            report.rejected[0].contains("executable code"),
            "unexpected: {:?}",
            report.rejected
        );
        std::fs::remove_file(path).unwrap();
        std::fs::remove_file(rom).unwrap();
    }

    /// the same path replaces the pending list; an empty list clears it
    #[test]
    fn pending_paths_round_trip() {
        let _guard = test_lock();
        store_paths(vec![PathBuf::from("/a.cia"), PathBuf::from("/b.cia")]);
        assert_eq!(pending_paths().len(), 2);
        store_paths(Vec::new());
        assert!(pending_paths().is_empty());
    }

    /// reports are kept per handle and forgotten with it
    #[test]
    fn reports_are_per_handle() {
        let _guard = test_lock();
        remember_report(0x1234, "one".to_owned());
        assert_eq!(report_for(0x1234).as_deref(), Some("one"));
        forget_report(0x1234);
        assert_eq!(report_for(0x1234), None);
    }
}
