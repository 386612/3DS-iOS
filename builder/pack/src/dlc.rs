//! Decrypted 3DS downloadable-content (DLC) archives: inspect only.
//!
//! Supported input: a decrypted DLC CIA whose TMD title carries the
//! `0004008C` high word. DLC contents are data archives (NCCH with a RomFS),
//! never executable code. Encryption is rejected explicitly with the NCCH
//! NoCrypto marker shared with base/update inspection.
//!
//! This module is the desktop half of the launcher/iOS/runtime DLC contract in
//! `ios/zakuro-ios/docs/dlc.md`: the launcher pushes the decrypted CIAs to
//! `Documents/Games/<BASE_TITLE_ID>/dlc/*.cia` and the app hands the paths to
//! `zk_set_dlc_paths`; the runtime re-validates them. Inspecting here keeps an
//! encrypted or mismatched file out of the workspace before it is ever pushed.

use std::fs::File;
use std::io::Read;
use std::path::{Path, PathBuf};

use serde::Serialize;

use crate::error::{PackError, Result};
use crate::rom::{
    align64_checked, read_at, read_u16_be, read_u32_be, read_u32_le, read_u64_be,
    CIA_CONTENT_BITMAP_OFFSET, CIA_CONTENT_BITMAP_SIZE, CIA_HEADER_SIZE, DLC_TITLE_PREFIX,
    HEADER_LEN, NCCH_MAGIC, UPDATE_TITLE_PREFIX,
};
use crate::update::ncch_encrypted;

const APPLICATION_BASE_PREFIX: u64 = 0x0004_0000_0000_0000;
const MAX_TMD_BYTES: u64 = 16 * 1024 * 1024;

/// One selected content chunk of a DLC CIA (a data archive, never executable code).
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct DlcContentInfo {
    pub index: u16,
    pub bytes: u64,
    pub encrypted: bool,
}

/// Result of inspecting a decrypted DLC CIA.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct DlcInfo {
    pub path: PathBuf,
    /// "cia" (only decrypted DLC CIA archives are accepted).
    pub container: String,
    #[serde(rename = "dlcTitleID")]
    pub dlc_title_id: String,
    /// The base game this DLC belongs to (same low 32 bits, `00040000` high word).
    #[serde(rename = "baseTitleID")]
    pub base_title_id: String,
    /// Raw TMD title version (DLC often ships version 0).
    pub version: u16,
    pub encrypted: bool,
    /// Selected content chunks, in TMD order.
    pub contents: Vec<DlcContentInfo>,
}

/// Inspect a decrypted DLC CIA; every refusal names the file and the next action.
pub fn inspect(path: impl AsRef<Path>) -> Result<DlcInfo> {
    let path = path.as_ref();
    let len = file_len(path)?;
    if len < HEADER_LEN as u64 {
        return Err(PackError::invalid(format!(
            "{}: too small to be a decrypted DLC CIA ({} bytes)",
            path.display(),
            len
        )));
    }
    let mut file = File::open(path).map_err(|error| PackError::io(path, error))?;
    let mut first = [0_u8; HEADER_LEN];
    read_at(&mut file, 0, &mut first, path)?;
    if read_u32_le(&first, 0) != CIA_HEADER_SIZE {
        return Err(PackError::invalid(format!(
            "{}: not a decrypted DLC CIA; choose the decrypted .cia (the launcher pushes the CIA, not extracted contents)",
            path.display()
        )));
    }
    let info = read_cia(path, len, &first, &mut file)?;
    Ok(info)
}

fn read_cia(
    path: &Path,
    len: u64,
    header: &[u8; HEADER_LEN],
    file: &mut File,
) -> Result<DlcInfo> {
    let cert_size = u64::from(read_u32_le(header, 0x08));
    let ticket_size = u64::from(read_u32_le(header, 0x0C));
    let tmd_size = u64::from(read_u32_le(header, 0x10));
    if tmd_size < 0xC4 || tmd_size > MAX_TMD_BYTES {
        return Err(PackError::invalid(format!(
            "{}: DLC CIA TMD is missing or unreasonably large",
            path.display()
        )));
    }
    let tmd_offset = align64_checked(CIA_HEADER_SIZE as u64 + cert_size)
        .and_then(|value| value.checked_add(ticket_size))
        .and_then(align64_checked)
        .ok_or_else(|| {
            PackError::invalid(format!("{}: DLC CIA offsets overflow", path.display()))
        })?;
    let contents_offset = align64_checked(tmd_offset.saturating_add(tmd_size)).ok_or_else(|| {
        PackError::invalid(format!("{}: DLC CIA TMD offset overflows", path.display()))
    })?;
    if tmd_offset.saturating_add(tmd_size) > len || contents_offset > len {
        return Err(PackError::invalid(format!(
            "{}: DLC CIA header/TMD is beyond the end of the file; truncated or corrupt dump",
            path.display()
        )));
    }
    let mut tmd = vec![0_u8; tmd_size as usize];
    read_at(file, tmd_offset, &mut tmd, path)?;
    let signature_size = signature_size(&tmd, path)?;
    if tmd.len() < signature_size + 0xA0 {
        return Err(PackError::invalid(format!(
            "{}: DLC CIA TMD is truncated",
            path.display()
        )));
    }
    let dlc_title = read_u64_be(&tmd, signature_size + 0x4C);
    ensure_dlc_title(dlc_title, path)?;
    let version = read_u16_be(&tmd, signature_size + 0x9C);
    let content_count = read_u16_be(&tmd, signature_size + 0x9E) as usize;
    let index_start = signature_size.checked_add(0xC4 + 64 * 0x24).ok_or_else(|| {
        PackError::invalid(format!("{}: DLC CIA TMD offsets overflow", path.display()))
    })?;
    let records_end = index_start.checked_add(content_count.saturating_mul(0x30));
    if content_count == 0 || records_end.map_or(true, |end| end > tmd.len()) {
        return Err(PackError::invalid(format!(
            "{}: DLC CIA content table is truncated or empty",
            path.display()
        )));
    }
    let mut bitmap = vec![0_u8; CIA_CONTENT_BITMAP_SIZE];
    read_at(file, CIA_CONTENT_BITMAP_OFFSET as u64, &mut bitmap, path)?;
    let mut contents = Vec::new();
    let mut offset = contents_offset;
    for index in 0..content_count {
        let record = index_start + index * 0x30;
        let content_index = read_u16_be(&tmd, record + 4);
        if usize::from(content_index) >= CIA_CONTENT_BITMAP_SIZE * 8 {
            return Err(PackError::invalid(format!(
                "{}: DLC content index {} is outside the bitmap",
                path.display(),
                content_index
            )));
        }
        let selected = bitmap[usize::from(content_index) / 8]
            & (0x80 >> (usize::from(content_index) % 8))
            != 0;
        if !selected {
            continue;
        }
        let flags = read_u16_be(&tmd, record + 6);
        let size = read_u64_be(&tmd, record + 8);
        if flags & 1 != 0 {
            return Err(encrypted_dlc_error(path));
        }
        if size < HEADER_LEN as u64 || offset.saturating_add(size) > len {
            return Err(PackError::invalid(format!(
                "{}: DLC content {} is truncated or outside the file",
                path.display(),
                content_index
            )));
        }
        let mut ncch_header = [0_u8; HEADER_LEN];
        read_at(file, offset, &mut ncch_header, path)?;
        if &ncch_header[0x100..0x104] != NCCH_MAGIC {
            return Err(PackError::invalid(format!(
                "{}: DLC content {} has no NCCH data archive header",
                path.display(),
                content_index
            )));
        }
        if ncch_encrypted(&ncch_header) {
            return Err(encrypted_dlc_error(path));
        }
        contents.push(DlcContentInfo {
            index: content_index,
            bytes: size,
            encrypted: false,
        });
        offset = align64_checked(offset.saturating_add(size)).ok_or_else(|| {
            PackError::invalid(format!("{}: DLC content offsets overflow", path.display()))
        })?;
    }
    if contents.is_empty() {
        return Err(PackError::invalid(format!(
            "{}: DLC CIA holds none of the contents its TMD lists",
            path.display()
        )));
    }
    Ok(DlcInfo {
        path: path.to_path_buf(),
        container: "cia".to_string(),
        dlc_title_id: format!("{:016X}", dlc_title),
        base_title_id: format!("{:016X}", base_title_id(dlc_title)),
        version,
        encrypted: false,
        contents,
    })
}

/// The DLC title id's low 32 bits identify the base game; the high word is `00040000`.
fn base_title_id(dlc_title: u64) -> u64 {
    (dlc_title & 0xFFFF_FFFF) | APPLICATION_BASE_PREFIX
}

fn ensure_dlc_title(title: u64, path: &Path) -> Result<()> {
    let high = title >> 32 & 0xFFFF_FFFF;
    if high == DLC_TITLE_PREFIX {
        Ok(())
    } else if high == UPDATE_TITLE_PREFIX {
        Err(PackError::invalid(format!(
            "{}: this is an update CIA (executable code), not DLC; DLC is data-only",
            path.display()
        )))
    } else if high == APPLICATION_BASE_PREFIX >> 32 {
        Err(PackError::invalid(format!(
            "{}: this is a base game CIA (executable code), not DLC; DLC is data-only",
            path.display()
        )))
    } else {
        Err(PackError::invalid(format!(
            "{}: title ID {:016X} is not downloadable content (expected the 0004008C high word)",
            path.display(),
            title
        )))
    }
}

fn signature_size(tmd: &[u8], path: &Path) -> Result<usize> {
    if tmd.len() < 4 {
        return Err(PackError::invalid(format!(
            "{}: DLC CIA TMD is truncated",
            path.display()
        )));
    }
    let signature_type = read_u32_be(tmd, 0) & 0xFFFF;
    match signature_type {
        0x0000 | 0x0003 => Ok(0x240),
        0x0001 | 0x0004 => Ok(0x140),
        0x0002 | 0x0005 => Ok(0x80),
        _ => Err(PackError::invalid(format!(
            "{}: DLC CIA TMD has an unknown signature type 0x{signature_type:04X}",
            path.display()
        ))),
    }
}

fn encrypted_dlc_error(path: &Path) -> PackError {
    PackError::invalid(format!(
        "{}: the .cia is encrypted; DLC must be a decrypted CIA. Decrypt it first, then import the decrypted DLC",
        path.display()
    ))
}

fn file_len(path: &Path) -> Result<u64> {
    std::fs::metadata(path)
        .map(|metadata| metadata.len())
        .map_err(|error| PackError::io(path, error))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::rom::test_support::{synthetic_cia, synthetic_ncch, write_rom};

    const DLC_TITLE: u64 = 0x0004_008C_001C_C400;
    const BASE_TITLE: u64 = 0x0004_0000_001C_C400;
    const UPDATE_TITLE: u64 = 0x0004_000E_001C_C400;

    fn valid_dlc() -> Vec<u8> {
        synthetic_cia(DLC_TITLE, "CTR-P-BQ3J", None, 0, 0, DLC_TITLE)
    }

    #[test]
    fn inspects_a_decrypted_dlc_cia() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("牧場物語　ふたごの村＋_dlc.cia");
        write_rom(&path, &valid_dlc());
        let info = inspect(&path).unwrap();
        assert_eq!(info.container, "cia");
        assert_eq!(info.dlc_title_id, "0004008C001CC400");
        assert_eq!(info.base_title_id, "00040000001CC400");
        assert_eq!(info.version, 0);
        assert!(!info.encrypted);
        assert_eq!(info.contents.len(), 1);
        assert_eq!(info.contents[0].index, 0);
        assert!(!info.contents[0].encrypted);
    }

    #[test]
    fn rejects_an_encrypted_dlc_tmd_flag() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("encrypted-dlc.cia");
        write_rom(
            &path,
            &synthetic_cia(DLC_TITLE, "CTR-P-BQ3J", None, 1, 2, DLC_TITLE),
        );
        let error = inspect(&path).unwrap_err().to_string();
        assert!(error.contains("encrypted"), "{error}");
        assert!(error.contains("decrypted"), "{error}");
    }

    #[test]
    fn rejects_an_encrypted_ncch_inside_a_decrypted_cia() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("encrypted-content.cia");
        let mut bytes = valid_dlc();
        let contents_offset = bytes.len() - HEADER_LEN;
        bytes[contents_offset + 0x188 + 7] &= !0x04;
        write_rom(&path, &bytes);
        let error = inspect(&path).unwrap_err().to_string();
        assert!(error.contains("encrypted"), "{error}");
    }

    #[test]
    fn rejects_a_base_or_update_cia_as_dlc() {
        let dir = tempfile::tempdir().unwrap();
        let base = dir.path().join("base.cia");
        write_rom(
            &base,
            &synthetic_cia(BASE_TITLE, "CTR-P-BQ3J", None, 0, 0, BASE_TITLE),
        );
        let error = inspect(&base).unwrap_err().to_string();
        assert!(error.contains("base game"), "{error}");
        assert!(error.contains("not DLC"), "{error}");

        let update = dir.path().join("update.cia");
        write_rom(
            &update,
            &synthetic_cia(UPDATE_TITLE, "CTR-P-BQ3J", None, 0, 1, UPDATE_TITLE),
        );
        let error = inspect(&update).unwrap_err().to_string();
        assert!(error.contains("update"), "{error}");
        assert!(error.contains("not DLC"), "{error}");
    }

    #[test]
    fn rejects_non_cia_files() {
        let dir = tempfile::tempdir().unwrap();
        let cxi = dir.path().join("content.cxi");
        std::fs::write(&cxi, synthetic_ncch(DLC_TITLE, "CTR-P-BQ3J")).unwrap();
        let error = inspect(&cxi).unwrap_err().to_string();
        assert!(error.contains("not a decrypted DLC CIA"), "{error}");
    }

    #[test]
    fn rejects_a_truncated_dlc() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("truncated.cia");
        let mut bytes = valid_dlc();
        bytes.truncate(0x2040);
        write_rom(&path, &bytes);
        let error = inspect(&path).unwrap_err().to_string();
        assert!(error.contains("truncated") || error.contains("beyond the end"), "{error}");
    }
}
