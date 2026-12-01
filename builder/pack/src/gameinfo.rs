//! Per-game package manifest (`GameInfo.json`) and package directory layout.
//!
//! One package per title:
//!
//! ```text
//! out/packages/<TITLE_ID>/
//!   GameInfo.json      metadata + provenance (this module)
//!   GamePack.dylib     AOT game pack produced on macOS (built by the scripts)
//!   GameRom.<ext>      optional user ROM copy, so the phone never imports data
//!   cover.png          cover image (SMDH icon or user-supplied); never committed
//! ```
//!
//! `coverSource` records where `cover.png` came from (`smdh` = extracted from
//! the ROM SMDH by the importer, `user` = supplied by the user). A forced
//! re-import re-extracts `smdh` covers (healing covers written by older builds
//! with the wrong SMDH icon offset) and never overwrites `user` covers.
//!
//! The manifest is deterministic: fixed field order, pretty JSON, no
//! timestamps, so importing/cataloguing the same ROM set twice produces
//! byte-identical files. The pack itself is hashed with the shared
//! `builder-core` streaming SHA256 (never loaded into memory).

use std::collections::BTreeMap;
use std::fs::File;
use std::io::Read;
use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};

use crate::error::{PackError, Result};
use crate::rom::{self, RomInfo};

/// Directory name under the output root that holds one directory per title ID.
pub const PACKAGES_DIR: &str = "packages";
/// Package metadata file name.
pub const GAME_INFO_FILE: &str = "GameInfo.json";
/// AOT game pack file name inside a package directory.
pub const GAME_PACK_FILE: &str = "GamePack.dylib";
/// Cover image file name inside a package directory.
pub const COVER_FILE: &str = "cover.png";
/// File name prefix of the user ROM bundled inside a self-contained package.
pub const GAME_ROM_PREFIX: &str = "GameRom";
/// ROM file extensions a self-contained package may bundle. The runtime boots
/// NCSD images and decrypted base-game CIA archives (0.3.6; the launcher and
/// iOS shell accept both).
pub const GAME_ROM_EXTENSIONS: &[&str] = &["cci", "3ds", "ncch", "cxi", "cia"];
/// Generated catalogue file name (written into `<out>/packages/` and the app).
pub const CATALOG_FILE: &str = "GameCatalog.json";
/// Schema version of `GameInfo.json`.
pub const GAME_INFO_SCHEMA_VERSION: u32 = 1;
/// First line of a fake (non-Mach-O) placeholder pack used by `--fake`.
pub const PLACEHOLDER_PACK_PREFIX: &str = "3ds2apple-placeholder-gamepack";

/// Where the user's ROM lives, for provenance/rebuilds. Local paths only stay
/// in the gitignored output tree; they are never uploaded anywhere.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct RomSource {
    /// Path the ROM was imported from (informational, may be absent).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub path: Option<String>,
    /// ROM file name.
    #[serde(rename = "fileName")]
    pub file_name: String,
    /// ROM size in bytes.
    pub bytes: u64,
}

impl RomSource {
    /// Provenance record for a detected ROM.
    pub fn from_rom(rom: &RomInfo) -> Self {
        Self {
            path: Some(rom.path.display().to_string()),
            file_name: rom
                .path
                .file_name()
                .map(|name| name.to_string_lossy().to_string())
                .unwrap_or_else(|| rom.display_name.clone()),
            bytes: rom.bytes,
        }
    }
}

/// How the `GamePack.dylib` was produced.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum PackFormat {
    /// A real arm64 Mach-O dynamic library (built on macOS).
    Macho,
    /// A deterministic placeholder written by `--fake`; previews only, never
    /// installable and never shipped.
    Placeholder,
}

/// Where a package cover (`cover.png`) came from.
///
/// Recorded as the additive `coverSource` manifest field. Covers extracted from
/// the ROM SMDH icon are re-extracted by a forced re-import (this heals covers
/// written by older builds that decoded the wrong SMDH offset); user-supplied
/// covers are never overwritten.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum CoverSource {
    /// Extracted from the ROM SMDH icon by the importer.
    Smdh,
    /// Placed by the user; re-imports keep it.
    User,
}

/// Hash and size of the pack file, recorded after the pack is built/adopted.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PackFile {
    /// Lower-case hex SHA256 of `GamePack.dylib`.
    pub sha256: String,
    /// Size in bytes.
    pub bytes: u64,
    /// Real Mach-O or `--fake` placeholder.
    pub format: PackFormat,
}

/// `GameInfo.json`: one package's metadata, package manifest and provenance.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct GameInfo {
    /// Manifest schema version (1).
    #[serde(rename = "schemaVersion")]
    pub schema_version: u32,
    /// Canonical 16 upper-case hex title ID; also the directory name.
    #[serde(rename = "titleID")]
    pub title_id: String,
    /// Display name shown by the desktop tool and the shell.
    #[serde(rename = "displayName")]
    pub display_name: String,
    /// 3DS product code (may be empty), e.g. `CTR-P-EK2A`.
    #[serde(rename = "productCode")]
    pub product_code: String,
    /// Localized short titles from the ROM SMDH, keyed by language
    /// (`en`, `ja`, `zh-Hans`, ...), sorted by key. Additive optional field;
    /// `displayName` stays the English/default title.
    #[serde(
        rename = "displayNames",
        default,
        skip_serializing_if = "BTreeMap::is_empty"
    )]
    pub display_names: BTreeMap<String, String>,
    /// Publisher from the ROM SMDH (for example `Nintendo`); omitted when
    /// unknown. Additive optional field.
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub publisher: String,
    /// Region codes from the SMDH region lockout (for example `EU`, `US`,
    /// `JP+US`, `region-free`); omitted for regions this pipeline cannot read.
    /// Additive optional field: manifests written before it existed parse with
    /// an empty region and stay valid.
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub region: String,
    /// Version of the AOT pack; matches the catalogue's `aotVersion`.
    #[serde(rename = "aotVersion")]
    pub aot_version: u32,
    /// Save namespace allocated to this game (the title ID; see builder/README.md).
    #[serde(rename = "saveNamespace")]
    pub save_namespace: String,
    /// Pack file name inside the package directory (`GamePack.dylib`).
    #[serde(rename = "packFile")]
    pub pack_file: String,
    /// Present once the pack has been built/adopted.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub pack: Option<PackFile>,
    /// File name of the user ROM copy shipped inside the package
    /// (`GameRom.<ext>`), written by `--include-rom`. When present the package
    /// is self-contained: the shell reads the game data from the app bundle and
    /// the phone never imports a ROM.
    #[serde(rename = "romFile", default, skip_serializing_if = "Option::is_none")]
    pub rom_file: Option<String>,
    /// Lower-case hex SHA256 of the bundled ROM copy.
    #[serde(rename = "romSha256", default, skip_serializing_if = "Option::is_none")]
    pub rom_sha256: Option<String>,
    /// Size in bytes of the bundled ROM copy.
    #[serde(rename = "romBytes", default, skip_serializing_if = "Option::is_none")]
    pub rom_bytes: Option<u64>,
    /// ROM provenance.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub rom: Option<RomSource>,
    /// Package-relative cover image (`cover.png`) when the package has one.
    /// Additive optional field: the file is extracted from the ROM SMDH icon on
    /// import, or supplied by the user; it is never committed.
    #[serde(rename = "coverPath", default, skip_serializing_if = "Option::is_none")]
    pub cover_path: Option<String>,
    /// Where `coverPath` came from. Additive optional field: manifests written
    /// before it existed have none, and a recorded `coverPath` without a
    /// `coverSource` is treated as an extracted SMDH cover so one forced
    /// re-import heals it. `user` covers are never overwritten.
    #[serde(
        rename = "coverSource",
        default,
        skip_serializing_if = "Option::is_none"
    )]
    pub cover_source: Option<CoverSource>,
    /// Free-form note (kept short; shown in the catalogue).
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub notes: String,
}

impl GameInfo {
    /// A queued package for a detected ROM.
    pub fn new(
        rom: &RomInfo,
        display_name: &str,
        product_code: &str,
        aot_version: u32,
    ) -> Result<Self> {
        let mut info =
            Self::new_without_rom(&rom.title_id, display_name, product_code, aot_version)?;
        info.display_names = rom.display_names.clone();
        info.publisher = rom.publisher.clone();
        info.region = rom.region.clone().unwrap_or_default();
        info.rom = Some(RomSource::from_rom(rom));
        Ok(info)
    }

    /// A queued package from metadata only (used when a pack is recorded for a
    /// package whose ROM was imported elsewhere).
    pub fn new_without_rom(
        title_id: &str,
        display_name: &str,
        product_code: &str,
        aot_version: u32,
    ) -> Result<Self> {
        let title_id = rom::canonical_title_id(title_id)?;
        let display_name = display_name.trim().to_string();
        validate_display_name(&display_name)?;
        let product_code = product_code.trim().to_string();
        validate_product_code(&product_code)?;
        if aot_version < 1 {
            return Err(PackError::invalid(format!(
                "aotVersion must be >= 1 (got {aot_version})"
            )));
        }
        let info = Self {
            schema_version: GAME_INFO_SCHEMA_VERSION,
            title_id: title_id.clone(),
            display_name,
            product_code,
            display_names: BTreeMap::new(),
            publisher: String::new(),
            region: String::new(),
            aot_version,
            save_namespace: title_id,
            pack_file: GAME_PACK_FILE.to_string(),
            pack: None,
            rom_file: None,
            rom_sha256: None,
            rom_bytes: None,
            rom: None,
            cover_path: None,
            cover_source: None,
            notes: String::new(),
        };
        Ok(info)
    }

    /// Validate the manifest (and every optional field) before it is written or
    /// used to generate a catalogue.
    pub fn validate(&self) -> Result<()> {
        if self.schema_version != GAME_INFO_SCHEMA_VERSION {
            return Err(PackError::invalid(format!(
                "unsupported GameInfo schemaVersion {} (expected {})",
                self.schema_version, GAME_INFO_SCHEMA_VERSION
            )));
        }
        let canonical = rom::canonical_title_id(&self.title_id)?;
        if canonical != self.title_id {
            return Err(PackError::invalid(format!(
                "titleID {} is not canonical (expected {})",
                self.title_id, canonical
            )));
        }
        validate_display_name(&self.display_name)?;
        validate_product_code(&self.product_code)?;
        validate_display_names(&self.title_id, &self.display_names)?;
        validate_publisher(&self.title_id, &self.publisher)?;
        validate_region(&self.title_id, &self.region)?;
        validate_cover_path(&self.title_id, &self.cover_path)?;
        validate_cover_source(&self.title_id, &self.cover_path, self.cover_source)?;
        if self.aot_version < 1 {
            return Err(PackError::invalid(format!(
                "{}: aotVersion must be >= 1 (got {})",
                self.title_id, self.aot_version
            )));
        }
        if self.save_namespace != self.title_id {
            return Err(PackError::invalid(format!(
                "{}: saveNamespace must equal the title ID for the per-title layout (got '{}')",
                self.title_id, self.save_namespace
            )));
        }
        if self.pack_file != GAME_PACK_FILE {
            return Err(PackError::invalid(format!(
                "{}: packFile must be '{}' (got '{}')",
                self.title_id, GAME_PACK_FILE, self.pack_file
            )));
        }
        if let Some(pack) = &self.pack {
            validate_pack_file(&self.title_id, pack)?;
        }
        validate_rom_fields(self)?;
        if self.notes.chars().any(|c| c.is_control()) {
            return Err(PackError::invalid(format!(
                "{}: notes must not contain control characters",
                self.title_id
            )));
        }
        Ok(())
    }

    /// Deterministic pretty JSON with a trailing newline.
    pub fn to_json(&self) -> Result<String> {
        self.validate()?;
        let mut text = serde_json::to_string_pretty(self)?;
        text.push('\n');
        Ok(text)
    }

    /// Parse and validate a manifest from a JSON string.
    pub fn from_json(text: &str, source: &Path) -> Result<Self> {
        let info: Self = serde_json::from_str(text)
            .map_err(|error| PackError::json(source.to_path_buf(), error))?;
        info.validate()?;
        Ok(info)
    }

    /// Read `<dir>/GameInfo.json`.
    pub fn read(dir: &Path) -> Result<Self> {
        let path = dir.join(GAME_INFO_FILE);
        let text = std::fs::read_to_string(&path).map_err(|error| PackError::io(&path, error))?;
        Self::from_json(&text, &path)
    }

    /// Write `<dir>/GameInfo.json`, creating the directory if needed.
    pub fn write(&self, dir: &Path) -> Result<PathBuf> {
        self.validate()?;
        std::fs::create_dir_all(dir).map_err(|error| PackError::io(dir, error))?;
        let path = dir.join(GAME_INFO_FILE);
        std::fs::write(&path, self.to_json()?).map_err(|error| PackError::io(&path, error))?;
        Ok(path)
    }

    /// Whether the manifest carries a built pack (the file may still be missing;
    /// use `verify_package` for that check).
    pub fn has_pack(&self) -> bool {
        self.pack.is_some()
    }

    /// Record a resolved cover in the manifest. Returns whether anything
    /// changed (so callers only rewrite `GameInfo.json` when needed).
    pub fn set_cover(&mut self, cover: CoverState) -> bool {
        let cover_path = cover.present.then(|| COVER_FILE.to_string());
        if self.cover_path == cover_path && self.cover_source == cover.source {
            return false;
        }
        self.cover_path = cover_path;
        self.cover_source = cover.source;
        true
    }
}

fn validate_display_name(name: &str) -> Result<()> {
    if name.trim().is_empty() {
        return Err(PackError::invalid("displayName must not be empty"));
    }
    if name.contains('\n') || name.contains('\r') {
        return Err(PackError::invalid(format!(
            "displayName must be a single line (got {name:?})"
        )));
    }
    if name.chars().any(|c| c.is_control()) {
        return Err(PackError::invalid(format!(
            "displayName must not contain control characters (got {name:?})"
        )));
    }
    if name.chars().count() > 120 {
        return Err(PackError::invalid(
            "displayName must be at most 120 characters",
        ));
    }
    Ok(())
}

fn validate_product_code(code: &str) -> Result<()> {
    if code.chars().count() > 32 {
        return Err(PackError::invalid(
            "productCode must be at most 32 characters",
        ));
    }
    if !code.chars().all(|c| c.is_ascii_graphic() || c == ' ') {
        return Err(PackError::invalid(format!(
            "productCode must be printable ASCII (got {code:?})"
        )));
    }
    Ok(())
}

fn validate_display_names(title_id: &str, names: &BTreeMap<String, String>) -> Result<()> {
    for (language, name) in names {
        if !crate::smdh::LANGUAGES.contains(&language.as_str()) {
            let known = crate::smdh::LANGUAGES
                .iter()
                .filter(|language| !language.is_empty())
                .copied()
                .collect::<Vec<_>>()
                .join(", ");
            return Err(PackError::invalid(format!(
                "{title_id}: displayNames language '{language}' is not an SMDH language ({known})"
            )));
        }
        if name.trim().is_empty() {
            return Err(PackError::invalid(format!(
                "{title_id}: displayNames[{language}] must not be empty"
            )));
        }
        if name.chars().any(|c| c.is_control()) || name.contains('\n') || name.contains('\r') {
            return Err(PackError::invalid(format!(
                "{title_id}: displayNames[{language}] must be a single line without control characters"
            )));
        }
        if name.chars().count() > 120 {
            return Err(PackError::invalid(format!(
                "{title_id}: displayNames[{language}] must be at most 120 characters"
            )));
        }
    }
    Ok(())
}

fn validate_publisher(title_id: &str, publisher: &str) -> Result<()> {
    if publisher.is_empty() {
        return Ok(());
    }
    if publisher.chars().any(|c| c.is_control())
        || publisher.contains('\n')
        || publisher.contains('\r')
    {
        return Err(PackError::invalid(format!(
            "{title_id}: publisher must be a single line without control characters"
        )));
    }
    if publisher.chars().count() > 120 {
        return Err(PackError::invalid(format!(
            "{title_id}: publisher must be at most 120 characters"
        )));
    }
    Ok(())
}

fn validate_region(title_id: &str, region: &str) -> Result<()> {
    if region.is_empty() {
        return Ok(());
    }
    if region.chars().any(|c| c.is_control()) || region.contains('\n') || region.contains('\r') {
        return Err(PackError::invalid(format!(
            "{title_id}: region must be a single line without control characters"
        )));
    }
    if region.chars().count() > 40 {
        return Err(PackError::invalid(format!(
            "{title_id}: region must be at most 40 characters"
        )));
    }
    Ok(())
}

fn validate_cover_path(title_id: &str, cover_path: &Option<String>) -> Result<()> {
    if let Some(cover) = cover_path {
        if cover != COVER_FILE {
            return Err(PackError::invalid(format!(
                "{title_id}: coverPath must be '{COVER_FILE}' (got '{cover}')"
            )));
        }
    }
    Ok(())
}

/// A cover source only makes sense together with a cover path. A cover path
/// without a source is accepted: it is a manifest written before `coverSource`
/// existed, and `ensure_cover` treats it as an extracted SMDH cover.
fn validate_cover_source(
    title_id: &str,
    cover_path: &Option<String>,
    cover_source: Option<CoverSource>,
) -> Result<()> {
    if cover_source.is_some() && cover_path.is_none() {
        return Err(PackError::invalid(format!(
            "{title_id}: coverSource requires coverPath"
        )));
    }
    Ok(())
}

fn validate_pack_file(title_id: &str, pack: &PackFile) -> Result<()> {
    if pack.sha256.len() != 64
        || !pack
            .sha256
            .chars()
            .all(|c| c.is_ascii_hexdigit() && !c.is_ascii_uppercase())
    {
        return Err(PackError::invalid(format!(
            "{title_id}: pack.sha256 must be 64 lower-case hex digits"
        )));
    }
    if pack.bytes == 0 {
        return Err(PackError::invalid(format!(
            "{title_id}: pack.bytes must be > 0"
        )));
    }
    Ok(())
}

/// Validate the optional bundled-ROM triplet: all three fields or none, a
/// canonical `GameRom.<ext>` name, a real SHA256 and a size that agrees with the
/// provenance record.
fn validate_rom_fields(info: &GameInfo) -> Result<()> {
    let title = &info.title_id;
    let present = info.rom_file.is_some() as u8
        + info.rom_sha256.is_some() as u8
        + info.rom_bytes.is_some() as u8;
    if present == 0 {
        return Ok(());
    }
    if present != 3 {
        return Err(PackError::invalid(format!(
            "{title}: romFile, romSha256 and romBytes must be present together"
        )));
    }
    let file = info.rom_file.as_deref().unwrap_or_default();
    if !is_game_rom_file_name(file) {
        return Err(PackError::invalid(format!(
            "{title}: romFile must be '{}.<{}>' (got '{file}')",
            GAME_ROM_PREFIX,
            GAME_ROM_EXTENSIONS.join("|")
        )));
    }
    let sha = info.rom_sha256.as_deref().unwrap_or_default();
    if sha.len() != 64
        || !sha
            .chars()
            .all(|c| c.is_ascii_hexdigit() && !c.is_ascii_uppercase())
    {
        return Err(PackError::invalid(format!(
            "{title}: romSha256 must be 64 lower-case hex digits"
        )));
    }
    let bytes = info.rom_bytes.unwrap_or(0);
    if bytes == 0 {
        return Err(PackError::invalid(format!("{title}: romBytes must be > 0")));
    }
    if let Some(rom) = &info.rom {
        if rom.bytes != bytes {
            return Err(PackError::invalid(format!(
                "{title}: romBytes is {bytes} but the provenance record says {} (the ROM changed; re-import it)",
                rom.bytes
            )));
        }
    }
    Ok(())
}

/// Package-relative file name of a bundled ROM: `GameRom.<ext>`, with the
/// source extension lower-cased. Only extensions the runtime can boot are
/// accepted; decrypted base-game `.cia` archives are supported alongside the
/// NCSD/NCCH containers.
pub fn game_rom_file_name(source: &Path) -> Result<String> {
    let extension = source
        .extension()
        .map(|ext| ext.to_string_lossy().to_ascii_lowercase())
        .unwrap_or_default();
    if !GAME_ROM_EXTENSIONS.contains(&extension.as_str()) {
        return Err(PackError::invalid(format!(
            "{}: cannot bundle a ROM with extension '.{}' (supported: {})",
            source.display(),
            extension,
            GAME_ROM_EXTENSIONS.join(", ")
        )));
    }
    Ok(format!("{GAME_ROM_PREFIX}.{extension}"))
}

/// True for a canonical bundled-ROM file name (`GameRom.cci`, `GameRom.3ds`, ...).
pub fn is_game_rom_file_name(name: &str) -> bool {
    let Some(rest) = name.strip_prefix(GAME_ROM_PREFIX) else {
        return false;
    };
    let Some(extension) = rest.strip_prefix('.') else {
        return false;
    };
    GAME_ROM_EXTENSIONS.contains(&extension)
}

/// Copy the user ROM into the package, verify the copy against the source and
/// record `romFile`/`romSha256`/`romBytes` in the manifest.
///
/// The ROM is stored raw (never compressed): the runtime `zk_create()` opens it
/// as a file and the package builder only copies bytes, so the cost is disk
/// space equal to the ROM (1.8 GB for Pokemon Y) in the gitignored output tree.
///
/// Safety properties (mirroring `install_pack`):
/// - the copy is written to a temporary file next to the destination, hashed and
///   compared with the source, and only then renamed over `GameRom.<ext>`; a
///   failed or interrupted copy never leaves a truncated ROM and never deletes a
///   previously bundled one;
/// - passing the package's own `GameRom.<ext>` as the source (re-recording a
///   package) is a no-op re-verification, not a self-copy: `std::fs::copy` on the
///   same path truncates the file;
/// - a ROM whose size disagrees with the package's provenance record is refused
///   before anything is written.
pub fn install_rom(dir: &Path, source: &Path) -> Result<GameInfo> {
    let mut info = read_package(dir)?;
    let file_name = game_rom_file_name(source)?;
    let destination = dir.join(&file_name);
    std::fs::create_dir_all(dir).map_err(|error| PackError::io(dir, error))?;

    let source_hash =
        builder_core::hash::sha256_file(source).map_err(|error| PackError::io(source, error))?;
    validate_rom_copy(&info, source, source_hash.bytes)?;

    // Same file guard: if the source is already the package's ROM copy, re-hash
    // it instead of copying a file onto itself (that would truncate it).
    let source_canonical = source
        .canonicalize()
        .map_err(|error| PackError::io(source, error))?;
    let same_file = destination
        .canonicalize()
        .map(|destination| destination == source_canonical)
        .unwrap_or(false);

    let copied = if same_file {
        source_hash
    } else {
        let temporary = dir.join(format!(".{file_name}.tmp"));
        let copy_result = std::fs::copy(source, &temporary)
            .map_err(|error| PackError::io(&temporary, error))
            .and_then(|_| {
                builder_core::hash::sha256_file(&temporary)
                    .map_err(|error| PackError::io(&temporary, error))
            });
        let copied = match copy_result {
            Ok(copied) => copied,
            Err(error) => {
                std::fs::remove_file(&temporary).ok();
                return Err(error);
            }
        };
        if copied.sha256 != source_hash.sha256 || copied.bytes != source_hash.bytes {
            std::fs::remove_file(&temporary).ok();
            return Err(PackError::invalid(format!(
                "{}: the bundled ROM copy does not match its source ({} bytes / {}, copy {} bytes / {})",
                destination.display(),
                source_hash.bytes,
                source_hash.sha256,
                copied.bytes,
                copied.sha256
            )));
        }
        std::fs::rename(&temporary, &destination).map_err(|error| {
            std::fs::remove_file(&temporary).ok();
            PackError::io(&destination, error)
        })?;
        copied
    };
    validate_rom_copy(&info, source, copied.bytes)?;

    info.rom_file = Some(file_name);
    info.rom_sha256 = Some(copied.sha256);
    info.rom_bytes = Some(copied.bytes);
    info.write(dir)?;
    Ok(info)
}

/// Resolved cover of one package: whether `cover.png` exists and where it
/// came from.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct CoverState {
    /// A cover file exists in the package directory afterwards.
    pub present: bool,
    /// Provenance of the existing cover (`None` when there is no cover).
    pub source: Option<CoverSource>,
}

/// Extract or refresh `<dir>/cover.png` from the ROM SMDH icon.
///
/// * an existing user cover is never overwritten;
/// * a cover this importer extracted from the SMDH is re-extracted when
///   `refresh_extracted` is set (a forced re-import). This heals covers written
///   by older builds that read the wrong offset (application settings) and did
///   not apply the 8x8 tile transform;
/// * a cover file the manifest does not know about is treated as user data;
/// * `previous` is the manifest that was on disk before this operation. A
///   manifest with `coverPath` but no `coverSource` predates `coverSource` and
///   is treated as an extracted cover, so one forced re-import repairs an old
///   library;
/// * a ROM without an ExeFS `icon` entry (or a blank icon) leaves any existing
///   file untouched.
///
/// Only the SMDH (a few KiB) is read; the ROM itself is never copied.
pub fn ensure_cover(
    dir: &Path,
    rom_path: &Path,
    previous: Option<&GameInfo>,
    refresh_extracted: bool,
) -> Result<CoverState> {
    std::fs::create_dir_all(dir).map_err(|error| PackError::io(dir, error))?;
    let cover = dir.join(COVER_FILE);
    let known = previous.and_then(|info| {
        info.cover_source.or_else(|| {
            // Pre-fix manifests recorded only the path for extracted covers.
            info.cover_path.as_ref().map(|_| CoverSource::Smdh)
        })
    });
    if cover.is_file() {
        let source = known.unwrap_or(CoverSource::User);
        if !(refresh_extracted && source == CoverSource::Smdh) {
            return Ok(CoverState {
                present: true,
                source: Some(source),
            });
        }
    }
    let extracted = match rom::read_smdh_bytes(rom_path)? {
        Some(smdh) => crate::smdh::write_cover_png(&smdh, &cover)?,
        None => false,
    };
    if extracted {
        return Ok(CoverState {
            present: true,
            source: Some(CoverSource::Smdh),
        });
    }
    // The ROM has no usable icon: extraction wrote/deleted nothing, so keep an
    // existing file and its recorded provenance.
    Ok(CoverState {
        present: cover.is_file(),
        source: cover.is_file().then(|| known.unwrap_or(CoverSource::Smdh)),
    })
}

/// Refuse a ROM whose size disagrees with the provenance record the package was
/// imported with: a stale or wrong `--rom` must never be bundled silently.
fn validate_rom_copy(info: &GameInfo, source: &Path, bytes: u64) -> Result<()> {
    if let Some(rom) = &info.rom {
        if rom.bytes != bytes {
            return Err(PackError::invalid(format!(
                "{}: the ROM is {} bytes but the package was imported with {} bytes; re-import it first",
                source.display(),
                bytes,
                rom.bytes
            )));
        }
    }
    Ok(())
}

/// Check the bundled ROM of one package against the manifest (size + SHA256).
/// Returns false and pushes an issue when it is missing or does not match.
fn verify_bundled_rom(info: &GameInfo, dir: &Path, issues: &mut Vec<String>) -> bool {
    let (Some(file), Some(expected_sha), Some(expected_bytes)) =
        (&info.rom_file, &info.rom_sha256, info.rom_bytes)
    else {
        return true;
    };
    let path = dir.join(file);
    if !path.is_file() {
        issues.push(format!("bundled ROM {} is missing", path.display()));
        return false;
    }
    let hash = match builder_core::hash::sha256_file(&path) {
        Ok(hash) => hash,
        Err(error) => {
            issues.push(format!(
                "could not hash bundled ROM {}: {error}",
                path.display()
            ));
            return false;
        }
    };
    let mut ok = true;
    if hash.bytes != expected_bytes {
        issues.push(format!(
            "bundled ROM is {} bytes but GameInfo.json records {expected_bytes}",
            hash.bytes
        ));
        ok = false;
    }
    if hash.sha256 != *expected_sha {
        issues.push(format!(
            "bundled ROM SHA256 is {} but GameInfo.json records {expected_sha}",
            hash.sha256
        ));
        ok = false;
    }
    ok
}

/// Package directory for one title: `<root>/packages/<TITLE_ID>`.
pub fn package_dir(root: &Path, title_id: &str) -> PathBuf {
    root.join(PACKAGES_DIR).join(title_id)
}

/// `<root>/packages`.
pub fn packages_root(root: &Path) -> PathBuf {
    root.join(PACKAGES_DIR)
}

/// `<root>/packages/GameCatalog.json`.
pub fn catalog_path(root: &Path) -> PathBuf {
    packages_root(root).join(CATALOG_FILE)
}

/// Existing package directories, sorted by directory name (title ID) so every
/// listing/allocation is deterministic.
pub fn list_package_dirs(root: &Path) -> Result<Vec<PathBuf>> {
    let packages = packages_root(root);
    let entries = match std::fs::read_dir(&packages) {
        Ok(entries) => entries,
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => return Ok(Vec::new()),
        Err(error) => return Err(PackError::io(&packages, error)),
    };
    let mut dirs = Vec::new();
    for entry in entries {
        let entry = entry.map_err(|error| PackError::io(&packages, error))?;
        let path = entry.path();
        if path.is_dir() {
            dirs.push(path);
        }
    }
    dirs.sort_by(|a, b| a.file_name().cmp(&b.file_name()));
    Ok(dirs)
}

/// Read a package and check that the directory name is its title ID.
pub fn read_package(dir: &Path) -> Result<GameInfo> {
    let dir_name = dir
        .file_name()
        .map(|name| name.to_string_lossy().to_string())
        .ok_or_else(|| PackError::invalid(format!("{}: not a package directory", dir.display())))?;
    let info = GameInfo::read(dir)?;
    if info.title_id != dir_name {
        return Err(PackError::invalid(format!(
            "{}: directory name does not match GameInfo titleID {}",
            dir.display(),
            info.title_id
        )));
    }
    Ok(info)
}

/// State of a package directory, derived from the manifest and the pack file.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum PackageState {
    /// Imported/metadata known, pack not built yet.
    Queued,
    /// Manifest and pack file agree.
    Built,
    /// Manifest/file disagree (e.g. pack file deleted) or stale file present.
    Broken,
}

/// Listing/verification view of one package.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct PackageSummary {
    /// Title ID.
    pub title_id: String,
    /// Display name from the manifest (English/default title).
    pub display_name: String,
    /// Product code from the manifest (may be empty).
    pub product_code: String,
    /// Localized short titles from the manifest.
    #[serde(
        rename = "displayNames",
        default,
        skip_serializing_if = "BTreeMap::is_empty"
    )]
    pub display_names: BTreeMap<String, String>,
    /// Publisher from the manifest (may be empty).
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub publisher: String,
    /// Region codes from the manifest (may be empty).
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub region: String,
    /// Absolute path of `cover.png` when the package has a cover.
    #[serde(rename = "coverPath", default, skip_serializing_if = "Option::is_none")]
    pub cover_path: Option<PathBuf>,
    /// AOT version from the manifest.
    pub aot_version: u32,
    /// Queued / built / broken.
    pub state: PackageState,
    /// Pack metadata when present.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub pack: Option<PackFile>,
    /// Non-fatal problems found while listing.
    pub issues: Vec<String>,
}

impl PackageSummary {
    /// True when the package can be packed into an IPA.
    pub fn is_usable(&self) -> bool {
        self.state == PackageState::Built && self.issues.is_empty()
    }
}

/// Summarise one package directory without hashing the pack (cheap; safe for
/// `packages list`). Use `verify_package` for the full hash check.
pub fn summarize_package(dir: &Path) -> Result<PackageSummary> {
    let info = read_package(dir)?;
    let pack_path = dir.join(GAME_PACK_FILE);
    let pack_present = pack_path.is_file();
    let mut issues = Vec::new();
    let state = match (&info.pack, pack_present) {
        (Some(_), true) => PackageState::Built,
        (None, false) => PackageState::Queued,
        (Some(_), false) => {
            issues.push(format!(
                "pack declared but {} is missing",
                pack_path.display()
            ));
            PackageState::Broken
        }
        (None, true) => {
            issues.push(format!(
                "{} exists but GameInfo.json has no pack record",
                pack_path.display()
            ));
            PackageState::Broken
        }
    };
    let cover_candidate = dir.join(COVER_FILE);
    let cover_path = cover_candidate.is_file().then_some(cover_candidate);
    if info.cover_path.is_some() && cover_path.is_none() {
        issues.push(format!(
            "cover {} is recorded in GameInfo.json but missing",
            dir.join(COVER_FILE).display()
        ));
    }
    Ok(PackageSummary {
        title_id: info.title_id,
        display_name: info.display_name,
        product_code: info.product_code,
        display_names: info.display_names,
        publisher: info.publisher,
        region: info.region,
        cover_path,
        aot_version: info.aot_version,
        state,
        pack: info.pack,
        issues,
    })
}

/// Full verification report for one package (hashes the pack).
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct VerifyReport {
    /// Title ID.
    pub title_id: String,
    /// Display name.
    pub display_name: String,
    /// Derived state.
    pub state: PackageState,
    /// True when the package can be allocated into an IPA.
    pub ok: bool,
    /// Problems that make the package unusable (empty when `ok`).
    pub issues: Vec<String>,
    /// Recomputed pack SHA256 when a pack file is present.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub actual_sha256: Option<String>,
}

/// Verify one package: manifest validity, pack presence, size, format and hash.
///
/// A `--fake` placeholder is reported as an issue but the package is still
/// structurally valid, so preview IPAs can be built on Linux.
pub fn verify_package(dir: &Path) -> Result<VerifyReport> {
    let info = read_package(dir)?;
    let pack_path = dir.join(GAME_PACK_FILE);
    let pack_present = pack_path.is_file();
    let mut issues = Vec::new();
    let mut actual_sha256 = None;
    let mut state = PackageState::Queued;
    match (&info.pack, pack_present) {
        (None, false) => { /* queued: fine */ }
        (None, true) => {
            issues.push(format!(
                "{} exists but GameInfo.json has no pack record (re-run packages record)",
                pack_path.display()
            ));
            state = PackageState::Broken;
        }
        (Some(_pack), false) => {
            issues.push(format!("{} is missing", pack_path.display()));
            state = PackageState::Broken;
        }
        (Some(pack), true) => {
            let hash = builder_core::hash::sha256_file(&pack_path)
                .map_err(|error| PackError::io(&pack_path, error))?;
            actual_sha256 = Some(hash.sha256.clone());
            let mut blocking = false;
            if hash.bytes != pack.bytes {
                issues.push(format!(
                    "pack size is {} bytes but GameInfo.json records {}",
                    hash.bytes, pack.bytes
                ));
                blocking = true;
            }
            if hash.sha256 != pack.sha256 {
                issues.push(format!(
                    "pack SHA256 is {} but GameInfo.json records {}",
                    hash.sha256, pack.sha256
                ));
                blocking = true;
            }
            let prefix = read_prefix(&pack_path, 64)?;
            match classify_pack(&prefix) {
                Ok(format) if format != pack.format => {
                    issues.push(format!(
                        "pack is {:?} on disk but GameInfo.json records {:?}",
                        format, pack.format
                    ));
                    blocking = true;
                }
                Ok(_) => {}
                Err(message) => {
                    issues.push(message.to_string());
                    blocking = true;
                }
            }
            if pack.format == PackFormat::Placeholder {
                issues.push(
                    "pack is a --fake placeholder; build the real pack on macOS before shipping"
                        .to_string(),
                );
            }
            state = if blocking {
                PackageState::Broken
            } else {
                PackageState::Built
            };
        }
    }
    if !verify_bundled_rom(&info, dir, &mut issues) {
        state = PackageState::Broken;
    }
    if info.cover_path.is_some() && !dir.join(COVER_FILE).is_file() {
        issues.push(format!(
            "cover {} is recorded in GameInfo.json but missing",
            dir.join(COVER_FILE).display()
        ));
    }
    let blocking = state == PackageState::Broken;
    Ok(VerifyReport {
        title_id: info.title_id,
        display_name: info.display_name,
        state,
        ok: !blocking,
        issues,
        actual_sha256,
    })
}

/// Install a built pack file into the package (copies + hashes it, updates the
/// manifest). Used by `packages record` for a pack produced by the macOS script.
pub fn install_pack(dir: &Path, source: &Path) -> Result<GameInfo> {
    let mut info = read_package(dir)?;
    let prefix = read_prefix(source, 64)?;
    let format = classify_pack(&prefix)
        .map_err(|message| PackError::invalid(format!("{}: {message}", source.display())))?;
    let destination = dir.join(GAME_PACK_FILE);
    let same_file = match (source.canonicalize(), destination.canonicalize()) {
        (Ok(from), Ok(to)) => from == to,
        _ => false,
    };
    if !same_file {
        std::fs::copy(source, &destination).map_err(|error| PackError::io(&destination, error))?;
    }
    finish_pack(&mut info, dir, format)
}

/// Write a deterministic `--fake` placeholder pack and record it.
pub fn install_placeholder_pack(dir: &Path, title_id: &str) -> Result<GameInfo> {
    let mut info = read_package(dir)?;
    if info.title_id != title_id {
        return Err(PackError::invalid(format!(
            "placeholder requested for {} but the package is {}",
            title_id, info.title_id
        )));
    }
    let destination = dir.join(GAME_PACK_FILE);
    std::fs::write(&destination, placeholder_pack_bytes(title_id))
        .map_err(|error| PackError::io(&destination, error))?;
    finish_pack(&mut info, dir, PackFormat::Placeholder)
}

fn finish_pack(info: &mut GameInfo, dir: &Path, format: PackFormat) -> Result<GameInfo> {
    let pack_path = dir.join(GAME_PACK_FILE);
    let hash = builder_core::hash::sha256_file(&pack_path)
        .map_err(|error| PackError::io(&pack_path, error))?;
    info.pack = Some(PackFile {
        sha256: hash.sha256,
        bytes: hash.bytes,
        format,
    });
    info.write(dir)?;
    Ok(info.clone())
}

/// Deterministic placeholder pack bytes (not a Mach-O; clearly labelled).
pub fn placeholder_pack_bytes(title_id: &str) -> Vec<u8> {
    format!(
        "{PLACEHOLDER_PACK_PREFIX}\ntitleID={title_id}\nnote=not a Mach-O; generated by 3ds2apple-pack --fake for previews only\n"
    )
    .into_bytes()
}

/// True when the bytes start with the placeholder marker.
pub fn is_placeholder_pack(bytes: &[u8]) -> bool {
    bytes.starts_with(PLACEHOLDER_PACK_PREFIX.as_bytes())
}

/// True when the bytes start with a Mach-O (thin or universal) magic.
pub fn looks_like_macho(bytes: &[u8]) -> bool {
    if bytes.len() < 4 {
        return false;
    }
    let magic = [bytes[0], bytes[1], bytes[2], bytes[3]];
    matches!(
        magic,
        [0xCF, 0xFA, 0xED, 0xFE]
            | [0xFE, 0xED, 0xFA, 0xCF]
            | [0xCE, 0xFA, 0xED, 0xFE]
            | [0xFE, 0xED, 0xFA, 0xCE]
            | [0xCA, 0xFE, 0xBA, 0xBE]
            | [0xBE, 0xBA, 0xFE, 0xCA]
            | [0xCA, 0xFE, 0xBA, 0xBF]
            | [0xBF, 0xBA, 0xFE, 0xCA]
    )
}

/// Classify a pack file from its first bytes.
pub fn classify_pack(prefix: &[u8]) -> Result<PackFormat> {
    if looks_like_macho(prefix) {
        return Ok(PackFormat::Macho);
    }
    if is_placeholder_pack(prefix) {
        return Ok(PackFormat::Placeholder);
    }
    Err(PackError::invalid(
        "not a Mach-O dynamic library (and not a 3ds2apple placeholder); \
build the pack with scripts/build-game-pack.sh on macOS, or use --fake for a preview",
    ))
}

fn read_prefix(path: &Path, limit: usize) -> Result<Vec<u8>> {
    let mut file = File::open(path).map_err(|error| PackError::io(path, error))?;
    let mut buffer = vec![0_u8; limit];
    let mut filled = 0;
    while filled < limit {
        match file.read(&mut buffer[filled..]) {
            Ok(0) => break,
            Ok(read) => filled += read,
            Err(error) => return Err(PackError::io(path, error)),
        }
    }
    buffer.truncate(filled);
    Ok(buffer)
}

/// Remove a package directory (the caller removes the queue entry separately).
pub fn remove_package_dir(dir: &Path) -> Result<()> {
    match std::fs::remove_dir_all(dir) {
        Ok(()) => Ok(()),
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => Ok(()),
        Err(error) => Err(PackError::io(dir, error)),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::rom::test_support::{synthetic_ncsd, write_rom};
    use tempfile::tempdir;

    fn rom_info(dir: &Path) -> RomInfo {
        let path = dir.join("Pokemon Y.cci");
        write_rom(
            &path,
            &synthetic_ncsd(0x0004_0000_0005_5E00, "CTR-P-EK2A", 8),
        );
        rom::detect_rom(&path).unwrap()
    }

    #[test]
    fn deterministic_game_info_json() {
        let temp = tempdir().unwrap();
        let rom = rom_info(temp.path());
        let info = GameInfo::new(&rom, "Pokémon Y", "CTR-P-EK2A", 1).unwrap();
        let first = info.to_json().unwrap();
        let second = info.to_json().unwrap();
        assert_eq!(first, second);
        let expected = format!(
            concat!(
                "{{\n",
                "  \"schemaVersion\": 1,\n",
                "  \"titleID\": \"0004000000055E00\",\n",
                "  \"displayName\": \"Pokémon Y\",\n",
                "  \"productCode\": \"CTR-P-EK2A\",\n",
                "  \"aotVersion\": 1,\n",
                "  \"saveNamespace\": \"0004000000055E00\",\n",
                "  \"packFile\": \"GamePack.dylib\",\n",
                "  \"rom\": {{\n",
                "    \"path\": \"{}\",\n",
                "    \"fileName\": \"Pokemon Y.cci\",\n",
                "    \"bytes\": 16896\n",
                "  }}\n",
                "}}\n"
            ),
            rom.path.display()
        );
        assert_eq!(first, expected);
        let reparsed = GameInfo::from_json(&first, Path::new("GameInfo.json")).unwrap();
        assert_eq!(reparsed, info);
    }

    #[test]
    fn validation_rejects_bad_metadata() {
        let mut info =
            GameInfo::new_without_rom("0004000000055E00", "Pokémon Y", "CTR-P-EK2A", 1).unwrap();
        assert!(info.validate().is_ok());

        info.schema_version = 2;
        assert!(info.validate().is_err());
        info.schema_version = 1;
        info.title_id = "0004000000055e00".to_string();
        assert!(info.validate().is_err());
        info.title_id = "0004000000055E00".to_string();
        info.display_name = " two\nlines".to_string();
        assert!(info.validate().is_err());
        info.display_name = "Pokémon Y".to_string();
        info.save_namespace = "other".to_string();
        assert!(info.validate().is_err());
        info.save_namespace = "0004000000055E00".to_string();
        info.pack_file = "other.dylib".to_string();
        assert!(info.validate().is_err());
        info.pack_file = GAME_PACK_FILE.to_string();
        info.aot_version = 0;
        assert!(info.validate().is_err());
    }

    #[test]
    fn installs_placeholder_and_classifies_packs() {
        let temp = tempdir().unwrap();
        let rom = rom_info(temp.path());
        let info = GameInfo::new(&rom, "Pokémon Y", "CTR-P-EK2A", 1).unwrap();
        let dir = package_dir(temp.path(), &info.title_id);
        info.write(&dir).unwrap();
        let built = install_placeholder_pack(&dir, "0004000000055E00").unwrap();
        let pack = built.pack.as_ref().unwrap();
        assert_eq!(pack.format, PackFormat::Placeholder);
        assert_eq!(
            pack.bytes as usize,
            placeholder_pack_bytes("0004000000055E00").len()
        );
        assert_eq!(
            pack.sha256,
            builder_core::hash::sha256_hex(&placeholder_pack_bytes("0004000000055E00"))
        );
        let report = verify_package(&dir).unwrap();
        assert!(report.ok);
        assert!(report
            .issues
            .iter()
            .any(|issue| issue.contains("placeholder")));

        assert!(looks_like_macho(&[0xCF, 0xFA, 0xED, 0xFE, 0]));
        assert!(looks_like_macho(&[0xCA, 0xFE, 0xBA, 0xBE, 0]));
        assert!(!looks_like_macho(&[0x4D, 0x5A, 0, 0]));
        assert_eq!(
            classify_pack(&[0xCF, 0xFA, 0xED, 0xFE]).unwrap(),
            PackFormat::Macho
        );
        assert!(classify_pack(b"hello").is_err());
    }

    #[test]
    fn verifies_and_lists_packages() {
        let temp = tempdir().unwrap();
        let rom = rom_info(temp.path());
        let info = GameInfo::new(&rom, "Pokémon Y", "CTR-P-EK2A", 1).unwrap();
        let dir = package_dir(temp.path(), &info.title_id);
        info.write(&dir).unwrap();
        assert_eq!(summarize_package(&dir).unwrap().state, PackageState::Queued);
        install_placeholder_pack(&dir, &info.title_id).unwrap();
        assert_eq!(summarize_package(&dir).unwrap().state, PackageState::Built);
        std::fs::write(dir.join(GAME_PACK_FILE), b"tampered").unwrap();
        let report = verify_package(&dir).unwrap();
        assert!(!report.ok);
        assert!(report.issues.iter().any(|issue| issue.contains("SHA256")));

        assert_eq!(list_package_dirs(temp.path()).unwrap().len(), 1);
        assert_eq!(read_package(&dir).unwrap().display_name, "Pokémon Y");
    }

    #[test]
    fn directory_name_must_match_title() {
        let temp = tempdir().unwrap();
        let rom = rom_info(temp.path());
        let info = GameInfo::new(&rom, "Pokémon Y", "CTR-P-EK2A", 1).unwrap();
        let wrong = temp.path().join(PACKAGES_DIR).join("000400000011C500");
        info.write(&wrong).unwrap();
        assert!(read_package(&wrong)
            .unwrap_err()
            .to_string()
            .contains("does not match"));
    }

    #[test]
    fn install_rom_copies_hashes_and_records_it() {
        let temp = tempdir().unwrap();
        let rom = rom_info(temp.path());
        let info = GameInfo::new(&rom, "Pokémon Y", "CTR-P-EK2A", 1).unwrap();
        let dir = package_dir(temp.path(), &info.title_id);
        info.write(&dir).unwrap();
        install_placeholder_pack(&dir, &info.title_id).unwrap();

        let installed = install_rom(&dir, &rom.path).unwrap();
        assert_eq!(installed.rom_file.as_deref(), Some("GameRom.cci"));
        assert_eq!(installed.rom_bytes, Some(rom.bytes));
        let copy = dir.join("GameRom.cci");
        assert!(copy.is_file());
        let hash = builder_core::hash::sha256_file(&copy).unwrap();
        assert_eq!(installed.rom_sha256.as_deref(), Some(hash.sha256.as_str()));
        // The manifest on disk carries the same triplet.
        let manifest = GameInfo::read(&dir).unwrap();
        assert_eq!(manifest.rom_file, installed.rom_file);
        assert_eq!(manifest.rom_sha256, installed.rom_sha256);
        assert_eq!(manifest.rom_bytes, installed.rom_bytes);
        let report = verify_package(&dir).unwrap();
        assert!(report.ok, "unexpected issues: {:?}", report.issues);
    }

    #[test]
    fn install_rom_from_the_packages_own_copy_is_safe() {
        let temp = tempdir().unwrap();
        let rom = rom_info(temp.path());
        let info = GameInfo::new(&rom, "Pokémon Y", "CTR-P-EK2A", 1).unwrap();
        let dir = package_dir(temp.path(), &info.title_id);
        info.write(&dir).unwrap();
        let first = install_rom(&dir, &rom.path).unwrap();
        let copy = dir.join("GameRom.cci");
        let bytes_before = std::fs::metadata(&copy).unwrap().len();

        // Re-recording with the package's own copy must not truncate it
        // (std::fs::copy on the same path would zero the file).
        let again = install_rom(&dir, &copy).unwrap();
        assert_eq!(again.rom_sha256, first.rom_sha256);
        assert_eq!(again.rom_bytes, first.rom_bytes);
        assert_eq!(std::fs::metadata(&copy).unwrap().len(), bytes_before);
        assert!(verify_package(&dir).unwrap().ok);
    }

    #[test]
    fn cia_is_a_canonical_package_rom() {
        let name = game_rom_file_name(Path::new("MHXX (Japan)-dec.cia")).unwrap();
        assert_eq!(name, "GameRom.cia");
        assert!(is_game_rom_file_name(&name));
        assert!(game_rom_file_name(Path::new("x.dds")).is_err());
    }

    #[test]
    fn install_rom_rejects_unsupported_extensions() {
        let temp = tempdir().unwrap();
        let rom = rom_info(temp.path());
        let info = GameInfo::new(&rom, "Pokémon Y", "CTR-P-EK2A", 1).unwrap();
        let dir = package_dir(temp.path(), &info.title_id);
        info.write(&dir).unwrap();
        let unsupported = temp.path().join("game.dds");
        std::fs::write(&unsupported, b"not a bootable image").unwrap();
        let error = install_rom(&dir, &unsupported).unwrap_err().to_string();
        assert!(error.contains(".dds"), "{error}");
        assert!(!dir.join("GameRom.dds").exists());
    }

    #[test]
    fn install_rom_accepts_a_decrypted_cia_copy() {
        let temp = tempdir().unwrap();
        let rom = rom_info(temp.path());
        let info = GameInfo::new(&rom, "Pokémon Y", "CTR-P-EK2A", 1).unwrap();
        let dir = package_dir(temp.path(), &info.title_id);
        info.write(&dir).unwrap();
        let cia = temp.path().join("game.cia");
        // install_rom only hashes/copies the container; it does not parse it, so
        // a same-size placeholder exercises the CIA extension path without a ROM.
        std::fs::write(&cia, vec![0_u8; rom.bytes as usize]).unwrap();
        let installed = install_rom(&dir, &cia).unwrap();
        assert_eq!(installed.rom_file.as_deref(), Some("GameRom.cia"));
        assert!(dir.join("GameRom.cia").is_file());
        assert!(verify_package(&dir).unwrap().ok);
    }

    #[test]
    fn bundled_rom_fields_must_be_a_complete_triplet() {
        let mut info =
            GameInfo::new_without_rom("0004000000055E00", "Pokémon Y", "CTR-P-EK2A", 1).unwrap();
        info.rom_file = Some("GameRom.cci".to_string());
        assert!(info.validate().is_err(), "rom_file alone must be refused");
        info.rom_sha256 = Some("a".repeat(64));
        assert!(info.validate().is_err(), "rom_bytes must be present too");
        info.rom_bytes = Some(16_896);
        assert!(info.validate().is_ok());

        info.rom_file = Some("GameRom.cia".to_string());
        assert!(info.validate().is_ok(), "a decrypted CIA is a bootable package ROM");
        info.rom_file = Some("GameRom.dds".to_string());
        assert!(info.validate().is_err(), "unknown container must be refused");
        info.rom_file = Some("../GameRom.cci".to_string());
        assert!(info.validate().is_err(), "path traversal must be refused");
        info.rom_file = Some("GameRom.cci".to_string());
        info.rom_sha256 = Some("A".repeat(64));
        assert!(
            info.validate().is_err(),
            "upper-case sha256 must be refused"
        );
        info.rom_sha256 = Some("a".repeat(64));
        info.rom_bytes = Some(0);
        assert!(info.validate().is_err(), "zero-size ROM must be refused");
    }

    #[test]
    fn bundled_rom_verification_detects_tampering() {
        let temp = tempdir().unwrap();
        let rom = rom_info(temp.path());
        let info = GameInfo::new(&rom, "Pokémon Y", "CTR-P-EK2A", 1).unwrap();
        let dir = package_dir(temp.path(), &info.title_id);
        info.write(&dir).unwrap();
        let installed = install_rom(&dir, &rom.path).unwrap();
        let copy = dir.join("GameRom.cci");
        let size = installed.rom_bytes.unwrap() as usize;

        // Wrong size: append one byte.
        let mut bytes = std::fs::read(&copy).unwrap();
        bytes.push(0xFF);
        std::fs::write(&copy, &bytes).unwrap();
        let report = verify_package(&dir).unwrap();
        assert!(!report.ok);
        assert!(
            report
                .issues
                .iter()
                .any(|issue| issue.contains("bundled ROM") && issue.contains("bytes")),
            "{:?}",
            report.issues
        );

        // Right size, different bytes: SHA256 mismatch.
        bytes.truncate(size);
        bytes[0] = bytes[0].wrapping_add(1);
        std::fs::write(&copy, &bytes).unwrap();
        let report = verify_package(&dir).unwrap();
        assert!(!report.ok);
        assert!(
            report.issues.iter().any(|issue| issue.contains("SHA256")),
            "{:?}",
            report.issues
        );
    }

    #[test]
    #[test]
    fn records_and_validates_the_region() {
        let info = GameInfo::new_without_rom("0004000000055E00", "Game", "", 1).unwrap();
        assert!(info.region.is_empty());
        let json = info.to_json().unwrap();
        assert!(!json.contains("region"), "{json}");
        // Old manifests without the additive field keep parsing.
        assert!(GameInfo::from_json(&json, std::path::Path::new("GameInfo.json")).is_ok());

        let mut info = info;
        info.region = "EU+AU".to_string();
        assert!(info.validate().is_ok());
        let json = info.to_json().unwrap();
        assert!(json.contains("\"region\": \"EU+AU\""), "{json}");

        info.region = "two\nlines".to_string();
        assert!(info.validate().is_err());
        info.region = "x".repeat(41);
        assert!(info.validate().is_err());
    }

    #[test]
    fn records_localized_titles_publisher_and_cover_path() {
        let temp = tempdir().unwrap();
        let rom = rom_info(temp.path());
        let mut info = GameInfo::new(&rom, "Test Game", "CTR-P-EK2A", 1).unwrap();
        assert!(info.display_names.is_empty());
        assert!(info.publisher.is_empty());
        info.display_names
            .insert("en".to_string(), "Test Game".to_string());
        info.display_names
            .insert("ja".to_string(), "テスト".to_string());
        info.publisher = "Example".to_string();
        info.cover_path = Some(COVER_FILE.to_string());
        info.cover_source = Some(CoverSource::Smdh);
        let json = info.to_json().unwrap();
        assert!(json.contains("\"displayNames\": {"), "{json}");
        let en = json.find("\"en\": \"Test Game\"").expect("en title");
        let ja = json.find("\"ja\": \"テスト\"").expect("ja title");
        assert!(en < ja, "BTreeMap order must be deterministic: {json}");
        assert!(json.contains("\"publisher\": \"Example\""), "{json}");
        assert!(json.contains("\"coverPath\": \"cover.png\""), "{json}");
        assert!(json.contains("\"coverSource\": \"smdh\""), "{json}");
        assert_eq!(
            GameInfo::from_json(&json, Path::new("GameInfo.json")).unwrap(),
            info
        );

        // Invalid metadata is refused before anything is written.
        info.display_names
            .insert("xx".to_string(), "Nope".to_string());
        assert!(info.validate().is_err());
        info.display_names.remove("xx");
        info.cover_path = Some("../cover.png".to_string());
        assert!(info.validate().is_err());
        info.cover_path = Some(COVER_FILE.to_string());
        // coverSource requires coverPath.
        info.cover_source = Some(CoverSource::User);
        info.cover_path = None;
        assert!(info.validate().is_err());
        info.cover_path = Some(COVER_FILE.to_string());
        info.publisher = "two\nlines".to_string();
        assert!(info.validate().is_err());
        info.publisher = "Example".to_string();
        assert!(info.validate().is_ok());
    }

    #[test]
    fn manifests_without_cover_source_stay_readable() {
        // A manifest written before coverSource existed must keep parsing: its
        // recorded coverPath is treated as an extracted SMDH cover.
        let temp = tempdir().unwrap();
        let rom = rom_info(temp.path());
        let mut info = GameInfo::new(&rom, "Test Game", "CTR-P-EK2A", 1).unwrap();
        info.cover_path = Some(COVER_FILE.to_string());
        let json = info.to_json().unwrap();
        assert!(!json.contains("coverSource"), "{json}");
        let parsed = GameInfo::from_json(&json, Path::new("GameInfo.json")).unwrap();
        assert_eq!(parsed.cover_path.as_deref(), Some(COVER_FILE));
        assert_eq!(parsed.cover_source, None);
    }

    #[test]
    fn covers_are_extracted_once_and_user_covers_are_kept() {
        let temp = tempdir().unwrap();
        let path = temp.path().join("game.cci");
        let smdh = crate::smdh::test_support::synthetic_smdh(&[
            (0, "テスト", "Example"),
            (1, "Test Game", "Example"),
        ]);
        write_rom(
            &path,
            &crate::rom::test_support::synthetic_ncsd_with_smdh(
                0x0004_0000_0005_5E00,
                "CTR-P-EK2A",
                &smdh,
            ),
        );
        let rom = rom::detect_rom(&path).unwrap();
        let mut info = GameInfo::new(&rom, "Test Game", "CTR-P-EK2A", 1).unwrap();
        assert_eq!(info.display_names.len(), 2);
        assert_eq!(info.publisher, "Example");
        let dir = package_dir(temp.path(), &info.title_id);
        info.write(&dir).unwrap();

        // The first import extracts the large icon from 0x24C0 as cover.png.
        let extracted_state = ensure_cover(&dir, &path, None, false).unwrap();
        assert_eq!(
            extracted_state,
            CoverState {
                present: true,
                source: Some(CoverSource::Smdh)
            }
        );
        assert!(info.set_cover(extracted_state));
        info.write(&dir).unwrap();
        let extracted = std::fs::read(dir.join(COVER_FILE)).unwrap();
        assert!(
            extracted.starts_with(b"\x89PNG\r\n\x1a\n"),
            "extracted cover is a PNG"
        );

        // A normal re-import keeps the extracted cover untouched.
        let kept = ensure_cover(&dir, &path, Some(&info), false).unwrap();
        assert_eq!(kept, extracted_state);
        assert_eq!(std::fs::read(dir.join(COVER_FILE)).unwrap(), extracted);

        // A forced re-import re-extracts it (deterministic PNG), which heals
        // the garbled cover written by an older build.
        std::fs::write(dir.join(COVER_FILE), b"garbled rainbow noise").unwrap();
        let healed = ensure_cover(&dir, &path, Some(&info), true).unwrap();
        assert_eq!(healed.source, Some(CoverSource::Smdh));
        assert_eq!(std::fs::read(dir.join(COVER_FILE)).unwrap(), extracted);

        // A cover the manifest does not know about is user data: never touched.
        std::fs::write(dir.join(COVER_FILE), b"user cover").unwrap();
        info.cover_path = None;
        info.cover_source = None;
        let user_cover = ensure_cover(&dir, &path, Some(&info), true).unwrap();
        assert_eq!(
            user_cover,
            CoverState {
                present: true,
                source: Some(CoverSource::User)
            }
        );
        assert_eq!(std::fs::read(dir.join(COVER_FILE)).unwrap(), b"user cover");

        // A legacy manifest (coverPath but no coverSource) is treated as an
        // extracted cover, so one forced re-import repairs it.
        info.cover_path = Some(COVER_FILE.to_string());
        info.cover_source = None;
        std::fs::write(dir.join(COVER_FILE), b"old garbled cover").unwrap();
        let legacy = ensure_cover(&dir, &path, Some(&info), true).unwrap();
        assert_eq!(legacy.source, Some(CoverSource::Smdh));
        assert_eq!(std::fs::read(dir.join(COVER_FILE)).unwrap(), extracted);

        // A ROM without an icon/ExeFS yields no cover.
        let plain = temp.path().join("plain.cci");
        write_rom(
            &plain,
            &synthetic_ncsd(0x0004_0000_0011_C500, "CTR-P-ECLA", 1),
        );
        let other = GameInfo::new_without_rom("000400000011C500", "Other", "", 1).unwrap();
        let other_dir = package_dir(temp.path(), &other.title_id);
        assert_eq!(
            ensure_cover(&other_dir, &plain, None, false).unwrap(),
            CoverState::default()
        );
        assert!(!other_dir.join(COVER_FILE).exists());
    }
}
