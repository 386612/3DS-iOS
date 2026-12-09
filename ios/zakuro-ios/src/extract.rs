//! Cheat extraction: recording what a running plugin's cheats write, and
//! turning the recording into Gateway lines for the player's own cheat file.
//!
//! A plugin's cheats are programs, not code lists, so there is nothing to
//! read out of the .3gx file. Instead the core journals the writes plugin
//! code makes to the game's memory while a recording runs (see
//! `zakuro_core::memory::Memory::extract_begin`), and this module classifies
//! the journal when the recording stops:
//!
//! - a write that always lands with the same value becomes a plain write
//!   line (0/1/2 by size), thru a `D3` offset when the address does not fit
//!   a line's own address field;
//! - one that only lands while the same buttons are held every time, with
//!   frames in the recording where they were not, is wrapped in a `DD`
//!   button condition;
//! - anything whose value changes as it runs depends on what it read, and
//!   no fixed code can say it: it is reported as unconvertible, never
//!   guessed at.
//!
//! The result is JSON for the app: the lines to preview and append to the
//! cheat file (thru the ordinary cheat document flow, so the file keeps
//! one writer), and the writes that would not convert, with why.

use std::cell::RefCell;
use std::collections::HashMap;
use std::ffi::{c_char, c_void, CString};

use zakuro_core::memory::{ExtractJournal, ExtractWrite};
use zakuro_core::System;

use crate::cheats::ZK_CHEATS_MAX_LINES;
use crate::set_last_error;

/// `zk_extract_*`: the system handle was NULL.
pub const ZK_EXTRACT_BAD_HANDLE: i32 = -1;

thread_local! {
    /// Last JSON document `zk_extract_finish` returned on the current thread.
    static EXTRACT_JSON: RefCell<CString> = RefCell::new(CString::default());
}

/// A set of writes to one address at one size, in first-seen order.
struct Group {
    addr: u32,
    size: u8,
    /// the value every write landed with, while they all agree
    value: u32,
    /// the writes disagreed on the value: what was written depends on
    /// what the code read, so no fixed line can reproduce it
    varies: bool,
    /// how many writes the group holds
    writes: usize,
    /// the distinct values seen, counted only while the group varies and
    /// only up to a cap (the count is for the report, not the logic)
    values: usize,
    /// the buttons held at every write in the group (AND of their pads)
    pad_and: u32,
}

/// What classification made of a journal.
struct Classified {
    lines: Vec<String>,
    converted: usize,
    unconvertible: Vec<Unconvertible>,
}

/// A group no fixed code can reproduce, and why not.
struct Unconvertible {
    addr: u32,
    size: u8,
    writes: usize,
    values: usize,
    reason: &'static str,
}

/// Groups a journal's writes by address and size, in first-seen order.
fn group(writes: &[ExtractWrite]) -> Vec<Group> {
    let mut groups: Vec<Group> = Vec::new();
    let mut seen: HashMap<(u32, u8), usize> = HashMap::new();
    for write in writes {
        let key = (write.addr, write.size);
        match seen.get(&key) {
            Some(&index) => {
                let group = &mut groups[index];
                group.writes += 1;
                group.pad_and &= write.pad;
                if write.value != group.value {
                    if !group.varies {
                        group.varies = true;
                        group.values = 2;
                    } else if group.values < 1000 {
                        group.values += 1;
                    }
                }
            }
            None => {
                seen.insert(key, groups.len());
                groups.push(Group {
                    addr: write.addr,
                    size: write.size,
                    value: write.value,
                    varies: false,
                    writes: 1,
                    values: 1,
                    pad_and: write.pad,
                });
            }
        }
    }
    groups
}

/// The button mask a group is gated by, if it is: every write landed with
/// the mask held, and the recording has frames where it was not held, so
/// the mask is what lets the write happen rather than a habit of the
/// player's hands during the whole recording.
fn gate(group: &Group, frame_pads: &[u32]) -> Option<u32> {
    if group.pad_and == 0 {
        return None;
    }
    frame_pads.iter().any(|&pad| pad & group.pad_and != group.pad_and).then_some(group.pad_and)
}

/// Appends the lines one constant group needs to `lines`, keeping the
/// emitter's offset state in `offset` (None when a button block may have
/// left it anywhere). Returns false when the line limit would be passed.
fn emit(lines: &mut Vec<String>, offset: &mut Option<u32>, group: &Group) -> bool {
    let kind: u32 = match group.size {
        4 => 0,
        2 => 1,
        _ => 2,
    };
    let needed = if group.addr < 0x1000_0000 { 0 } else { group.addr };
    let mut extra = 0;
    if *offset != Some(needed) {
        extra += 1;
    }
    if lines.len() + extra + 1 > ZK_CHEATS_MAX_LINES {
        return false;
    }
    if *offset != Some(needed) {
        lines.push(format!("D3000000 {needed:08X}"));
        *offset = Some(needed);
    }
    let first = (kind << 28) | (group.addr - needed);
    lines.push(format!("{first:08X} {:08X}", group.value));
    true
}

/// Classifies a finished recording into Gateway lines and the writes that
/// would not convert.
fn classify(journal: &ExtractJournal) -> Classified {
    let groups = group(&journal.writes);
    let mut lines: Vec<String> = Vec::new();
    let mut converted = 0;
    let mut unconvertible: Vec<Unconvertible> = Vec::new();
    let mut offset: Option<u32> = Some(0);

    // plain writes first, in address order so the file reads steadily
    let mut plain: Vec<&Group> = groups.iter().filter(|g| !g.varies && gate(g, &journal.frame_pads).is_none()).collect();
    plain.sort_by_key(|g| g.addr);
    let mut over_limit: Vec<&Group> = Vec::new();
    for group in plain {
        if emit(&mut lines, &mut offset, group) {
            converted += 1;
        } else {
            over_limit.push(group);
        }
    }

    // then one button block per distinct mask
    let mut masks: Vec<u32> = Vec::new();
    for group in groups.iter().filter(|g| !g.varies) {
        if let Some(mask) = gate(group, &journal.frame_pads) {
            if !masks.contains(&mask) {
                masks.push(mask);
            }
        }
    }
    masks.sort_unstable();
    for mask in masks {
        let mut gated: Vec<&Group> = groups
            .iter()
            .filter(|g| !g.varies && gate(g, &journal.frame_pads) == Some(mask))
            .collect();
        gated.sort_by_key(|g| g.addr);
        // the block costs its condition and its closing line too
        if lines.len() + 2 > ZK_CHEATS_MAX_LINES {
            over_limit.extend(gated);
            continue;
        }
        lines.push(format!("DD000000 {mask:08X}"));
        // inside the block the offset starts where the lines b4 it left it;
        // after it, the offset is only known if the block left it there too
        // (a failed condition runs none of the block's own offset lines)
        let entry_offset = offset;
        let mut block_offset = offset;
        let mut done = 0;
        for group in gated {
            if emit(&mut lines, &mut block_offset, group) {
                done += 1;
            } else {
                over_limit.push(group);
            }
        }
        lines.push(format!("{:08X} {:08X}", 0xD000_0000u32, 0u32));
        converted += done;
        if block_offset != entry_offset {
            offset = None;
        }
    }

    if offset != Some(0) && !lines.is_empty() {
        lines.push(format!("{:08X} {:08X}", 0xD200_0000u32, 0u32));
    }

    for group in groups.iter().filter(|g| g.varies) {
        unconvertible.push(Unconvertible {
            addr: group.addr,
            size: group.size,
            writes: group.writes,
            values: group.values,
            reason: "value varies",
        });
    }
    for group in over_limit {
        unconvertible.push(Unconvertible {
            addr: group.addr,
            size: group.size,
            writes: group.writes,
            values: 1,
            reason: "line limit",
        });
    }
    unconvertible.sort_by_key(|u| u.addr);

    Classified { lines, converted, unconvertible }
}

/// The JSON document `zk_extract_finish` reports a classification in.
fn report(journal: &ExtractJournal, classified: &Classified) -> String {
    let mut json = String::new();
    json.push_str("{\"frames\":");
    json.push_str(&journal.frame_pads.len().to_string());
    json.push_str(",\"writes\":");
    json.push_str(&journal.writes.len().to_string());
    json.push_str(",\"overflowed\":");
    json.push_str(if journal.overflowed { "true" } else { "false" });
    json.push_str(",\"converted\":");
    json.push_str(&classified.converted.to_string());
    json.push_str(",\"lines\":[");
    for (index, line) in classified.lines.iter().enumerate() {
        if index > 0 {
            json.push(',');
        }
        json.push_str(&format!("\"{line}\""));
    }
    json.push_str("],\"unconvertible\":[");
    for (index, item) in classified.unconvertible.iter().enumerate() {
        if index > 0 {
            json.push(',');
        }
        json.push_str(&format!(
            "{{\"addr\":\"0x{:08X}\",\"size\":{},\"writes\":{},\"values\":{},\"reason\":\"{}\"}}",
            item.addr, item.size, item.writes, item.values, item.reason
        ));
    }
    json.push_str("]}");
    json
}

/// Starts a cheat-extraction recording on the system: from the next frame,
/// the writes plugin code makes to the game's memory are journaled until
/// [`zk_extract_finish`] or [`zk_extract_cancel`]. A recording already
/// running is dropped and started over.
///
/// Returns 0, or [`ZK_EXTRACT_BAD_HANDLE`] for a NULL handle.
///
/// Call it on the runtime's serial queue.
#[no_mangle]
pub extern "C" fn zk_extract_begin(system: *mut c_void) -> i32 {
    // SAFETY: `system` is either NULL or a live handle from `zk_create`, used
    // exclusively here on the serial queue that owns it.
    let Some(system) = (unsafe { (system as *mut System).as_mut() }) else {
        return ZK_EXTRACT_BAD_HANDLE;
    };
    system.memory.extract_begin();
    0
}

/// Drops a recording without reading it. Returns 0, or
/// [`ZK_EXTRACT_BAD_HANDLE`] for a NULL handle.
#[no_mangle]
pub extern "C" fn zk_extract_cancel(system: *mut c_void) -> i32 {
    // SAFETY: as `zk_extract_begin`.
    let Some(system) = (unsafe { (system as *mut System).as_mut() }) else {
        return ZK_EXTRACT_BAD_HANDLE;
    };
    system.memory.extract_cancel();
    0
}

/// Ends the recording and classifies its journal, returning a JSON document
/// (see the module docs) as a thread-local C string that stays valid until
/// the next `zk_extract_finish` on this thread. With no recording running,
/// the document reports an empty journal.
///
/// Returns NULL only for a NULL handle, with the reason in
/// [`crate::zk_last_error`].
#[no_mangle]
pub extern "C" fn zk_extract_finish(system: *mut c_void) -> *const c_char {
    // SAFETY: as `zk_extract_begin`.
    let Some(system) = (unsafe { (system as *mut System).as_mut() }) else {
        set_last_error("zk_extract_finish: system handle is NULL");
        return std::ptr::null();
    };
    let journal = system.memory.extract_take().unwrap_or_default();
    let classified = classify(&journal);
    let document = report(&journal, &classified);
    EXTRACT_JSON.with(|slot| {
        *slot.borrow_mut() = CString::new(document).unwrap_or_default();
        slot.borrow().as_ptr()
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn write(addr: u32, value: u32, size: u8, pad: u32) -> ExtractWrite {
        ExtractWrite { addr, value, size, pad }
    }

    fn journal(writes: Vec<ExtractWrite>, frame_pads: Vec<u32>) -> ExtractJournal {
        ExtractJournal { writes, frame_pads, overflowed: false }
    }

    #[test]
    fn a_constant_write_becomes_a_plain_line() {
        let j = journal(vec![write(0x0010_0030, 7, 4, 0), write(0x0010_0030, 7, 4, 0)], vec![0, 0]);
        let c = classify(&j);
        assert_eq!(c.lines, ["00100030 00000007"]);
        assert_eq!(c.converted, 1);
        assert!(c.unconvertible.is_empty());
    }

    #[test]
    fn a_high_address_goes_thru_an_offset() {
        let j = journal(vec![write(0x1400_1234, 0x63, 2, 0)], vec![0]);
        let c = classify(&j);
        assert_eq!(c.lines, ["D3000000 14001234", "10000000 00000063", "D2000000 00000000"]);
    }

    #[test]
    fn a_button_held_write_gets_a_condition() {
        // A is bit 0; the write only lands while it is held, and the
        // recording has frames where it is not
        let j = journal(
            vec![write(0x0010_0050, 0xCC, 1, 1), write(0x0010_0050, 0xCC, 1, 1)],
            vec![0, 1, 1, 0],
        );
        let c = classify(&j);
        assert_eq!(c.lines, ["DD000000 00000001", "20100050 000000CC", "D0000000 00000000"]);
        assert_eq!(c.converted, 1);
    }

    #[test]
    fn a_button_held_the_whole_recording_stays_plain() {
        // no frame without the button: nothing proves the write is gated
        let j = journal(vec![write(0x0010_0050, 0xCC, 1, 1)], vec![1, 1]);
        let c = classify(&j);
        assert_eq!(c.lines, ["20100050 000000CC"]);
    }

    #[test]
    fn a_varying_write_is_unconvertible() {
        let j = journal(
            vec![write(0x0010_0060, 5, 4, 0), write(0x0010_0060, 9, 4, 0)],
            vec![0, 0],
        );
        let c = classify(&j);
        assert!(c.lines.is_empty());
        assert_eq!(c.unconvertible.len(), 1);
        assert_eq!(c.unconvertible[0].reason, "value varies");
        assert_eq!(c.unconvertible[0].writes, 2);
    }

    #[test]
    fn the_report_is_json_with_the_lines_and_the_rest() {
        let j = journal(vec![write(0x0010_0030, 7, 4, 0)], vec![0]);
        let text = report(&j, &classify(&j));
        assert!(text.contains("\"lines\":[\"00100030 00000007\"]"), "{text}");
        assert!(text.contains("\"converted\":1"), "{text}");
    }
}
