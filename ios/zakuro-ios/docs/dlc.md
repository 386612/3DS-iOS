# Downloadable content (DLC)

> 0.4.1 · the data contract between the launcher, the iOS app and the runtime,
> and the C ABI the app calls. The Rust side is `src/dlc.rs` and the two
> functions at the end of `src/lib.rs`; the Swift bridging header is
> `ios/ZakuroBridge.h` (keep it in step with this file).

A game's DLC are data packs it opens by content index (each content is an NCCH
with a RomFS, an archive, never code). They ship as decrypted CIAs. The runtime
does **not** discover them and has no folder contract of its own: the app owns
the folder layout and hands the file paths to the load.

## Data contract

- The launcher pushes the title's decrypted DLC CIAs to
  `Documents/Games/<BASE_TITLE_ID>/dlc/*.cia` (several files allowed). This is
  the same base folder that holds `GameRom.<cci|3ds|cia>`, `GameInfo.json` and
  `update.cia`.
- The iOS app scans that folder itself (after a push or at launch, the same time
  it resolves the base game) and keeps the file list in the order it found it.
- Before calling `zk_create` / `zk_create_presented` for a game, the app calls
  `zk_set_dlc_paths` with the paths. The next load validates them and attaches
  what passes.
- The update CIA is a separate path (`zk_set_update_path`, `update.cia`); DLC
  never goes through it, because an update replaces executable code while DLC
  only adds data.

The runtime never modifies, moves or deletes these files; it only maps and reads
them. The app's own list is the source of truth for the UI.

## C ABI

```c
/* ios/ZakuroBridge.h */
int32_t zk_set_dlc_paths(const char *const *paths, uint32_t count);
const char *zk_dlc_status(zk_system_t system);
```

`zk_set_dlc_paths(paths, count)` stores the paths for the next load:

- `paths` is an array of `count` NUL-terminated UTF-8 paths to decrypted DLC
  CIAs. The runtime copies the strings; the array and strings only have to live
  for the duration of the call.
- `paths == NULL` or `count == 0` clears the setting: the next load runs the
  base game alone.
- The setting is process-wide, like `zk_set_update_path` and
  `zk_set_texture_packs`, and is read while a system loads. A system already
  loaded keeps the DLC it started with; call it again and create a new system to
  change the set.
- Returns `0` on success. Returns `-1` (and leaves the previous setting
  unchanged) for: a NULL array with a non-zero count, a NULL / non-UTF-8 / empty
  path in the array, or more than **64** files (a title's DLC is one or a few
  CIAs; the cap keeps a broken caller from making the runtime open an unbounded
  number of archives). The reason is in `zk_last_error()` on the calling
  thread.

`zk_dlc_status(system)` reports what the load that made `system` did with the
DLC paths, in one line (pointer owned by the library like
`zk_recompiled_status`; copy it, do not free it, read it on the same thread):

- no paths were set for that load:
  `no DLC: no DLC paths were set for the load that made this system`
- one DLC attached:
  `1 DLC attached; 0004008C00055D00 v1.1.0 from /…/dlc/0004008C00055D00.cia (1 of 1 contents, indexes [0])`
- with refusals:
  `no DLC attached; left out: /…/dlc/game.cia: it is a base game or update CIA (executable code), not DLC; DLC is data-only; note: …`
- a NULL handle gets a readable `no system: …` line instead of an error.

The report belongs to the load, not to the current pending paths: changing
`zk_set_dlc_paths` afterwards does not change it, and a new `zk_create` is needed
for a new set to attach.

### Swift use

```swift
// Before the load: hand the DLC files the launcher pushed for this title.
let urls = dlcFolderURLs(in: gameFolder)          // Documents/Games/<TID>/dlc/*.cia
var storage: [UnsafeMutablePointer<CChar>] = urls.compactMap { url in
    url.path.withCString { strdup($0) }
}
defer { storage.forEach { free($0) } }
var pointers = storage.map { UnsafePointer<CChar>?($0) }
let rc = pointers.withUnsafeMutableBufferPointer { buffer in
    zk_set_dlc_paths(buffer.baseAddress, UInt32(buffer.count))
}
if rc != 0 { /* zk_last_error(): bad argument; show it, keep the base game playable */ }

// After a successful zk_create(system):
let status = String(cString: zk_dlc_status(system))   // log it; show attached/left-out
```

The app should treat a refused DLC as "installed but not usable by the runtime"
with the reason from the status line, not as a failed launch: the base game is
loaded without it.

## Runtime behavior

`zk_create` / `zk_create_presented` run the preflight (in `src/dlc.rs`) before
the loader reads the ROM's DLC paths:

1. **Base title id.** The base ROM's executable NCCH header is read
   (`zakuro_fs::rom_program_id`: NCSD cartridge, game CIA or bare CXI). If it
   cannot be read, no DLC is attached and the status says why.
2. **Per file.**
   - it must exist and be a regular file;
   - it must be a **decrypted** DLC CIA: `Dlc::load` refuses encrypted content
     flags (`.cia is encrypted`), and an NCCH inside that is still encrypted is
     refused too;
   - its title id's **low 32 bits** must equal the base game's (the loader's own
     `same_game` rule: game / update / DLC differ only in the title id's high
     half — `00040000` / `0004000E` / `0004008C`). Another game's DLC is
     refused, not silently merged;
   - it must be a DLC title at all: a base game or update CIA offered as DLC is
     refused because those carry executable code, and DLC is data-only;
   - every content the TMD lists **that the file holds** must be a readable,
     decrypted RomFS archive, with no executable partition (DLC contents are
     archives, not programs);
   - a file that holds none of the contents its TMD lists is refused as
     incomplete; a file missing only some contents is attached with a note.
3. **Duplicate paths** of the same file attach once (noted). Two different files
   carrying the same DLC title attach the first and refuse the second (the
   runtime keeps one DLC per title id; the status says which one won).
4. **Only the accepted paths** are handed to the loader (`Config.dlc`). The
   loader logs each attached DLC with its title id, version, path and content
   indexes (patch 0028), and the app's status line has the same facts plus the
   refusals.

A refused file never fails the load: the base game runs, the log carries
`zk_create: DLC left out: <path>: <reason>`, and `zk_dlc_status` reports it.
Nothing about this changes the AOT-only path: DLC bytes are only read through
their RomFS by the FS service and are never executed, and the preflight itself
runs no guest code.

### Log lines (idevicesyslog)

```
zk_set_dlc_paths: the next load checks 1 DLC file(s) against the base game
zk_create: 1 of 1 DLC file(s) passed the preflight; DLC is data-only (read through its RomFS, never executed), so the AOT-only path is unchanged
zk[INFO] DLC 0004008C00055D00 v1.1.0 from /…/dlc/0004008C00055D00.cia, 1 of its 1 contents held, indexes [0], left out indexes []
zk_create: 1 DLC attached; 0004008C00055D00 v1.1.0 from /… (1 of 1 contents, indexes [0])
```

A refusal looks like:

```
zk_create: DLC left out: /…/dlc/encrypted.cia: the .cia is encrypted, DLC must be a decrypted CIA
zk_create: no DLC attached; left out: /…/dlc/encrypted.cia: …
```

## Title id rules

| Title | Title id | Example |
|---|---|---|
| base game | `00040000` + low half | `0004000000055D00` |
| update | `0004000E` + low half | `0004000E00055D00` |
| DLC | `0004008C` + low half | `0004008C00055D00` |

The runtime compares only the low 32 bits, exactly like the loader's
`same_game` for updates. The DLC's full title id is still reported in the log and
status, so a mixed-up folder is diagnosable.

## Limits

- The DLC set is one per loaded system: changing files or paths takes a new
  `zk_create`.
- One file per DLC title id attaches; split/multiple CIAs with content indexes of
  the same DLC title are not merged (the first file wins, the rest are refused
  with a status line). A title's DLC normally comes as one CIA.
- Only decrypted DLC CIAs are accepted; the runtime never decrypts (it has no
  keys, and keys never ship).
- DLC contents must be data archives. A file with an executable NCCH content is
  refused (this also keeps a mislabelled base-game CIA out of the data path).
- A refusal is never fatal; a load with every DLC refused still runs the base
  game.

## Tests

The Rust tests build synthetic decrypted CXI/CIA fixtures in memory
(`zakuro_fs::testing`; no commercial game data is committed or required) and
cover: a valid DLC, an encrypted CIA, DLC of another game (low half mismatch), a
base/update CIA offered as DLC, a file missing all or some contents, duplicate
paths, two files with the same DLC title, an encrypted content inside a
"decrypted" file, and an executable content. Two integration tests load a
synthetic base game through `zk_create`, one with a valid DLC and one with a
refused DLC, and check `System.dlc` and `zk_dlc_status`. See
`cargo test -p zakuro-ios` (94 tests at 0.4.1).
