//! Decrypted 3DS game-update archives: inspect and extract content 0.
//!
//! Supported inputs: a decrypted update CIA (TMD title high word 0004000E) or a
//! raw extracted update CXI/NCCH using the same program-id prefix. Encryption is
//! rejected explicitly. The launcher AOT-compiles content 0 under the base title
//! identity and pushes the original update CIA next to the base game data.

use std::fs::File;
use std::io::{Read, Seek, SeekFrom, Write};
use std::path::{Path, PathBuf};

use serde::Serialize;

use crate::error::{PackError, Result};
use crate::rom::{
    align64_checked, read_at, read_u16_be, read_u16_le, read_u32_be, read_u32_le, read_u64_be,
    read_u64_le, CIA_CONTENT_BITMAP_OFFSET, CIA_CONTENT_BITMAP_SIZE, CIA_HEADER_SIZE,
    DLC_TITLE_PREFIX, HEADER_LEN, NCCH_MAGIC, NCCH_PROGRAM_ID_AT, NCCH_VERSION_AT,
    UPDATE_TITLE_PREFIX,
};

const APPLICATION_BASE_PREFIX: u64 = 0x0004_0000_0000_0000;
const MAX_TMD_BYTES: u64 = 16 * 1024 * 1024;

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct UpdateContentInfo {
    pub index: u16,
    pub bytes: u64,
    pub encrypted: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct UpdateInfo {
    pub path: PathBuf,
    /// "cia" or "ncch".
    pub container: String,
    #[serde(rename = "updateTitleID")]
    pub update_title_id: String,
    #[serde(rename = "baseTitleID")]
    pub base_title_id: String,
    /// Raw TMD/NCCH title version (e.g. 4224).
    pub version: u16,
    pub encrypted: bool,
    /// Selected content chunks, in TMD order.
    pub contents: Vec<UpdateContentInfo>,
    pub content_zero_bytes: u64,
}

#[derive(Debug, Clone)]
struct Layout {
    container: &'static str,
    update_title: u64,
    version: u16,
    content_zero_offset: u64,
    content_zero_bytes: u64,
    contents: Vec<UpdateContentInfo>,
    encrypted: bool,
}

pub fn inspect(path: impl AsRef<Path>) -> Result<UpdateInfo> {
    let path = path.as_ref();
    let layout = read_layout(path)?;
    update_info(path, &layout)
}

pub fn extract_content_zero(
    path: impl AsRef<Path>,
    output: impl AsRef<Path>,
) -> Result<UpdateInfo> {
    let path = path.as_ref();
    let output = output.as_ref();
    let layout = read_layout(path)?;
    let info = update_info(path, &layout)?;
    let len = file_len(path)?;
    if layout
        .content_zero_offset
        .saturating_add(layout.content_zero_bytes)
        > len
    {
        return Err(PackError::invalid(format!(
            "{}: update content 0 is truncated or outside the file",
            path.display()
        )));
    }
    if let Some(parent) = output.parent() {
        std::fs::create_dir_all(parent).map_err(|error| PackError::io(parent, error))?;
    }
    let mut input = File::open(path).map_err(|error| PackError::io(path, error))?;
    input
        .seek(SeekFrom::Start(layout.content_zero_offset))
        .map_err(|error| PackError::io(path, error))?;
    let mut out = File::create(output).map_err(|error| PackError::io(output, error))?;
    copy_exact(&mut input, &mut out, layout.content_zero_bytes, path)?;
    out.flush().map_err(|error| PackError::io(output, error))?;
    Ok(info)
}

fn update_info(path: &Path, layout: &Layout) -> Result<UpdateInfo> {
    Ok(UpdateInfo {
        path: path.to_path_buf(),
        container: layout.container.to_string(),
        update_title_id: format!("{:016X}", layout.update_title),
        base_title_id: format!("{:016X}", base_title_id(layout.update_title)?),
        version: layout.version,
        encrypted: layout.encrypted,
        contents: layout.contents.clone(),
        content_zero_bytes: layout.content_zero_bytes,
    })
}

fn read_layout(path: &Path) -> Result<Layout> {
    let len = file_len(path)?;
    if len < HEADER_LEN as u64 {
        return Err(PackError::invalid(format!(
            "{}: too small to be an update archive ({} bytes)",
            path.display(),
            len
        )));
    }
    let mut file = File::open(path).map_err(|error| PackError::io(path, error))?;
    let mut first = [0_u8; HEADER_LEN];
    read_at(&mut file, 0, &mut first, path)?;
    if read_u32_le(&first, 0) == CIA_HEADER_SIZE {
        read_cia_layout(path, len, &first, &mut file)
    } else if &first[0x100..0x104] == NCCH_MAGIC {
        read_ncch_layout(path, len, &first)
    } else {
        Err(PackError::invalid(format!(
            "{}: not a decrypted update CIA or extracted update CXI",
            path.display()
        )))
    }
}

fn read_cia_layout(
    path: &Path,
    len: u64,
    header: &[u8; HEADER_LEN],
    file: &mut File,
) -> Result<Layout> {
    let cert_size = u64::from(read_u32_le(header, 0x08));
    let ticket_size = u64::from(read_u32_le(header, 0x0C));
    let tmd_size = u64::from(read_u32_le(header, 0x10));
    if tmd_size < 0xC4 || tmd_size > MAX_TMD_BYTES {
        return Err(PackError::invalid(format!(
            "{}: update CIA TMD is missing or unreasonably large",
            path.display()
        )));
    }
    let tmd_offset = align64_checked(CIA_HEADER_SIZE as u64 + cert_size)
        .and_then(|value| value.checked_add(ticket_size))
        .and_then(align64_checked)
        .ok_or_else(|| {
            PackError::invalid(format!("{}: update CIA offsets overflow", path.display()))
        })?;
    let contents_offset =
        align64_checked(tmd_offset.saturating_add(tmd_size)).ok_or_else(|| {
            PackError::invalid(format!(
                "{}: update CIA TMD offset overflows",
                path.display()
            ))
        })?;
    if tmd_offset.saturating_add(tmd_size) > len || contents_offset > len {
        return Err(PackError::invalid(format!(
            "{}: update CIA header/TMD is beyond the end of the file; truncated or corrupt dump",
            path.display()
        )));
    }
    let mut tmd = vec![0_u8; tmd_size as usize];
    read_at(file, tmd_offset, &mut tmd, path)?;
    let signature_size = signature_size(&tmd, path)?;
    if tmd.len() < signature_size + 0xA0 {
        return Err(PackError::invalid(format!(
            "{}: update CIA TMD is truncated",
            path.display()
        )));
    }
    let update_title = read_u64_be(&tmd, signature_size + 0x4C);
    ensure_update_title(update_title, path)?;
    let version = read_u16_be(&tmd, signature_size + 0x9C);
    let content_count = read_u16_be(&tmd, signature_size + 0x9E) as usize;
    let index_start = signature_size
        .checked_add(0xC4 + 64 * 0x24)
        .ok_or_else(|| {
            PackError::invalid(format!(
                "{}: update CIA TMD offsets overflow",
                path.display()
            ))
        })?;
    let records_end = index_start.checked_add(content_count.saturating_mul(0x30));
    if content_count == 0 || records_end.map_or(true, |end| end > tmd.len()) {
        return Err(PackError::invalid(format!(
            "{}: update CIA content table is truncated or empty",
            path.display()
        )));
    }
    let mut bitmap = vec![0_u8; CIA_CONTENT_BITMAP_SIZE];
    read_at(file, CIA_CONTENT_BITMAP_OFFSET as u64, &mut bitmap, path)?;
    let mut contents = Vec::new();
    let mut offset = contents_offset;
    let mut content_zero: Option<(u64, u64)> = None;
    for index in 0..content_count {
        let record = index_start + index * 0x30;
        let content_index = read_u16_be(&tmd, record + 4);
        if usize::from(content_index) >= CIA_CONTENT_BITMAP_SIZE * 8 {
            return Err(PackError::invalid(format!(
                "{}: update CIA content index {} is outside the bitmap",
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
        contents.push(UpdateContentInfo {
            index: content_index,
            bytes: size,
            encrypted: flags & 1 != 0,
        });
        if content_index == 0 {
            content_zero = Some((offset, size));
        }
        offset = align64_checked(offset.saturating_add(size)).ok_or_else(|| {
            PackError::invalid(format!(
                "{}: update CIA content offsets overflow",
                path.display()
            ))
        })?;
    }
    if contents.iter().any(|content| content.encrypted) {
        return Err(encrypted_update_error(path));
    }
    let Some((content_zero_offset, content_zero_bytes)) = content_zero else {
        return Err(PackError::invalid(format!(
            "{}: update CIA has no executable content 0",
            path.display()
        )));
    };
    if content_zero_bytes < HEADER_LEN as u64
        || content_zero_offset.saturating_add(content_zero_bytes) > len
    {
        return Err(PackError::invalid(format!(
            "{}: update content 0 is truncated or outside the file",
            path.display()
        )));
    }
    let mut ncch_header = [0_u8; HEADER_LEN];
    read_at(file, content_zero_offset, &mut ncch_header, path)?;
    // The TMD content flags are not enough: this update's content 0 uses extra
    // NCCH crypto while flags is 0. Check the NCCH crypto bytes too, so an
    // encrypted update says so at inspect time instead of being accepted and
    // only failing later during the AOT build.
    validate_update_ncch(path, &ncch_header, content_zero_offset, update_title, true)?;
    Ok(Layout {
        container: "cia",
        update_title,
        version,
        content_zero_offset,
        content_zero_bytes,
        contents,
        encrypted: false,
    })
}

fn read_ncch_layout(path: &Path, len: u64, header: &[u8; HEADER_LEN]) -> Result<Layout> {
    let update_title = read_u64_le(header, NCCH_PROGRAM_ID_AT);
    ensure_update_title(update_title, path)?;
    validate_update_ncch(path, header, 0, update_title, true)?;
    Ok(Layout {
        container: "ncch",
        update_title,
        version: read_u16_le(header, NCCH_VERSION_AT),
        content_zero_offset: 0,
        content_zero_bytes: len,
        contents: vec![UpdateContentInfo {
            index: 0,
            bytes: len,
            encrypted: false,
        }],
        encrypted: false,
    })
}

fn validate_update_ncch(
    path: &Path,
    header: &[u8; HEADER_LEN],
    offset: u64,
    update_title: u64,
    check_ncch_crypto: bool,
) -> Result<()> {
    if &header[0x100..0x104] != NCCH_MAGIC {
        return Err(PackError::invalid(format!(
            "{}: update content 0 has no NCCH header at 0x{:x}",
            path.display(),
            offset
        )));
    }
    let program_id = read_u64_le(header, NCCH_PROGRAM_ID_AT);
    if program_id != update_title {
        return Err(PackError::invalid(format!(
            "{}: update content 0 program ID {:016X} does not match the TMD title {:016X}",
            path.display(),
            program_id,
            update_title
        )));
    }
    if check_ncch_crypto && ncch_encrypted(header) {
        return Err(encrypted_update_error(path));
    }
    Ok(())
}

/// True when the NCCH header does not carry the NoCrypto flag, i.e. the content is
/// still encrypted.
///
/// The TMD content flags and NCCH Flags[3] are not reliable encryption markers: a
/// retail encrypted base CIA can have TMD content flags 0 and Flags[3] clear while
/// its NCCH NoCrypto bit is clear (the QA sample that exposed this), and 3DSFormat's
/// decrypted output sets NoCrypto while it may keep Flags[3] set. Every archive
/// kind (base, update, DLC) therefore uses the NCCH NoCrypto bit as the one marker.
pub(crate) fn ncch_encrypted(header: &[u8; HEADER_LEN]) -> bool {
    header[0x188 + 7] & 0x04 == 0
}

fn ensure_update_title(title: u64, path: &Path) -> Result<()> {
    let high = title >> 32 & 0xFFFF_FFFF;
    if high == UPDATE_TITLE_PREFIX {
        Ok(())
    } else if high == DLC_TITLE_PREFIX {
        Err(PackError::invalid(format!(
            "{}: this is downloadable content, not a game update",
            path.display()
        )))
    } else {
        Err(PackError::invalid(format!(
            "{}: title ID {:016X} is not a game update (expected the 0004000E high word)",
            path.display(),
            title
        )))
    }
}

fn base_title_id(update_title: u64) -> Result<u64> {
    let base = APPLICATION_BASE_PREFIX | (update_title & 0xFFFF_FFFF);
    Ok(base)
}

fn signature_size(tmd: &[u8], path: &Path) -> Result<usize> {
    if tmd.len() < 4 {
        return Err(PackError::invalid(format!(
            "{}: empty update TMD",
            path.display()
        )));
    }
    match read_u32_be(tmd, 0) & 0xFFFF {
        0x0000 | 0x0003 => Ok(0x240),
        0x0001 | 0x0004 => Ok(0x140),
        0x0002 | 0x0005 => Ok(0x80),
        other => Err(PackError::invalid(format!(
            "{}: update TMD has an unknown signature type 0x{other:04X}",
            path.display()
        ))),
    }
}

fn encrypted_update_error(path: &Path) -> PackError {
    PackError::invalid(format!(
        "{}: encrypted update; decrypt it first before importing an update",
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
    use crate::rom::test_support::{synthetic_cia, synthetic_ncch};

    const UPDATE_TITLE: u64 = 0x0004_000E_0019_7100;
    const BASE_TITLE: &str = "0004000000197100";

    #[test]
    fn inspects_and_extracts_a_decrypted_update_cia() {
        let dir = tempfile::tempdir().unwrap();
        let cia = dir.path().join("update.cia");
        std::fs::write(
            &cia,
            synthetic_cia(UPDATE_TITLE, "CTR-P-BXXJ", None, 0, 1, UPDATE_TITLE),
        )
        .unwrap();
        let info = inspect(&cia).unwrap();
        assert_eq!(info.container, "cia");
        assert_eq!(info.update_title_id, "0004000E00197100");
        assert_eq!(info.base_title_id, BASE_TITLE);
        assert_eq!(info.version, 0);
        assert!(!info.encrypted);
        assert_eq!(info.contents.len(), 1);
        let output = dir.path().join("content0.cxi");
        let extracted = extract_content_zero(&cia, &output).unwrap();
        assert_eq!(extracted.base_title_id, BASE_TITLE);
        let bytes = std::fs::read(&output).unwrap();
        assert_eq!(bytes.len() as u64, info.content_zero_bytes);
        assert_eq!(&bytes[0x100..0x104], NCCH_MAGIC);
    }

    #[test]
    fn rejects_an_encrypted_update_cia() {
        let dir = tempfile::tempdir().unwrap();
        let cia = dir.path().join("encrypted-update.cia");
        std::fs::write(
            &cia,
            synthetic_cia(UPDATE_TITLE, "CTR-P-BXXJ", None, 1, 1, UPDATE_TITLE),
        )
        .unwrap();
        let error = inspect(&cia).unwrap_err().to_string();
        assert!(error.contains("encrypted update"), "{error}");
        assert!(error.contains("decrypt it first"), "{error}");
        assert!(extract_content_zero(&cia, dir.path().join("x.cxi")).is_err());
    }

    #[test]
    fn inspects_a_raw_update_cxi_and_rejects_encrypted_flags() {
        let dir = tempfile::tempdir().unwrap();
        let cxi = dir.path().join("update.cxi");
        std::fs::write(&cxi, synthetic_ncch(UPDATE_TITLE, "CTR-P-BXXJ")).unwrap();
        let info = inspect(&cxi).unwrap();
        assert_eq!(info.container, "ncch");
        assert_eq!(info.base_title_id, BASE_TITLE);
        assert_eq!(info.contents.len(), 1);

        let mut encrypted = synthetic_ncch(UPDATE_TITLE, "CTR-P-BXXJ");
        encrypted[0x188 + 3] = 1;
        encrypted[0x188 + 7] &= !0x04;
        let encrypted_path = dir.path().join("encrypted.cxi");
        std::fs::write(&encrypted_path, encrypted).unwrap();
        let error = inspect(&encrypted_path).unwrap_err().to_string();
        assert!(error.contains("encrypted update"), "{error}");
    }

    #[test]
    fn rejects_an_update_encrypted_only_by_the_ncch_nocrypto_flag() {
        // A retail encrypted update can also have NCCH Flags[3]=0 and TMD content
        // flags 0; only the NCCH NoCrypto bit proves it was decrypted.
        let mut encrypted = synthetic_ncch(UPDATE_TITLE, "CTR-P-BXXJ");
        encrypted[0x188 + 7] &= !0x04;
        assert_eq!(encrypted[0x188 + 3], 0);
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("retail-encrypted.cxi");
        std::fs::write(&path, encrypted).unwrap();
        let error = inspect(&path).unwrap_err().to_string();
        assert!(error.contains("encrypted update"), "{error}");
        assert!(error.contains("decrypt it first"), "{error}");
    }

    #[test]
    fn accepts_a_decrypted_raw_update_that_keeps_ncch_flags3_set() {
        let mut decrypted = synthetic_ncch(UPDATE_TITLE, "CTR-P-BXXJ");
        decrypted[0x188 + 3] = 1;
        assert_ne!(decrypted[0x188 + 7] & 0x04, 0);
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("decrypted-flags3.cxi");
        std::fs::write(&path, decrypted).unwrap();
        let info = inspect(&path).unwrap();
        assert!(!info.encrypted);
        assert_eq!(info.base_title_id, BASE_TITLE);
    }
    #[test]
    fn rejects_a_base_game_as_an_update() {
        let dir = tempfile::tempdir().unwrap();
        let cxi = dir.path().join("base.cxi");
        std::fs::write(&cxi, synthetic_ncch(0x0004_0000_0019_7100, "CTR-P-BXXJ")).unwrap();
        let error = inspect(&cxi).unwrap_err().to_string();
        assert!(error.contains("not a game update"), "{error}");
    }
}

fn copy_exact(input: &mut File, output: &mut File, mut remaining: u64, path: &Path) -> Result<()> {
    let mut buffer = vec![0_u8; 1024 * 1024];
    while remaining > 0 {
        let want = usize::try_from(remaining.min(buffer.len() as u64)).unwrap_or(buffer.len());
        let read = input
            .read(&mut buffer[..want])
            .map_err(|error| PackError::io(path, error))?;
        if read == 0 {
            return Err(PackError::invalid(format!(
                "{}: update data is truncated",
                path.display()
            )));
        }
        output
            .write_all(&buffer[..read])
            .map_err(|error| PackError::io(path, error))?;
        remaining -= read as u64;
    }
    Ok(())
}
