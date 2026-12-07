//! Bounded 3GX v1/v2/v3 parsing and load-plan preparation.
//!
//! This module converts the recognized legacy v1 ABI to a v2 container, then
//! connects validated v1/v2/v3 load plans to Zakuro's bounded guest executor,
//! Luma-shaped memory layout, and startup hook.
//! 3GX uses its own ARM executable-load routine, not generic ELF relocations.

use std::ffi::{c_char, c_void, CStr};
use std::ops::Range;

use zakuro_core::memory::{Memory, MemoryRegion, Permission};
use zakuro_core::plugin_exec::run_embedded_exe_loader;
use zakuro_core::plugin_memory::{
    find_free_guest_region, install_game_entry_hook, install_kernel_system_page,
    map_plugin_image, unmap_plugin_image, KernelProcessInfo, KernelSegmentInfo,
    PluginHeaderConfig,
};
use zakuro_core::services::{fs, plg_ldr};
use zakuro_core::System;

const MAGIC_V1: u64 = 0x3130_3030_2458_4733;
const MAGIC_V2: u64 = 0x3230_3030_2458_4733;
const MAGIC_V3: u64 = 0x3330_3030_2458_4733;
const HEADER_V2_SIZE: usize = 0x94;
const HEADER_V3_SIZE: usize = 0x9c;
const INFO_OFFSET: usize = 0x10;
const EXECUTABLE_OFFSET: usize = 0x58;
const TARGETS_OFFSET: usize = 0x80;
const SYMBOLS_OFFSET: usize = 0x88;
const BUILTIN_DATA_OFFSET: usize = 0x94;
const EMBEDDED_FUNCTION_WORDS: usize = 32;
const EMBEDDED_FUNCTION_SIZE: usize = EMBEDDED_FUNCTION_WORDS * 4;
const ARM_NOP: u32 = 0xE320_F000;
const LUMA_PLUGIN_HEADER_SIZE: u32 = 0x100;
const LUMA_PLUGIN_PAGE_RESERVE: u32 = 0x1000;
const MEMORY_REGION_BYTES: [u32; 4] = [
    // The framework partitions its loader heap by size: with a 5 MiB
    // block its texture pool lands at heap offset ~0x120000, inside the
    // range dlmalloc's frontier reaches during init, and the two
    // allocators overwrite each other's chunks. A 10 MiB block moves the
    // pool far above the init frontier. Luma supports this block size
    // (it is the table's own index 2), so use it for the default index.
    10 * 1024 * 1024,
    2 * 1024 * 1024,
    10 * 1024 * 1024,
    5 * 1024 * 1024,
];

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum FormatVersion {
    V1,
    V2,
    V3,
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct FileRange {
    pub offset: u32,
    // For target_title_ids the header stores a count, not a byte length.
    pub size: u32,
}

impl FileRange {
    fn checked(&self, file_len: usize) -> Result<Range<usize>, ParseError> {
        let start = self.offset as usize;
        let end = start.checked_add(self.size as usize).ok_or(ParseError::RangeOverflow)?;
        if end > file_len {
            return Err(ParseError::RangeOutOfBounds);
        }
        Ok(start..end)
    }

    fn checked_counted_u32(&self, file_len: usize) -> Result<Range<usize>, ParseError> {
        let byte_len = self.size.checked_mul(4).ok_or(ParseError::RangeOverflow)?;
        Self { offset: self.offset, size: byte_len }.checked(file_len)
    }
}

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

impl PluginInfo {
    pub fn memory_region_index(&self) -> usize {
        ((self.flags >> 2) & 3) as usize
    }

    pub fn memory_region_bytes(&self) -> u32 {
        MEMORY_REGION_BYTES[self.memory_region_index()]
    }

    // 0 = console, 1 = emulator-only, 2 = console + emulator.
    pub fn compatibility(&self) -> u32 {
        (self.flags >> 4) & 3
    }

    pub fn events_self_managed(&self) -> bool { self.flags & (1 << 6) != 0 }
    pub fn swap_not_needed(&self) -> bool { self.flags & (1 << 7) != 0 }
    pub fn use_private_memory(&self) -> bool { self.flags & (1 << 8) != 0 }
    pub fn allow_homebrew_load(&self) -> bool { self.flags & (1 << 9) != 0 }
    pub fn has_embedded_exe_load_function(&self) -> bool { self.flags & 1 != 0 }
    pub fn has_embedded_swap_functions(&self) -> bool { self.flags & 2 != 0 }
}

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
        self.code.size.checked_add(self.rodata.size)
            .and_then(|n| n.checked_add(self.data.size))
            .ok_or(ParseError::RangeOverflow)
    }

    pub fn image_size(&self) -> Result<u32, ParseError> {
        self.file_size()?.checked_add(self.bss_size).ok_or(ParseError::RangeOverflow)
    }

    /// Luma3DS's page-rounded executable allocation, including its 0x100-byte
    /// PluginHeader and one 0x1000-byte guard/reserve page.
    pub fn required_memory_bytes(&self) -> Result<u32, ParseError> {
        LUMA_PLUGIN_HEADER_SIZE
            .checked_add(self.image_size()?)
            // Match Luma exactly: add one page, then mask down. This advances
            // to the next page boundary even when the image ends on a boundary.
            .and_then(|n| n.checked_add(LUMA_PLUGIN_PAGE_RESERVE))
            .map(|n| n & !(LUMA_PLUGIN_PAGE_RESERVE - 1))
            .ok_or(ParseError::RangeOverflow)
    }
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct PluginHeader {
    pub version: FormatVersion,
    /// Exact 32-bit version field copied into Luma's guest PluginHeader.
    pub api_version: u32,
    pub header_size: u16,
    pub info: PluginInfo,
    pub executable: Executable,
    pub target_title_ids: FileRange,
    pub symbol_count: u32,
    pub symbol_table_offset: u32,
    pub symbol_name_table_offset: u32,
    pub built_in_data: FileRange,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum ParseError {
    TooShort,
    BadMagic,
    InvalidHeaderSize,
    /// V1 can be parsed, but its legacy game-entry ABI is not wired to the current runtime.
    LegacyV1ExecutionUnsupported,
    LegacyV1PatternNotFound,
    LegacyV1PatternAmbiguous,
    LegacyV1InvalidKernelBranch,
    LegacyV1BranchOutOfRange,
    LegacyV1PatchRangeInvalid,
    RangeOverflow,
    RangeOutOfBounds,
    InvalidSegmentLayout,
    InvalidEmbeddedFunctionOffset,
    InvalidEmbeddedFunction,
    UnsupportedCompatibility,
    ConsoleOnlyPlugin,
    HomebrewNotAllowed,
    IncompatibleTitle,
    PluginTooLarge,
    ExecutableLoadChecksumMismatch,
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct PreparedPlugin {
    pub header: PluginHeader,
    pub author: String,
    pub title: String,
    pub summary: String,
    pub description: String,
    pub target_title_ids: Vec<u32>,
    pub code: Vec<u8>,
    pub rodata: Vec<u8>,
    pub data: Vec<u8>,
    pub bss_size: u32,
    pub built_in_data: Vec<u8>,
    pub embedded_exe_load_function: Option<[u32; EMBEDDED_FUNCTION_WORDS]>,
    pub embedded_swap_save_function: Option<[u32; EMBEDDED_FUNCTION_WORDS]>,
    pub embedded_swap_load_function: Option<[u32; EMBEDDED_FUNCTION_WORDS]>,
    pub memory_region_bytes: u32,
    /// Raw Luma memory-region-size selector (0..=3). This is not itself a
    /// PhysicalMemory::MemoryRegion value; keep the format selector distinct.
    pub memory_region_index: usize,
    pub requires_external_exe_load_function: bool,
}

/// Luma3DS's conventional guest virtual addresses. The plugin header occupies
/// the first 0x100 bytes; the executable image begins immediately after it.
pub const PLUGIN_HEADER_ADDRESS: u32 = 0x0700_0000;
pub const PLUGIN_ENTRY_ADDRESS: u32 = 0x0700_0100;

/// A bounded, zero-filled staging image for the Luma executable-load routine.
///
/// This is deliberately NOT marked executable: 3GX uses a custom ARM loader
/// function (not generic ELF relocations) to process the contiguous image and
/// verify its checksum. A runtime must execute that function in guest ARM
/// context before calling PLUGIN_ENTRY_ADDRESS.
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct PluginStagingImage {
    pub bytes: Vec<u8>,
    pub code: Range<usize>,
    pub rodata: Range<usize>,
    pub data: Range<usize>,
    pub bss: Range<usize>,
    pub required_memory_bytes: u32,
    /// Original 2-bit Luma memory-size selector, not a physical allocator region.
    pub memory_region_index: usize,
    pub plugin_header_address: u32,
    pub executable_address: u32,
    pub plugin_entry_address: u32,
    pub embedded_exe_load_function: Option<[u32; EMBEDDED_FUNCTION_WORDS]>,
    pub external_exe_load_required: bool,
}

/// Assemble the file-backed segments and zero-filled BSS into the memory layout
/// consumed by the Luma executable-load routine. This only stages bytes; it
/// does not perform relocations, run ARM code, map guest memory, or install hooks.
pub fn build_staging_image(plugin: &PreparedPlugin) -> Result<PluginStagingImage, ParseError> {
    let header_size = LUMA_PLUGIN_HEADER_SIZE as usize;
    let code_start = header_size;
    let code_end = code_start.checked_add(plugin.code.len()).ok_or(ParseError::RangeOverflow)?;
    let rodata_end = code_end.checked_add(plugin.rodata.len()).ok_or(ParseError::RangeOverflow)?;
    let data_end = rodata_end.checked_add(plugin.data.len()).ok_or(ParseError::RangeOverflow)?;
    let bss_end = data_end.checked_add(plugin.bss_size as usize).ok_or(ParseError::RangeOverflow)?;
    let required = plugin.header.executable.required_memory_bytes()? as usize;
    if bss_end > required || required > plugin.memory_region_bytes as usize {
        return Err(ParseError::PluginTooLarge);
    }

    let mut bytes = vec![0u8; required];
    bytes[code_start..code_end].copy_from_slice(&plugin.code);
    bytes[code_end..rodata_end].copy_from_slice(&plugin.rodata);
    bytes[rodata_end..data_end].copy_from_slice(&plugin.data);
    // BSS and the remaining reserve are already zero-filled.

    Ok(PluginStagingImage {
        bytes,
        code: code_start..code_end,
        rodata: code_end..rodata_end,
        data: rodata_end..data_end,
        bss: data_end..bss_end,
        required_memory_bytes: required as u32,
        memory_region_index: plugin.header.info.memory_region_index(),
        plugin_header_address: PLUGIN_HEADER_ADDRESS,
        executable_address: PLUGIN_ENTRY_ADDRESS,
        plugin_entry_address: PLUGIN_ENTRY_ADDRESS,
        embedded_exe_load_function: plugin.embedded_exe_load_function,
        external_exe_load_required: plugin.requires_external_exe_load_function,
    })
}

/// Inputs needed to invoke Luma's embedded executable-load routine.
///
/// Luma calls the routine as loadExeFunc(image_start, image_end, args_ptr).
/// The routine's r0 return value is compared directly with the header's
/// exe_load_checksum; this is not a generic CRC computed by the emulator.
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct EmbeddedExecutableLoadCall {
    pub routine_address: u32,
    pub routine_words: [u32; EMBEDDED_FUNCTION_WORDS],
    pub args_address: u32,
    pub args: [u32; 4],
    pub call_registers: [u32; 4],
    pub expected_checksum: u32,
}

/// Build the exact guest-call parameters for an embedded Luma loader routine.
///
/// The caller must map the 32-word routine at routine_address, write args to
/// args_address, and map the staging image at its conventional guest address
/// before calling Zakuro's bounded ARM executor.
pub fn build_embedded_executable_load_call(
    plugin: &PreparedPlugin,
    staging: &PluginStagingImage,
    routine_address: u32,
    args_address: u32,
) -> Result<EmbeddedExecutableLoadCall, ParseError> {
    let routine_words = staging
        .embedded_exe_load_function
        .ok_or(ParseError::InvalidEmbeddedFunction)?;
    if routine_address == 0 || routine_address & 3 != 0
        || args_address == 0 || args_address & 3 != 0
    {
        return Err(ParseError::InvalidEmbeddedFunctionOffset);
    }
    let file_size = plugin.header.executable.file_size()?;
    let image_end = staging.executable_address
        .checked_add(file_size)
        .ok_or(ParseError::RangeOverflow)?;
    Ok(EmbeddedExecutableLoadCall {
        routine_address,
        routine_words,
        args_address,
        args: plugin.header.info.built_in_load_exe_args,
        call_registers: [
            staging.executable_address,
            image_end,
            args_address,
            0,
        ],
        expected_checksum: plugin.header.info.exe_load_checksum,
    })
}

/// Validate the checksum returned in r0 by the guest executable-load routine.
pub fn verify_executable_load_checksum(
    call: &EmbeddedExecutableLoadCall,
    returned_checksum: u32,
) -> Result<(), ParseError> {
    if returned_checksum == call.expected_checksum {
        Ok(())
    } else {
        Err(ParseError::ExecutableLoadChecksumMismatch)
    }
}

fn u16_at(bytes: &[u8], offset: usize) -> Result<u16, ParseError> {
    let end = offset.checked_add(2).ok_or(ParseError::RangeOverflow)?;
    let b = bytes.get(offset..end).ok_or(ParseError::TooShort)?;
    Ok(u16::from_le_bytes([b[0], b[1]]))
}

fn u32_at(bytes: &[u8], offset: usize) -> Result<u32, ParseError> {
    let end = offset.checked_add(4).ok_or(ParseError::RangeOverflow)?;
    let b = bytes.get(offset..end).ok_or(ParseError::TooShort)?;
    Ok(u32::from_le_bytes([b[0], b[1], b[2], b[3]]))
}

fn read_range_pair(bytes: &[u8], offset: usize) -> Result<FileRange, ParseError> {
    Ok(FileRange {
        size: u32_at(bytes, offset)?,
        offset: u32_at(bytes, offset + 4)?,
    })
}

fn file_string(bytes: &[u8], range: &FileRange) -> Result<String, ParseError> {
    if range.size == 0 {
        return Ok(String::new());
    }
    let slice = &bytes[range.checked(bytes.len())?];
    let end = slice.iter().position(|&byte| byte == 0).unwrap_or(slice.len());
    Ok(String::from_utf8_lossy(&slice[..end]).into_owned())
}

fn read_embedded_function(
    bytes: &[u8],
    offset: u32,
) -> Result<[u32; EMBEDDED_FUNCTION_WORDS], ParseError> {
    let range = FileRange { offset, size: EMBEDDED_FUNCTION_SIZE as u32 }
        .checked(bytes.len())
        .map_err(|_| ParseError::InvalidEmbeddedFunctionOffset)?;
    let mut words = [0u32; EMBEDDED_FUNCTION_WORDS];
    for (index, word) in words.iter_mut().enumerate() {
        *word = u32_at(bytes, range.start + index * 4)?;
    }
    if !words.contains(&ARM_NOP) {
        return Err(ParseError::InvalidEmbeddedFunction);
    }
    Ok(words)
}

/// Parse the legacy packed 3GX v1 header.
///
/// V1 stores file offsets in fields that were pointer-typed in the original
/// 32-bit 3DS loader. Its executable is a single code blob; it has no v2/v3
/// segment descriptors, compatibility flags, or embedded loader descriptors.
fn parse_v1_header(bytes: &[u8]) -> Result<PluginHeader, ParseError> {
    const HEADER_SIZE: usize = 0x3c;
    if bytes.len() < HEADER_SIZE {
        return Err(ParseError::TooShort);
    }
    let api_version = u32_at(bytes, 8)?;
    let executable = Executable {
        code: FileRange { offset: u32_at(bytes, 16)?, size: u32_at(bytes, 12)? },
        rodata: FileRange { offset: 0, size: 0 },
        data: FileRange { offset: 0, size: 0 },
        bss_size: 0,
        exe_load_func_offset: 0,
        swap_save_func_offset: 0,
        swap_load_func_offset: 0,
    };
    if executable.code.size != 0 {
        executable.code.checked(bytes.len())?;
    }
    let info = PluginInfo {
        author: read_range_pair(bytes, 20)?,
        title: read_range_pair(bytes, 28)?,
        summary: read_range_pair(bytes, 36)?,
        description: read_range_pair(bytes, 44)?,
        // V1 has no flags word. Keep all v2/v3-only flags clear.
        flags: 0,
        exe_load_checksum: 0,
        built_in_load_exe_args: [0; 4],
        built_in_swap_save_load_args: [0; 4],
    };
    for range in [&info.author, &info.title, &info.summary, &info.description] {
        if range.size != 0 {
            range.checked(bytes.len())?;
        }
    }
    let target_title_ids = FileRange {
        size: u32_at(bytes, 52)?,
        offset: u32_at(bytes, 56)?,
    };
    if target_title_ids.size != 0 {
        target_title_ids.checked_counted_u32(bytes.len())?;
    }
    Ok(PluginHeader {
        version: FormatVersion::V1,
        api_version,
        header_size: HEADER_SIZE as u16,
        info,
        executable,
        target_title_ids,
        symbol_count: 0,
        symbol_table_offset: 0,
        symbol_name_table_offset: 0,
        built_in_data: FileRange { offset: 0, size: 0 },
    })
}


/// Convert the legacy Nanquitas 3GX v1 ABI into the v2 container and startup
/// glue expected by the current Luma-shaped runtime. This is deliberately
/// signature-gated: unknown v1 binaries are rejected rather than patched
/// using guessed offsets.
fn convert_legacy_v1(bytes: &[u8]) -> Result<Vec<u8>, ParseError> {
    const PLG_LDR_FETCH_EVENT: [u32; 9] = [
        0xE59F3018, 0xE5932008, 0xE1920F9F, 0xE1823F90, 0xE6EF3073,
        0xE3530000, 0x1AFFFFFA, 0xE12FFF1E, 0,
    ];
    const PLG_LDR_REPLY: [u32; 46] = [
        0xE92D40F7, 0xE3A03000, 0xE1A04000, 0xE59F50A0, 0xE595100C,
        0xE1912F9F, 0xE1812F93, 0xE6EF2072, 0xE3520000, 0x1AFFFFFA,
        0xE3540002, 0xCA000007, 0xE5951008, 0xE1913F9F, 0xE1813F92,
        0xE6EF3073, 0xE3530000, 0x1AFFFFFA, 0xE28DD00C, 0xE8BD80F0,
        0xE3A06000, 0xE3A07000, 0xE3A03001, 0xE1CD60F0, 0xE5950004,
        0, 0xE3540003, 0x1A00000D, 0xE3E02000, 0xE5951008,
        0xE1913F9F, 0xE1813F92, 0xE6EF3073, 0xE3530000, 0x1AFFFFFA,
        0xE3A06000, 0xE3A07000, 0xE3A02001, 0xE1CD60F0, 0xE5950004,
        0, 0xEAFFFFE7, 0xE3540004, 0x1AFFFFE5, 0xEF000009, 0,
    ];
    const PLG_LDR_INIT: [u32; 22] = [
        0xE92D4070, 0xEE1D5F70, 0xE59F403C, 0xE28F103C, 0xE1A00004,
        0, 0xE3A03809, 0xE5940000, 0xE5853080, 0xEF000032, 0xE3500000,
        0xA595308C, 0xA5843004, 0xE3A03407, 0xE5932018, 0xE5842008,
        0xE593301C, 0xE584300C, 0xE8BD8070, 0, 0x3A676C70, 0x0072646C,
    ];
    const INIT_EX: [u32; 5] = [0xE52DE004, 0, 0, 0, 0xE49DF004];
    const CONVERT_HEADER: [u32; 4] = [0xE3A03407, 0xE5932014, 0xE5832018, 0xE12FFF1E];
    const DATA_WORDS: [u32; 4] = [0; 4];
    const LEGACY_CODE_VA: u32 = 0x0700_0100;

    const LOOP_PATTERN: [(u32, u32); 16] = [
        (0xE59D3014, 0), (0xE1CD80F0, 0), (0xE58D3038, 0), (0xE59D3018, 0),
        (0xE3A02002, 0), (0xE58D303C, 0), (0xE1A01004, 0), (0xE3A03000, 0),
        (0xE28D0020, 0), (0xE58D5020, 0), (0xEB000000, 0x00FF_FFFF),
        (0xE59D3020, 0), (0xE3530000, 0), (0x1A00000B, 0),
        (0xEB000000, 0x00FF_FFFF), (0xEAFFFFEF, 0),
    ];
    const ARBITRATE_PATTERN: [(u32, u32); 6] = [
        (0xE92D0030, 0), (0xE59D4008, 0), (0xE59D500C, 0),
        (0xEF000022, 0), (0xE8BD0030, 0), (0xE12FFF1E, 0),
    ];
    const CONNECT_PATTERN: [(u32, u32); 5] = [
        (0xE52D0004, 0), (0xEF00002D, 0), (0xE49D3004, 0),
        (0xE5831000, 0), (0xE12FFF1E, 0),
    ];

    fn put_u32(out: &mut [u8], offset: usize, value: u32) -> Result<(), ParseError> {
        let end = offset.checked_add(4).ok_or(ParseError::RangeOverflow)?;
        let dst = out.get_mut(offset..end).ok_or(ParseError::RangeOutOfBounds)?;
        dst.copy_from_slice(&value.to_le_bytes());
        Ok(())
    }
    fn append_words(out: &mut Vec<u8>, words: &[u32]) {
        for word in words {
            out.extend_from_slice(&word.to_le_bytes());
        }
    }
    fn append_range(
        out: &mut Vec<u8>,
        source: &[u8],
        range: &FileRange,
    ) -> Result<(u32, u32), ParseError> {
        let bytes_range = range.checked(source.len())?;
        let offset = u32::try_from(out.len()).map_err(|_| ParseError::RangeOverflow)?;
        out.extend_from_slice(&source[bytes_range]);
        Ok((range.size, offset))
    }
    fn find_unique_pattern(
        bytes: &[u8],
        code: &Range<usize>,
        pattern: &[(u32, u32)],
    ) -> Result<usize, ParseError> {
        let pattern_bytes = pattern.len().checked_mul(4).ok_or(ParseError::RangeOverflow)?;
        let last = code.end.checked_sub(pattern_bytes).ok_or(ParseError::LegacyV1PatternNotFound)?;
        let mut found = None;
        for offset in (code.start..=last).step_by(4) {
            let mut matches = true;
            for (index, (expected, mask)) in pattern.iter().enumerate() {
                let actual = u32_at(bytes, offset + index * 4)?;
                if (actual & !*mask) != (*expected & !*mask) {
                    matches = false;
                    break;
                }
            }
            if matches {
                if found.is_some() {
                    return Err(ParseError::LegacyV1PatternAmbiguous);
                }
                found = Some(offset);
            }
        }
        found.ok_or(ParseError::LegacyV1PatternNotFound)
    }
    fn offset_to_va(code_offset: usize, offset: usize) -> Result<u32, ParseError> {
        let relative = offset.checked_sub(code_offset).ok_or(ParseError::LegacyV1PatchRangeInvalid)?;
        LEGACY_CODE_VA.checked_add(u32::try_from(relative).map_err(|_| ParseError::RangeOverflow)?)
            .ok_or(ParseError::RangeOverflow)
    }
    fn branch_arm(from: u32, to: u32) -> Result<u32, ParseError> {
        let delta = to as i64 - (from as i64 + 8);
        if delta & 3 != 0 || delta < -0x0200_0000 || delta > 0x01FF_FFFC {
            return Err(ParseError::LegacyV1BranchOutOfRange);
        }
        Ok(0xEB00_0000 | (((delta >> 2) as u32) & 0x00FF_FFFF))
    }
    fn decode_branch(from: u32, instruction: u32) -> Result<u32, ParseError> {
        if ((instruction >> 26) & 3) != 2 || (instruction & (1 << 25)) == 0 {
            return Err(ParseError::LegacyV1InvalidKernelBranch);
        }
        let imm24 = ((instruction & 0x00FF_FFFF) as i32) << 8 >> 8;
        let target = from as i64 + 8 + ((imm24 as i64) << 2);
        u32::try_from(target).map_err(|_| ParseError::LegacyV1InvalidKernelBranch)
    }

    let header = parse_v1_header(bytes)?;
    if header.executable.code.size == 0 || header.executable.code.offset & 3 != 0 {
        return Err(ParseError::LegacyV1PatchRangeInvalid);
    }
    let original_code = header.executable.code.checked(bytes.len())?;
    let code_len = original_code.len();
    let code_end = original_code.end;
    let mut out = vec![0u8; HEADER_V2_SIZE];
    out[0..8].copy_from_slice(&MAGIC_V2.to_le_bytes());

    // The legacy converter wrote title, author, summary, description, then TIDs.
    let title = append_range(&mut out, bytes, &header.info.title)?;
    let author = append_range(&mut out, bytes, &header.info.author)?;
    let summary = append_range(&mut out, bytes, &header.info.summary)?;
    let description = append_range(&mut out, bytes, &header.info.description)?;
    let target_range = header.target_title_ids.checked_counted_u32(bytes.len())?;
    let targets_offset = u32::try_from(out.len()).map_err(|_| ParseError::RangeOverflow)?;
    out.extend_from_slice(&bytes[target_range]);

    // Legacy v1 has no executable-load or swap callbacks. Supply the old
    // converter's zero-checksum loader and no-op swap routines.
    let loader_offset = u32::try_from(out.len()).map_err(|_| ParseError::RangeOverflow)?;
    append_words(&mut out, &[0xE3A00000, ARM_NOP]);
    let padding = 16 - (out.len() & 15);
    out.resize(out.len().checked_add(padding).ok_or(ParseError::RangeOverflow)?, 0);
    let code_offset = out.len();
    out.extend_from_slice(&bytes[original_code.clone()]);

    let data_offset = out.len();
    append_words(&mut out, &DATA_WORDS);
    let fetch_offset = out.len();
    append_words(&mut out, &PLG_LDR_FETCH_EVENT);
    let reply_offset = out.len();
    append_words(&mut out, &PLG_LDR_REPLY);
    let init_offset = out.len();
    append_words(&mut out, &PLG_LDR_INIT);
    let init_ex_offset = out.len();
    append_words(&mut out, &INIT_EX);
    let convert_header_offset = out.len();
    append_words(&mut out, &CONVERT_HEADER);

    let added_code_bytes = out.len().checked_sub(code_offset + code_len)
        .ok_or(ParseError::RangeOverflow)?;
    let converted_code_size = code_len.checked_add(added_code_bytes)
        .ok_or(ParseError::RangeOverflow)?;
    let code_offset_u32 = u32::try_from(code_offset).map_err(|_| ParseError::RangeOverflow)?;
    let code_size_u32 = u32::try_from(converted_code_size).map_err(|_| ParseError::RangeOverflow)?;
    let rodata_offset = code_offset.checked_add(converted_code_size)
        .ok_or(ParseError::RangeOverflow)?;
    let rodata_offset_u32 = u32::try_from(rodata_offset).map_err(|_| ParseError::RangeOverflow)?;
    let loader_offset_u32 = loader_offset;

    // Build a v2 header. Compatibility=2 means console + emulator; v1 had no
    // compatibility bit and must not become console-only by default.
    put_u32(&mut out, 8, header.api_version)?;
    put_u32(&mut out, 0x10, author.0)?;
    put_u32(&mut out, 0x14, author.1)?;
    put_u32(&mut out, 0x18, title.0)?;
    put_u32(&mut out, 0x1C, title.1)?;
    put_u32(&mut out, 0x20, summary.0)?;
    put_u32(&mut out, 0x24, summary.1)?;
    put_u32(&mut out, 0x28, description.0)?;
    put_u32(&mut out, 0x2C, description.1)?;
    put_u32(&mut out, 0x30, 0x03 | (2 << 4))?;
    put_u32(&mut out, 0x34, 0)?;
    put_u32(&mut out, 0x58, code_offset_u32)?;
    put_u32(&mut out, 0x5C, rodata_offset_u32)?;
    put_u32(&mut out, 0x60, rodata_offset_u32)?;
    put_u32(&mut out, 0x64, code_size_u32)?;
    put_u32(&mut out, 0x68, 0)?;
    put_u32(&mut out, 0x6C, 0)?;
    put_u32(&mut out, 0x70, 0)?;
    put_u32(&mut out, 0x74, loader_offset_u32)?;
    put_u32(&mut out, 0x78, loader_offset_u32)?;
    put_u32(&mut out, 0x7C, loader_offset_u32)?;
    put_u32(&mut out, 0x80, header.target_title_ids.size)?;
    put_u32(&mut out, 0x84, targets_offset)?;

    let code_range = code_offset..code_offset + code_len;
    let loop_offset = find_unique_pattern(&out, &code_range, &LOOP_PATTERN)?;
    let arbitrate_offset = find_unique_pattern(&out, &code_range, &ARBITRATE_PATTERN)?;
    let connect_offset = find_unique_pattern(&out, &code_range, &CONNECT_PATTERN)?;
    let kernel_init_offset = loop_offset.checked_sub(181 * 4)
        .ok_or(ParseError::LegacyV1PatchRangeInvalid)?;
    let exit_offset = loop_offset.checked_add(44 * 4).ok_or(ParseError::RangeOverflow)?;
    for start in [kernel_init_offset, loop_offset, exit_offset] {
        let end = start.checked_add(4096).ok_or(ParseError::RangeOverflow)?;
        if start < code_range.start || end > code_range.end {
            return Err(ParseError::LegacyV1PatchRangeInvalid);
        }
    }

    let kernel_init_va = offset_to_va(code_offset, kernel_init_offset)?;
    let original_kernel_init = u32_at(&out, kernel_init_offset)?;
    let kernel_init_target = decode_branch(kernel_init_va, original_kernel_init)?;
    let code_start_va = LEGACY_CODE_VA;
    let code_end_va = code_start_va.checked_add(u32::try_from(code_len).map_err(|_| ParseError::RangeOverflow)?)
        .ok_or(ParseError::RangeOverflow)?;
    if kernel_init_target < code_start_va || kernel_init_target >= code_end_va {
        return Err(ParseError::LegacyV1InvalidKernelBranch);
    }

    let data_va = offset_to_va(code_offset, data_offset)?;
    let fetch_va = offset_to_va(code_offset, fetch_offset)?;
    let reply_va = offset_to_va(code_offset, reply_offset)?;
    let init_va = offset_to_va(code_offset, init_offset)?;
    let init_ex_va = offset_to_va(code_offset, init_ex_offset)?;
    let convert_header_va = offset_to_va(code_offset, convert_header_offset)?;
    let arbitrate_va = offset_to_va(code_offset, arbitrate_offset)?;
    let connect_va = offset_to_va(code_offset, connect_offset)?;

    put_u32(&mut out, init_offset + 5 * 4,
        branch_arm(offset_to_va(code_offset, init_offset + 5 * 4)?, connect_va)?)?;
    put_u32(&mut out, init_offset + 19 * 4, data_va)?;
    put_u32(&mut out, fetch_offset + 8 * 4, data_va)?;
    put_u32(&mut out, reply_offset + 25 * 4,
        branch_arm(offset_to_va(code_offset, reply_offset + 25 * 4)?, arbitrate_va)?)?;
    put_u32(&mut out, reply_offset + 40 * 4,
        branch_arm(offset_to_va(code_offset, reply_offset + 40 * 4)?, arbitrate_va)?)?;
    put_u32(&mut out, reply_offset + 45 * 4, data_va)?;

    put_u32(&mut out, kernel_init_offset, branch_arm(kernel_init_va, init_ex_va)?)?;
    put_u32(&mut out, init_ex_offset + 1 * 4,
        branch_arm(init_ex_va + 4, kernel_init_target)?)?;
    put_u32(&mut out, init_ex_offset + 2 * 4,
        branch_arm(init_ex_va + 8, init_va)?)?;
    put_u32(&mut out, init_ex_offset + 3 * 4,
        branch_arm(init_ex_va + 12, convert_header_va)?)?;

    let loop_va = offset_to_va(code_offset, loop_offset)?;
    let loop_words = [
        0xE59D0014, 0xE59F20AC, 0xE3A03000, 0xEF000024,
        0xE59F50A4, 0xE1500005, 0x1A000006,
        branch_arm(loop_va + 7 * 4, fetch_va)?,
        0xE3500004, 0x0A00000F,
        branch_arm(loop_va + 10 * 4, reply_va)?,
        0xEAFFFFF3, 0xE320F000, 0xE320F000,
    ];
    for (index, word) in loop_words.iter().enumerate() {
        put_u32(&mut out, loop_offset + index * 4, *word)?;
    }
    let exit_va = offset_to_va(code_offset, exit_offset)?;
    let exit_words = [
        0xE3A00004,
        branch_arm(exit_va + 4, reply_va)?,
        0x05F5E100,
        0x09401BFE,
    ];
    for (index, word) in exit_words.iter().enumerate() {
        put_u32(&mut out, exit_offset + index * 4, *word)?;
    }

    Ok(out)
}

/// Parse a 3GX v1/v2/v3 header and validate every known file-backed range.
///
/// V1 has a packed 0x3c-byte header with a single code range. V2 uses a
/// 0x94-byte header and starts its info block at 0x10. V3 adds built-in data.
pub fn parse_header(bytes: &[u8]) -> Result<PluginHeader, ParseError> {
    if bytes.len() < 8 {
        return Err(ParseError::TooShort);
    }
    let magic = u64::from_le_bytes(bytes[0..8].try_into().map_err(|_| ParseError::TooShort)?);
    if magic == MAGIC_V1 {
        return parse_v1_header(bytes);
    }
    if bytes.len() < 16 {
        return Err(ParseError::TooShort);
    }
    let version = match magic {
        MAGIC_V2 => FormatVersion::V2,
        MAGIC_V3 => FormatVersion::V3,
        _ => return Err(ParseError::BadMagic),
    };

    let api_version = u32_at(bytes, 8)?;
    let declared_header_size = match version {
        FormatVersion::V1 => return parse_v1_header(bytes),
        FormatVersion::V2 => HEADER_V2_SIZE as u16,
        FormatVersion::V3 => u16_at(bytes, 12)?,
    };
    let minimum_header_size = match version {
        FormatVersion::V1 => 0x3c,
        FormatVersion::V2 => HEADER_V2_SIZE,
        FormatVersion::V3 => HEADER_V3_SIZE,
    };
    if (declared_header_size as usize) < minimum_header_size
        || (declared_header_size as usize) > bytes.len()
    {
        return Err(ParseError::InvalidHeaderSize);
    }

    let mut normalized = [0u8; HEADER_V3_SIZE];
    match version {
        FormatVersion::V1 => return parse_v1_header(bytes),
        FormatVersion::V2 => {
            // V2 keeps PluginInfo and executable metadata at the same absolute
            // offsets as V3. Its word at 0x0c is reserved (not headerSize), and
            // V2 ends at 0x94 without the V3 built-in-data descriptor.
            normalized[..12].copy_from_slice(&bytes[..12]);
            normalized[12..14].copy_from_slice(&declared_header_size.to_le_bytes());
            normalized[16..HEADER_V2_SIZE]
                .copy_from_slice(&bytes[16..HEADER_V2_SIZE]);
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

    for range in [&info.author, &info.title, &info.summary, &info.description] {
        if range.size != 0 {
            range.checked(bytes.len())?;
        }
    }
    if target_title_ids.size != 0 {
        target_title_ids.checked_counted_u32(bytes.len())?;
    }

    let executable_file_size = executable.file_size()?;
    if executable_file_size != 0 {
        FileRange { offset: executable.code.offset, size: executable_file_size }
            .checked(bytes.len())?;
        let code_end = executable.code.offset.checked_add(executable.code.size)
            .ok_or(ParseError::RangeOverflow)?;
        let rodata_end = code_end.checked_add(executable.rodata.size)
            .ok_or(ParseError::RangeOverflow)?;
        if executable.rodata.offset != code_end || executable.data.offset != rodata_end {
            return Err(ParseError::InvalidSegmentLayout);
        }
    }
    executable.image_size()?;

    if built_in_data.size != 0 {
        built_in_data.checked(bytes.len())?;
    }
    if info.has_embedded_exe_load_function() {
        read_embedded_function(bytes, executable.exe_load_func_offset)?;
    }
    if info.has_embedded_swap_functions() {
        read_embedded_function(bytes, executable.swap_save_func_offset)?;
        read_embedded_function(bytes, executable.swap_load_func_offset)?;
    }

    // The symbol table's entry encoding is not used by Luma's segment-copy
    // path. Preserve its metadata until the exact symbol ABI is implemented.
    let _symbol_metadata = (symbol_count, symbol_table_offset, symbol_name_table_offset);

    Ok(PluginHeader {
        version,
        api_version,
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

/// Check title and compatibility flags, then materialize the file-backed image.
/// This does not map memory, execute ARM payloads, or install game hooks.
pub fn prepare_plugin(
    bytes: &[u8],
    title_id: u32,
    is_homebrew: bool,
) -> Result<PreparedPlugin, ParseError> {
    let converted_v1 = if parse_header(bytes)?.version == FormatVersion::V1 {
        Some(convert_legacy_v1(bytes)?)
    } else {
        None
    };
    let bytes = converted_v1.as_deref().unwrap_or(bytes);
    let header = parse_header(bytes)?;
    match header.info.compatibility() {
        // 0 is the author declaring the plugin console-only. The flag is
        // advisory metadata, not a property of the binary: load the plugin
        // anyway and let the log record that the declaration was
        // overridden. A plugin that truly needs console hardware will
        // misbehave on its own merits, the same as any other bad plugin.
        0 => log::warn!(
            "3GX: plugin declares itself console-only (compatibility 0); loading anyway"
        ),
        1 | 2 => {}
        _ => return Err(ParseError::UnsupportedCompatibility),
    }
    if is_homebrew && !header.info.allow_homebrew_load() {
        return Err(ParseError::HomebrewNotAllowed);
    }

    let target_range = header.target_title_ids.checked_counted_u32(bytes.len())?;
    let mut target_title_ids = Vec::with_capacity(header.target_title_ids.size as usize);
    for chunk in bytes[target_range].chunks_exact(4) {
        target_title_ids.push(u32::from_le_bytes([chunk[0], chunk[1], chunk[2], chunk[3]]));
    }
    if !target_title_ids.is_empty() && !target_title_ids.contains(&title_id) {
        return Err(ParseError::IncompatibleTitle);
    }

    let executable = &header.executable;
    let required_memory = executable.required_memory_bytes()?;
    if required_memory > header.info.memory_region_bytes() {
        return Err(ParseError::PluginTooLarge);
    }

    let code = executable.code.checked(bytes.len())?;
    let rodata = executable.rodata.checked(bytes.len())?;
    let data = executable.data.checked(bytes.len())?;
    let built_in_data = if header.built_in_data.size == 0 {
        Vec::new()
    } else {
        bytes[header.built_in_data.checked(bytes.len())?].to_vec()
    };

    let embedded_exe_load_function = if header.info.has_embedded_exe_load_function() {
        Some(read_embedded_function(bytes, executable.exe_load_func_offset)?)
    } else {
        None
    };
    let (embedded_swap_save_function, embedded_swap_load_function) =
        if header.info.has_embedded_swap_functions() {
            (
                Some(read_embedded_function(bytes, executable.swap_save_func_offset)?),
                Some(read_embedded_function(bytes, executable.swap_load_func_offset)?),
            )
        } else {
            (None, None)
        };

    let requires_external_exe_load_function = embedded_exe_load_function.is_none();
    Ok(PreparedPlugin {
        author: file_string(bytes, &header.info.author)?,
        title: file_string(bytes, &header.info.title)?,
        summary: file_string(bytes, &header.info.summary)?,
        description: file_string(bytes, &header.info.description)?,
        target_title_ids,
        code: bytes[code].to_vec(),
        rodata: bytes[rodata].to_vec(),
        data: bytes[data].to_vec(),
        bss_size: executable.bss_size,
        built_in_data,
        embedded_exe_load_function,
        embedded_swap_save_function,
        embedded_swap_load_function,
        memory_region_bytes: header.info.memory_region_bytes(),
        memory_region_index: header.info.memory_region_index(),
        requires_external_exe_load_function,
        header,
    })
}

/// Match Luma's PROCESSOP_SET_MMU_TO_RWX before the game-entry hook runs.
/// 3GX plugins commonly patch the game's executable pages; without write
/// permission those guest stores fault even though the hook itself was written
/// through the physical-memory path.
fn make_plugin_target_code_writable(memory: &mut Memory) -> usize {
    let mappings: Vec<_> = memory
        .mappings()
        .copied()
        .filter(|mapping| {
            mapping.permission.contains(Permission::EXECUTE)
                && !mapping.permission.contains(Permission::WRITE)
        })
        .collect();

    let changed = mappings.len();
    for mapping in mappings {
        memory.map(
            mapping.base,
            mapping.paddr,
            mapping.size,
            mapping.permission | Permission::WRITE,
            mapping.state,
        );
    }
    changed
}

/// The fake kernel objects' view of the running title, built from the
/// same exheader the loader mapped the code segments from, plus the
/// kernel's own process/thread ids.
fn kernel_process_info(system: &System) -> Option<KernelProcessInfo> {
    let title = system.title.as_ref()?;
    let exheader = &title.exheader;
    let segment = |info: &zakuro_fs::CodeSetInfo| KernelSegmentInfo {
        address: info.address,
        num_pages: info.num_pages,
    };
    let mut process_name = [0u8; 8];
    let name = exheader.title.as_bytes();
    let name_len = name.len().min(8);
    process_name[..name_len].copy_from_slice(&name[..name_len]);
    // .bss starts inside .data's last page; the RW total is the pages the
    // two span together, and at least the pages .data was mapped with.
    let rw_pages = exheader.data.num_pages.max(
        exheader
            .data
            .size
            .saturating_add(exheader.bss_size)
            .div_ceil(0x1000),
    );
    Some(KernelProcessInfo {
        title_id: system.kernel.program_id,
        process_id: system.kernel.process_id,
        thread_id: system
            .kernel
            .threads
            .first()
            .map_or(0, |thread| thread.guest_id),
        process_name,
        kernel_release_version: exheader.kernel_version,
        handle_table_size: exheader.handle_table_size as u16,
        main_thread_priority: exheader.main_thread_priority,
        text: segment(&exheader.text),
        rodata: segment(&exheader.rodata),
        data: segment(&exheader.data),
        rw_pages,
    })
}

/// Load one validated 3GX plugin into an already-created title.
///
/// The caller must run this on the same serial queue as zk_run_frame and
/// before the first emulated frame. This function does not build or use JIT
/// code: the embedded Luma ARM loader runs in a separate bounded CPU context.
#[no_mangle]
pub unsafe extern "C" fn zk_plugin_load(
    system: *mut c_void,
    data: *const u8,
    length: usize,
    path: *const c_char,
    is_homebrew: i32,
) -> i32 {
    if system.is_null() {
        super::set_last_error("zk_plugin_load: system handle is NULL");
        return -1;
    }
    if data.is_null() || length == 0 || length > 64 * 1024 * 1024 {
        super::set_last_error("zk_plugin_load: invalid 3GX data buffer");
        return -1;
    }

    // SAFETY: the C caller owns a readable buffer of length bytes for this
    // synchronous call. The system handle follows the same serial-queue
    // contract as every other zk_* function.
    let system = unsafe { &mut *(system as *mut System) };
    let bytes = unsafe { std::slice::from_raw_parts(data, length) };
    if !plg_ldr::plugin_loader_enabled(system) {
        super::set_last_error("The guest disabled the 3GX plugin loader");
        return -10;
    }
    if plg_ldr::plugin_already_loaded(system) {
        super::set_last_error("A 3GX plugin is already loaded for this title");
        return -9;
    }

    let plugin_path = if path.is_null() {
        "plugin.3gx".to_owned()
    } else {
        // SAFETY: path is a NUL-terminated string supplied by Swift.
        unsafe { CStr::from_ptr(path) }.to_string_lossy().into_owned()
    };
    if plugin_path.as_bytes().len() > 255 {
        super::set_last_error("3GX plugin path exceeds the Luma 255-byte path limit");
        return -1;
    }
    let magic = bytes.iter().take(8).map(|byte| format!("{byte:02X}")).collect::<Vec<_>>().join(" ");
    log::info!(
        "3GX input: path={} size={} header={}",
        plugin_path,
        bytes.len(),
        magic
    );
    let prepared = match prepare_plugin(bytes, system.kernel.program_id as u32, is_homebrew != 0) {
        Ok(plugin) => plugin,
        Err(error) => {
            super::set_last_error(format!("3GX validation failed: {error:?}"));
            return -2;
        }
    };
    // The plugin is told it lives at its Luma path on the SD card, so
    // make that folder real there: on a console the framework and the
    // plugin keep files beside the .3gx (cheat lists, per-plugin data),
    // and creating a file in a folder that does not exist would fail.
    if let Some(data_dir) = system.config.data_dir.as_deref() {
        if let Some((dir, _)) = plugin_path.rsplit_once('/') {
            let host_dir = std::path::Path::new(data_dir)
                .join("sdmc")
                .join(dir.trim_start_matches('/'));
            let _ = std::fs::create_dir_all(host_dir);
        }
    }
    let legacy_v1 = prepared.header.version == FormatVersion::V1;
    if !legacy_v1
        && (prepared.requires_external_exe_load_function
            || prepared.embedded_exe_load_function.is_none())
    {
        super::set_last_error(
            "This 3GX requires an external executable-load callback; only embedded Luma loaders are supported yet",
        );
        return -4;
    }
    let staging = match build_staging_image(&prepared) {
        Ok(image) => image,
        Err(error) => {
            super::set_last_error(format!("3GX staging failed: {error:?}"));
            return -3;
        }
    };

    let region = plg_ldr::selected_memory_region(system);
    let builtin_data = if prepared.built_in_data.is_empty() {
        (0, 0)
    } else {
        fs::create_memory_file_handle(
            system,
            format!("3GX built-in data: {plugin_path}"),
            prepared.built_in_data.clone(),
        )
    };
    let header_config = PluginHeaderConfig {
        version: prepared.header.api_version,
        is_default_plugin: plugin_path.rsplit('/').next().unwrap_or("").eq_ignore_ascii_case("default.3gx"),
        use_private_memory: prepared.header.info.use_private_memory(),
        builtin_data_file_handle: builtin_data.0,
        config: plg_ldr::plugin_config(system),
    };
    let plugin_memory = match map_plugin_image(
        &mut system.memory,
        region,
        prepared.memory_region_bytes,
        &staging.bytes,
        header_config,
    ) {
        Ok(memory) => memory,
        Err(error) => {
            if builtin_data.0 != 0 {
                fs::close_memory_file_handle(system, builtin_data.0, builtin_data.1);
            }
            super::set_last_error(format!("3GX memory mapping failed: {error:?}"));
            return -5;
        }
    };

    // CTRPF-style plugins read the kernel's per-core system page
    // (0xFFFF9000) during startup: its +0x04 word is the current KProcess,
    // whose code set describes this title's memory layout. Install the
    // emulated page before any plugin code runs. A failure only loses the
    // page, so log it and carry on with the load.
    match kernel_process_info(system) {
        Some(info) => match install_kernel_system_page(&mut system.memory, &info) {
            Ok(page) => log::info!(
                "3GX: kernel system page at {:#010x}, KProcess {:#010x}, KCodeSet {:#010x}",
                page.system_page_address,
                page.process_address,
                page.code_set_address
            ),
            Err(error) => log::warn!("3GX: kernel system page not installed: {error:?}"),
        },
        None => log::warn!("3GX: kernel system page not installed: no loaded title"),
    }

    // V1 has no embedded executable loader. Its code blob is copied into
    // the conventional 0x07000100 entry location and invoked by the same
    // game-entry hook used for later 3GX versions.
    if !legacy_v1 {
        let Some(scratch_base) = find_free_guest_region(&system.memory, 0x2000) else {
            unmap_plugin_image(&mut system.memory, plugin_memory);
            if builtin_data.0 != 0 {
                fs::close_memory_file_handle(system, builtin_data.0, builtin_data.1);
            }
            super::set_last_error("No free guest address range for the 3GX loader context");
            return -5;
        };
        let call = match build_embedded_executable_load_call(
            &prepared,
            &staging,
            scratch_base,
            scratch_base + 0x1000,
        ) {
            Ok(call) => call,
            Err(error) => {
                unmap_plugin_image(&mut system.memory, plugin_memory);
                if builtin_data.0 != 0 {
                    fs::close_memory_file_handle(system, builtin_data.0, builtin_data.1);
                }
                super::set_last_error(format!("3GX loader call setup failed: {error:?}"));
                return -6;
            }
        };
        let execution = run_embedded_exe_loader(
            &mut system.memory,
            MemoryRegion::Base,
            scratch_base,
            call.call_registers[0],
            call.call_registers[1],
            call.args,
            call.routine_words,
            2_000_000,
        );
        let result = match execution {
            Ok(result) => result,
            Err(error) => {
                unmap_plugin_image(&mut system.memory, plugin_memory);
                if builtin_data.0 != 0 {
                    fs::close_memory_file_handle(system, builtin_data.0, builtin_data.1);
                }
                super::set_last_error(format!("3GX ARM loader failed: {error:?}"));
                return -6;
            }
        };
        if let Err(error) = verify_executable_load_checksum(&call, result.r0) {
            unmap_plugin_image(&mut system.memory, plugin_memory);
            if builtin_data.0 != 0 {
                fs::close_memory_file_handle(system, builtin_data.0, builtin_data.1);
            }
            super::set_last_error(format!("3GX executable-load checksum mismatch: {error:?}"));
            return -7;
        }
    
    
    }

    // Luma sets the target process MMU to RWX before installing its hook.
    // The emulator has one guest address space, so apply the equivalent
    // permission change to executable mappings before the plugin starts.
    let writable_code_mappings = make_plugin_target_code_writable(&mut system.memory);
    log::info!(
        "3GX: enabled writes on {writable_code_mappings} executable mappings (Luma RWX mode)"
    );

    if let Err(error) = install_game_entry_hook(&mut system.memory, plugin_memory) {
        unmap_plugin_image(&mut system.memory, plugin_memory);
        if builtin_data.0 != 0 {
            fs::close_memory_file_handle(system, builtin_data.0, builtin_data.1);
        }
        super::set_last_error(format!("3GX game-entry hook failed: {error:?}"));
        return -8;
    }
    if let Some(library) = system.recompiled.as_mut() {
        let stale = library.check(&mut system.memory);
        if stale != 0 {
            log::info!("3GX entry hook invalidated {stale} AOT functions");
        }
    }
    plg_ldr::set_loaded_plugin(
        system,
        plugin_memory,
        plugin_path,
        builtin_data.0,
        builtin_data.1,
    );
    super::clear_last_error();
    0
}

#[cfg(test)]
mod tests {
    use super::*;

    fn minimal_v3() -> Vec<u8> {
        let mut bytes = vec![0u8; HEADER_V3_SIZE];
        bytes[0..8].copy_from_slice(&MAGIC_V3.to_le_bytes());
        bytes[8..12].copy_from_slice(&3u32.to_le_bytes());
        bytes[12..14].copy_from_slice(&(HEADER_V3_SIZE as u16).to_le_bytes());
        // Compatibility 2 (console + emulator) at the flags word; a zero
        // flags word declares the plugin console-only, which
        // prepare_plugin loads anyway (the declaration is advisory).
        bytes[INFO_OFFSET + 32..INFO_OFFSET + 36]
            .copy_from_slice(&(2u32 << 4).to_le_bytes());
        bytes
    }

    fn minimal_v2() -> Vec<u8> {
        let mut bytes = vec![0u8; HEADER_V2_SIZE];
        bytes[0..8].copy_from_slice(&MAGIC_V2.to_le_bytes());
        bytes[8..12].copy_from_slice(&2u32.to_le_bytes());
        bytes
    }

    #[test]
    fn executable_allocation_rounds_up_at_page_boundaries() {
        let executable = |code_size| Executable {
            code: FileRange { offset: 0, size: code_size },
            rodata: FileRange { offset: 0, size: 0 },
            data: FileRange { offset: 0, size: 0 },
            bss_size: 0,
            exe_load_func_offset: 0,
            swap_save_func_offset: 0,
            swap_load_func_offset: 0,
        };
        assert_eq!(executable(0).required_memory_bytes().unwrap(), 0x1000);
        assert_eq!(executable(0xF00).required_memory_bytes().unwrap(), 0x2000);
        assert_eq!(executable(0xF01).required_memory_bytes().unwrap(), 0x2000);
        assert_eq!(executable(0x1F00).required_memory_bytes().unwrap(), 0x3000);
    }

    fn minimal_v1() -> Vec<u8> {
        let mut bytes = vec![0u8; 0x40];
        bytes[0..8].copy_from_slice(&MAGIC_V1.to_le_bytes());
        bytes[8..12].copy_from_slice(&1u32.to_le_bytes());
        bytes[12..16].copy_from_slice(&4u32.to_le_bytes());
        bytes[16..20].copy_from_slice(&0x3cu32.to_le_bytes());
        bytes[0x3c..0x40].copy_from_slice(&[0x11, 0x22, 0x33, 0x44]);
        bytes
    }

    #[test]
    fn parses_legacy_v1_single_code_range() {
        let bytes = minimal_v1();
        let parsed = parse_header(&bytes).unwrap();
        assert_eq!(parsed.version, FormatVersion::V1);
        assert_eq!(parsed.api_version, 1);
        assert_eq!(parsed.header_size, 0x3c);
        assert_eq!(parsed.executable.code, FileRange { offset: 0x3c, size: 4 });
        assert_eq!(parsed.executable.rodata.size, 0);
        assert_eq!(parsed.target_title_ids.size, 0);
    }

    fn convertible_v1() -> Vec<u8> {
        let code_offset = 0x3cusize;
        let code_size = 0x3000usize;
        let mut bytes = vec![0u8; code_offset + code_size];
        bytes[0..8].copy_from_slice(&MAGIC_V1.to_le_bytes());
        bytes[8..12].copy_from_slice(&1u32.to_le_bytes());
        bytes[12..16].copy_from_slice(&(code_size as u32).to_le_bytes());
        bytes[16..20].copy_from_slice(&(code_offset as u32).to_le_bytes());

        let loop_pattern = [
            0xE59D3014, 0xE1CD80F0, 0xE58D3038, 0xE59D3018,
            0xE3A02002, 0xE58D303C, 0xE1A01004, 0xE3A03000,
            0xE28D0020, 0xE58D5020, 0xEB000000, 0xE59D3020,
            0xE3530000, 0x1A00000B, 0xEB000000, 0xEAFFFFEF,
        ];
        let arbitrate_pattern = [
            0xE92D0030, 0xE59D4008, 0xE59D500C,
            0xEF000022, 0xE8BD0030, 0xE12FFF1E,
        ];
        let connect_pattern = [
            0xE52D0004, 0xEF00002D, 0xE49D3004,
            0xE5831000, 0xE12FFF1E,
        ];
        let write_words = |dst: &mut [u8], offset: usize, words: &[u32]| {
            for (index, word) in words.iter().enumerate() {
                let start = offset + index * 4;
                dst[start..start + 4].copy_from_slice(&word.to_le_bytes());
            }
        };
        let loop_rel = 0x800usize;
        let kernel_init_rel = loop_rel - 181 * 4;
        let from = 0x0700_0100u32 + kernel_init_rel as u32;
        let to = 0x0700_0100u32 + 0x2000;
        let branch_delta = to as i64 - (from as i64 + 8);
        let branch = 0xEB00_0000 | (((branch_delta >> 2) as u32) & 0x00FF_FFFF);
        bytes[code_offset + kernel_init_rel..code_offset + kernel_init_rel + 4]
            .copy_from_slice(&branch.to_le_bytes());
        write_words(&mut bytes, code_offset + loop_rel, &loop_pattern);
        write_words(&mut bytes, code_offset + 0x1000, &arbitrate_pattern);
        write_words(&mut bytes, code_offset + 0x1200, &connect_pattern);
        bytes
    }

    #[test]
    fn v1_with_recognized_legacy_abi_is_converted_to_v2() {
        let prepared = prepare_plugin(&convertible_v1(), 1, false).unwrap();
        assert_eq!(prepared.header.version, FormatVersion::V2);
        assert_eq!(prepared.header.info.compatibility(), 2);
        assert!(prepared.embedded_exe_load_function.is_some());
        assert!(prepared.embedded_swap_save_function.is_some());
        assert!(prepared.code.len() > 0x3000);
    }

    #[test]
    fn v1_without_legacy_runtime_signatures_is_rejected_safely() {
        assert_eq!(
            prepare_plugin(&minimal_v1(), 1, false),
            Err(ParseError::LegacyV1PatternNotFound)
        );
    }

    #[test]
    fn parses_minimal_v3_header() {
        let parsed = parse_header(&minimal_v3()).unwrap();
        assert_eq!(parsed.version, FormatVersion::V3);
        assert_eq!(parsed.api_version, 3);
        assert_eq!(parsed.header_size as usize, HEADER_V3_SIZE);
    }

    #[test]
    fn accepts_legacy_v2_header_and_original_info_offset() {
        let mut bytes = minimal_v2();
        bytes[INFO_OFFSET..INFO_OFFSET + 4].copy_from_slice(&3u32.to_le_bytes());
        bytes[INFO_OFFSET + 4..INFO_OFFSET + 8]
            .copy_from_slice(&(HEADER_V2_SIZE as u32).to_le_bytes());
        bytes.extend_from_slice(b"abc");
        let parsed = parse_header(&bytes).unwrap();
        assert_eq!(parsed.version, FormatVersion::V2);
        assert_eq!(parsed.api_version, 2);
        assert_eq!(parsed.info.author, FileRange {
            offset: HEADER_V2_SIZE as u32,
            size: 3,
        });
        assert_eq!(parsed.built_in_data, FileRange { offset: 0, size: 0 });
    }

    #[test]
    fn v2_keeps_executable_and_symbol_offsets_unshifted() {
        let mut bytes = minimal_v2();
        // V2 info ends at 0x54; the executable begins at 0x58.
        bytes[0x58..0x5c].copy_from_slice(&0x270u32.to_le_bytes());
        bytes[0x5c..0x60].copy_from_slice(&0x8c8e8u32.to_le_bytes());
        bytes[0x60..0x64].copy_from_slice(&0xb550cu32.to_le_bytes());
        bytes[0x64..0x68].copy_from_slice(&0x8c678u32.to_le_bytes());
        bytes[0x68..0x6c].copy_from_slice(&0x28c24u32.to_le_bytes());
        bytes[0x6c..0x70].copy_from_slice(&0x1f5cu32.to_le_bytes());
        bytes[0x88..0x8c].copy_from_slice(&0xa9fu32.to_le_bytes());
        bytes[0x8c..0x90].copy_from_slice(&0xb7468u32.to_le_bytes());
        bytes[0x90..0x94].copy_from_slice(&0xbf3dcu32.to_le_bytes());
        bytes.resize(0xb7468, 0);
        let parsed = parse_header(&bytes).unwrap();
        assert_eq!(parsed.executable.code, FileRange { offset: 0x270, size: 0x8c678 });
        assert_eq!(parsed.executable.rodata, FileRange { offset: 0x8c8e8, size: 0x28c24 });
        assert_eq!(parsed.executable.data, FileRange { offset: 0xb550c, size: 0x1f5c });
        assert_eq!(parsed.symbol_count, 0xa9f);
        assert_eq!(parsed.symbol_table_offset, 0xb7468);
        assert_eq!(parsed.symbol_name_table_offset, 0xbf3dc);
        assert_eq!(parsed.built_in_data, FileRange { offset: 0, size: 0 });
    }

    #[test]
    fn rejects_v3_header_missing_v3_fields() {
        let mut bytes = minimal_v3();
        bytes[12..14].copy_from_slice(&(HEADER_V2_SIZE as u16).to_le_bytes());
        assert_eq!(parse_header(&bytes), Err(ParseError::InvalidHeaderSize));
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
        bytes[INFO_OFFSET..INFO_OFFSET + 4].copy_from_slice(&8u32.to_le_bytes());
        bytes[INFO_OFFSET + 4..INFO_OFFSET + 8].copy_from_slice(&0x1000u32.to_le_bytes());
        assert_eq!(parse_header(&bytes), Err(ParseError::RangeOutOfBounds));
    }

    #[test]
    fn empty_target_list_matches_any_title() {
        let prepared = prepare_plugin(&minimal_v3(), 0x1234_5678, false).unwrap();
        assert!(prepared.target_title_ids.is_empty());
    }

    #[test]
    fn title_restrictions_are_enforced() {
        let mut bytes = minimal_v3();
        bytes.extend_from_slice(&0x1234_5678u32.to_le_bytes());
        bytes[TARGETS_OFFSET..TARGETS_OFFSET + 4].copy_from_slice(&1u32.to_le_bytes());
        bytes[TARGETS_OFFSET + 4..TARGETS_OFFSET + 8]
            .copy_from_slice(&(HEADER_V3_SIZE as u32).to_le_bytes());
        assert!(prepare_plugin(&bytes, 0x1234_5678, false).is_ok());
        assert_eq!(
            prepare_plugin(&bytes, 0x8765_4321, false),
            Err(ParseError::IncompatibleTitle)
        );
    }

    #[test]
    fn console_only_plugins_load_anyway() {
        let mut bytes = minimal_v3();
        let offset = INFO_OFFSET + 32;
        bytes[offset..offset + 4].copy_from_slice(&0u32.to_le_bytes());
        assert!(prepare_plugin(&bytes, 1, false).is_ok());
    }

    #[test]
    fn emulator_only_plugins_are_accepted() {
        let mut bytes = minimal_v3();
        let offset = INFO_OFFSET + 32;
        bytes[offset..offset + 4].copy_from_slice(&(1u32 << 4).to_le_bytes());
        assert!(prepare_plugin(&bytes, 1, false).is_ok());
    }

    #[test]
    fn decodes_memory_and_runtime_flags() {
        let mut bytes = minimal_v3();
        let flags = (2u32 << 2) | (1 << 6) | (1 << 7) | (1 << 8) | (1 << 9);
        let offset = INFO_OFFSET + 32;
        bytes[offset..offset + 4].copy_from_slice(&flags.to_le_bytes());
        let info = parse_header(&bytes).unwrap().info;
        assert_eq!(info.memory_region_bytes(), 10 * 1024 * 1024);
        assert!(info.events_self_managed());
        assert!(info.swap_not_needed());
        assert!(info.use_private_memory());
        assert!(info.allow_homebrew_load());
    }

    #[test]
    fn rejects_plugin_larger_than_declared_memory_region() {
        let mut bytes = minimal_v3();
        let code_size = 11 * 1024 * 1024u32;
        let code_offset = HEADER_V3_SIZE as u32;
        let code_end = code_offset + code_size;
        bytes[EXECUTABLE_OFFSET..EXECUTABLE_OFFSET + 4]
            .copy_from_slice(&code_offset.to_le_bytes());
        bytes[EXECUTABLE_OFFSET + 4..EXECUTABLE_OFFSET + 8]
            .copy_from_slice(&code_end.to_le_bytes());
        bytes[EXECUTABLE_OFFSET + 8..EXECUTABLE_OFFSET + 12]
            .copy_from_slice(&code_end.to_le_bytes());
        bytes[EXECUTABLE_OFFSET + 12..EXECUTABLE_OFFSET + 16]
            .copy_from_slice(&code_size.to_le_bytes());
        bytes.resize(code_end as usize, 0);
        assert_eq!(
            prepare_plugin(&bytes, 1, false),
            Err(ParseError::PluginTooLarge)
        );
    }
}
