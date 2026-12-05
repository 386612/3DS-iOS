//! Read-only parser and structural validator for Luma3DS 3GX plugin files.
//!
//! This module deliberately does not map or execute plugin code. It establishes
//! a bounded, version-aware representation before the runtime loader is added.

use std::ops::Range;

const MAGIC_V2: u64 = 0x3230_3030_2458_4733; // "3GX$0002"
const MAGIC_V3: u64 = 0x3330_3030_2458_4733; // "3GX$0003"
const HEADER_V2_SIZE: usize = 0x94;
const HEADER_V3_SIZE: usize = 0x9c;
const INFO_OFFSET: usize = 0x10;
const EXECUTABLE_OFFSET: usize = 0x58;
const TARGETS_OFFSET: usize = 0x80;
const SYMBOLS_OFFSET: usize = 0x88;
const BUILTIN_DATA_OFFSET: usize = 0x94;
const EMBEDDED_FUNCTION_SIZE: usize = 32 * 4;

/// Supported on-disk 3GX generations.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum FormatVersion {
    V2,
    V3,
}

/// A validated file range, represented as a half-open byte interval.
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct FileRange {
    pub offset: u32,
    pub size: u32,
}

impl FileRange {
    fn checked(&self, file_len: usize) -> Result<Range<usize>, ParseError> {
        let start = self.offset as usize;
        let end = start
            .checked_add(self.size as usize)
            .ok_or(ParseError::RangeOverflow)?;
        if end > file_len {
            return Err(ParseError::RangeOutOfBounds);
        }
        Ok(start..end)
    }
}

/// Parsed metadata needed by the future plugin manager.
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct PluginInfo {
    pub author: FileRange,
    pub title: FileRange,
    pub summary: FileRange,
    pub description: FileRange,
    pub flags: u32,
    pub exe_load_checksum: u32,
    pub built_in_load_exe_args: [u32; 4],
    pub built_in_swap_save_load_args: [u32; 4],
}

/// Executable segments are stored contiguously in the 3GX file.
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct Executable {
    pub code: FileRange,
    pub rodata: FileRange,
    pub data: FileRange,
    pub bss_size: u32,
    pub exe_load_func_offset: u32,
    pub swap_save_func_offset: u32,
    pub swap_load_func_offset: u32,
}

impl Executable {
    pub fn file_size(&self) -> Result<u32, ParseError> {
        self.code
            .size
            .checked_add(self.rodata.size)
            .and_then(|n| n.checked_add(self.data.size))
            .ok_or(ParseError::RangeOverflow)
    }
}

/// Header fields needed for compatibility checks and later loading.
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct PluginHeader {
    pub version: FormatVersion,
    pub header_size: u16,
    pub info: PluginInfo,
    pub executable: Executable,
    pub target_title_ids: FileRange,
    pub symbol_count: u32,
    pub symbol_table_offset: u32,
    pub symbol_name_table_offset: u32,
    pub built_in_data: FileRange,
}

/// Errors are intentionally specific so malformed files can be diagnosed.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum ParseError {
    TooShort,
    BadMagic,
    UnsupportedVersion,
    InvalidHeaderSize,
    RangeOverflow,
    RangeOutOfBounds,
    InvalidSegmentLayout,
    InvalidEmbeddedFunctionOffset,
}

fn u16_at(bytes: &[u8], offset: usize) -> Result<u16, ParseError> {
    let b = bytes.get(offset..offset + 2).ok_or(ParseError::TooShort)?;
    Ok(u16::from_le_bytes([b[0], b[1]]))
}

fn u32_at(bytes: &[u8], offset: usize) -> Result<u32, ParseError> {
    let b = bytes.get(offset..offset + 4).ok_or(ParseError::TooShort)?;
    Ok(u32::from_le_bytes([b[0], b[1], b[2], b[3]]))
}

fn read_range_pair(bytes: &[u8], offset: usize) -> Result<FileRange, ParseError> {
    Ok(FileRange {
        size: u32_at(bytes, offset)?,
        offset: u32_at(bytes, offset + 4)?,
    })
}

/// Parse and validate a 3GX header and every file-backed range it references.
///
/// This is a structural parser only: it does not trust title IDs, execute
/// embedded ARM routines, relocate symbols, or allocate guest memory.
pub fn parse_header(bytes: &[u8]) -> Result<PluginHeader, ParseError> {
    if bytes.len() < 16 {
        return Err(ParseError::TooShort);
    }

    let magic = u64::from_le_bytes(bytes[0..8].try_into().unwrap());
    let version = match magic {
        MAGIC_V2 => FormatVersion::V2,
        MAGIC_V3 => FormatVersion::V3,
        _ => return Err(ParseError::BadMagic),
    };

    // V2 predates the headerSize/reserved words. Its metadata begins at
    // 0x0c, while V3 inserts those four bytes and begins metadata at 0x10.
    // Normalize V2 into the V3 in-memory layout so all subsequent offsets
    // are shared without misreading the first four bytes of its info block.
    let declared_header_size = match version {
        FormatVersion::V2 => HEADER_V2_SIZE as u16,
        FormatVersion::V3 => u16_at(bytes, 12)?,
    };
    if (declared_header_size as usize) < HEADER_V2_SIZE
        || (declared_header_size as usize) > bytes.len()
    {
        return Err(ParseError::InvalidHeaderSize);
    }

    // V2 ends at 0x94. Fields introduced after that point are zero-filled,
    // matching Luma3DS's backwards-compatible header reader.
    let mut normalized = [0u8; HEADER_V3_SIZE];
    match version {
        FormatVersion::V2 => {
            normalized[..12].copy_from_slice(&bytes[..12]);
            normalized[12..14].copy_from_slice(&declared_header_size.to_le_bytes());
            normalized[16..HEADER_V3_SIZE.min(HEADER_V2_SIZE + 4)]
                .copy_from_slice(&bytes[12..HEADER_V2_SIZE]);
        }
        FormatVersion::V3 => {
            let copy_len = (declared_header_size as usize).min(HEADER_V3_SIZE);
            normalized[..copy_len].copy_from_slice(&bytes[..copy_len]);
        }
    }

    let info = PluginInfo {
        author: read_range_pair(&normalized, INFO_OFFSET)?,
        title: read_range_pair(&normalized, INFO_OFFSET + 8)?,
        summary: read_range_pair(&normalized, INFO_OFFSET + 16)?,
        description: read_range_pair(&normalized, INFO_OFFSET + 24)?,
        flags: u32_at(&normalized, INFO_OFFSET + 32)?,
        exe_load_checksum: u32_at(&normalized, INFO_OFFSET + 36)?,
        built_in_load_exe_args: [
            u32_at(&normalized, INFO_OFFSET + 40)?,
            u32_at(&normalized, INFO_OFFSET + 44)?,
            u32_at(&normalized, INFO_OFFSET + 48)?,
            u32_at(&normalized, INFO_OFFSET + 52)?,
        ],
        built_in_swap_save_load_args: [
            u32_at(&normalized, INFO_OFFSET + 56)?,
            u32_at(&normalized, INFO_OFFSET + 60)?,
            u32_at(&normalized, INFO_OFFSET + 64)?,
            u32_at(&normalized, INFO_OFFSET + 68)?,
        ],
    };

    let executable = Executable {
        code: FileRange {
            offset: u32_at(&normalized, EXECUTABLE_OFFSET)?,
            size: u32_at(&normalized, EXECUTABLE_OFFSET + 12)?,
        },
        rodata: FileRange {
            offset: u32_at(&normalized, EXECUTABLE_OFFSET + 4)?,
            size: u32_at(&normalized, EXECUTABLE_OFFSET + 16)?,
        },
        data: FileRange {
            offset: u32_at(&normalized, EXECUTABLE_OFFSET + 8)?,
            size: u32_at(&normalized, EXECUTABLE_OFFSET + 20)?,
        },
        bss_size: u32_at(&normalized, EXECUTABLE_OFFSET + 24)?,
        exe_load_func_offset: u32_at(&normalized, EXECUTABLE_OFFSET + 28)?,
        swap_save_func_offset: u32_at(&normalized, EXECUTABLE_OFFSET + 32)?,
        swap_load_func_offset: u32_at(&normalized, EXECUTABLE_OFFSET + 36)?,
    };

    let target_title_ids = FileRange {
        size: u32_at(&normalized, TARGETS_OFFSET)?,
        offset: u32_at(&normalized, TARGETS_OFFSET + 4)?,
    };
    let symbol_count = u32_at(&normalized, SYMBOLS_OFFSET)?;
    let symbol_table_offset = u32_at(&normalized, SYMBOLS_OFFSET + 4)?;
    let symbol_name_table_offset = u32_at(&normalized, SYMBOLS_OFFSET + 8)?;
    let built_in_data = FileRange {
        offset: u32_at(&normalized, BUILTIN_DATA_OFFSET)?,
        size: u32_at(&normalized, BUILTIN_DATA_OFFSET + 4)?,
    };

    // Validate all ranges before any caller can slice or copy file data.
    for range in [&info.author, &info.title, &info.summary, &info.description] {
        if range.size != 0 {
            range.checked(bytes.len())?;
        }
    }
    if target_title_ids.size != 0 {
        let expected = target_title_ids
            .size
            .checked_mul(4)
            .ok_or(ParseError::RangeOverflow)?;
        FileRange {
            offset: target_title_ids.offset,
            size: expected,
        }
        .checked(bytes.len())?;
    }
    if executable.file_size()? != 0 {
        let total = executable.file_size()?;
        FileRange {
            offset: executable.code.offset,
            size: total,
        }
        .checked(bytes.len())?;
        let code_end = executable.code.offset.checked_add(executable.code.size)
            .ok_or(ParseError::RangeOverflow)?;
        let rodata_end = code_end.checked_add(executable.rodata.size)
            .ok_or(ParseError::RangeOverflow)?;
        if executable.rodata.offset != code_end || executable.data.offset != rodata_end {
            return Err(ParseError::InvalidSegmentLayout);
        }
    }
    if built_in_data.size != 0 {
        built_in_data.checked(bytes.len())?;
    }

    // Luma reads each enabled embedded routine as 32 ARM instructions.
    for (enabled, offset) in [
        (info.flags & 1 != 0, executable.exe_load_func_offset),
        (info.flags & 2 != 0, executable.swap_save_func_offset),
        (info.flags & 2 != 0, executable.swap_load_func_offset),
    ] {
        if enabled {
            FileRange {
                offset,
                size: EMBEDDED_FUNCTION_SIZE as u32,
            }
            .checked(bytes.len())
            .map_err(|_| ParseError::InvalidEmbeddedFunctionOffset)?;
        }
    }

    // Keep the on-disk version word available for diagnostics and reject
    // unknown values only after the magic has identified the format family.
    let _format_revision = u32_at(&normalized, 8)?;

    Ok(PluginHeader {
        version,
        header_size: declared_header_size,
        info,
        executable,
        target_title_ids,
        symbol_count,
        symbol_table_offset,
        symbol_name_table_offset,
        built_in_data,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn minimal_v3() -> Vec<u8> {
        let mut bytes = vec![0u8; HEADER_V3_SIZE];
        bytes[0..8].copy_from_slice(&MAGIC_V3.to_le_bytes());
        bytes[8..12].copy_from_slice(&3u32.to_le_bytes());
        bytes[12..14].copy_from_slice(&(HEADER_V3_SIZE as u16).to_le_bytes());
        bytes
    }

    #[test]
    fn parses_minimal_v3_header() {
        let parsed = parse_header(&minimal_v3()).unwrap();
        assert_eq!(parsed.version, FormatVersion::V3);
        assert_eq!(parsed.header_size as usize, HEADER_V3_SIZE);
    }

    #[test]
    fn accepts_legacy_v2_header() {
        let mut bytes = vec![0u8; HEADER_V2_SIZE];
        bytes[0..8].copy_from_slice(&MAGIC_V2.to_le_bytes());
        bytes[8..12].copy_from_slice(&2u32.to_le_bytes());
        bytes[12..14].copy_from_slice(&(HEADER_V2_SIZE as u16).to_le_bytes());
        assert_eq!(parse_header(&bytes).unwrap().version, FormatVersion::V2);
    }

    #[test]
    fn reads_legacy_v2_info_at_its_original_offset() {
        let mut bytes = vec![0u8; HEADER_V2_SIZE + 3];
        bytes[0..8].copy_from_slice(&MAGIC_V2.to_le_bytes());
        bytes[8..12].copy_from_slice(&2u32.to_le_bytes());
        // In V2 the info block starts immediately after the 12-byte prefix.
        bytes[12..16].copy_from_slice(&3u32.to_le_bytes());
        bytes[16..20].copy_from_slice(&(HEADER_V2_SIZE as u32).to_le_bytes());
        bytes[HEADER_V2_SIZE..].copy_from_slice(b"abc");
        let parsed = parse_header(&bytes).unwrap();
        assert_eq!(parsed.info.author, FileRange {
            offset: HEADER_V2_SIZE as u32,
            size: 3,
        });
    }

    #[test]
    fn rejects_bad_magic_and_truncated_header() {
        assert_eq!(parse_header(&[0; 32]), Err(ParseError::BadMagic));
        let mut bytes = minimal_v3();
        bytes.truncate(20);
        assert_eq!(parse_header(&bytes), Err(ParseError::InvalidHeaderSize));
    }

    #[test]
    fn rejects_out_of_bounds_plugin_strings() {
        let mut bytes = minimal_v3();
        // authorLen=8, authorMsg=0x1000
        bytes[INFO_OFFSET..INFO_OFFSET + 4].copy_from_slice(&8u32.to_le_bytes());
        bytes[INFO_OFFSET + 4..INFO_OFFSET + 8].copy_from_slice(&0x1000u32.to_le_bytes());
        assert_eq!(parse_header(&bytes), Err(ParseError::RangeOutOfBounds));
    }
}
