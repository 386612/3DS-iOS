//! Local Play: a Zakuro room over the device's local network (0.6.1 product runtime).
//!
//! A room is how Zakuro's local wireless (UDS HLE) gets from one console to
//! another: `room::Server` listens on a TCP port and hands every member a
//! virtual MAC, `room::Connection` joins it, and a title loaded while the app
//! is in a room gets the room's `Link` in `System.room` (see
//! `crates/zakuro-core/src/room.rs` and `services/uds.rs`). This module owns
//! the process-wide room session the product "Local Play (experimental)" page
//! uses: one device opens a room (the server binds every interface and the
//! same process joins it over loopback), another device joins it by
//! `address` (IP:port).
//!
//! Product behaviour: a normal launch never calls these functions, so no load
//! attaches a room and every UDS call keeps the 0.6.0 answer (`WIRELESS_OFF`,
//! like a console with wireless switched off). Opening or joining a room is
//! explicit user action from the Local Play page; the room then persists across
//! title loads until the user leaves it, the room goes away, or the app quits.
//!
//! `zk_room_join` returns at once and joins on a background thread with a 5 s
//! deadline: the page keeps polling `zk_room_status_json` and the title
//! load/base flow is never blocked on the network. `zk_room_host` is
//! synchronous: opening the TCP listener and joining it over loopback is local
//! work, and it reports a failure (port in use, no permission) to the caller.
//!
//! Status is one JSON document (schema 2) for Swift; see the contract in
//! `ios/ZakuroBridge.h` and `ios/app/Sources/LocalPlayModel.swift` (ios-ui).
//! Layout:
//!
//! ```json
//! {"schema":2,
//!  "state":"off|hosting|joining|connected|failed|roomLost",
//!  "role":"none|host|guest",
//!  "room":{"name":"…","port":24873,"protocol":1,"passwordRequired":false},
//!  "address":"192.168.1.11:24873",
//!  "members":[{"nickname":"…","game":"…","mac":"02:5A:4B:00:00:01"}],
//!  "error":{"kind":"none|permissionDenied|unreachable|timeout|refusedVersion|refusedPassword|refusedFull|refusedNickname|badAddress|portInUse|roomLost|internal","message":"…"},
//!  "elapsedMs":0,
//!  "echo":{"sent":0,"received":0,"verified":0,"bytes":0}}
//! ```
//!
//! `error.kind` is the structured classification the page localises; `message`
//! is diagnostic text for logs only. The echo helpers are diagnostic-only
//! (hidden page in `THREEDS2APPLE_DIAG_LOCAL_PLAY` builds) and are not part of
//! the product API.
//!
//! Threading: the C ABI calls are safe from the app's main queue. The room
//! server/connection keep their own threads; this module only holds the
//! process-wide session behind a mutex and `attach` does no I/O.

use std::cell::RefCell;
use std::ffi::{c_char, CString};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::Mutex;
use std::time::{Duration, Instant};

use zakuro_core::room::{Connection, Link, Member, Server, BROADCAST};
use zakuro_core::System;

/// How long a background join may take before the status says it timed out.
/// The room's own connect/greeting patience is also 5 s (see room.rs), so an
/// unreachable host ends with the same answer from both sides.
pub(crate) const JOIN_TIMEOUT: Duration = Duration::from_secs(5);

/// How many members a room takes: the room's own maximum.
const ROOM_MAX_MEMBERS: usize = 16;

/// The room protocol the app speaks. Must equal `room.rs`'s private `VERSION`
/// (pinned Zakuro 14e5786: `const VERSION: u32 = 1`); the room server refuses a
/// different version with "the room is for another version of Zakuro".
const ROOM_PROTOCOL_VERSION: u32 = 1;

/// Product limits (Local Play page): a room name is 1..=32 UTF-8 bytes, a
/// nickname 1..=64 bytes, a room password at most 128 bytes. The page also
/// validates before calling; these checks keep a bad C string from opening a
/// room with an unusable advertisement name.
const MAX_ROOM_NAME_BYTES: usize = 32;
const MAX_NICKNAME_BYTES: usize = 64;
const MAX_PASSWORD_BYTES: usize = 128;

/// The largest echo message and how many the diagnostic page may send in one run.
const MAX_ECHO_BYTES: u32 = 16 * 1024;
const MAX_ECHO_MESSAGES: u32 = 1000;

/// The byte at `index` of an echo message: both ends check it, so a received
/// message is verified against the same pattern rather than only counted.
fn echo_byte(index: usize) -> u8 {
    (index % 251) as u8
}

/// Whether `body` is exactly one echo message (the pattern above, any length).
fn echo_pattern_matches(body: &[u8]) -> bool {
    body.iter()
        .enumerate()
        .all(|(index, byte)| *byte == echo_byte(index))
}

/// Structured failure classification the page localises (§3.5 of the design).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum ErrorKind {
    None,
    PermissionDenied,
    Unreachable,
    Timeout,
    RefusedVersion,
    RefusedPassword,
    RefusedFull,
    RefusedNickname,
    BadAddress,
    PortInUse,
    RoomLost,
    Internal,
}

impl ErrorKind {
    fn as_str(self) -> &'static str {
        match self {
            ErrorKind::None => "none",
            ErrorKind::PermissionDenied => "permissionDenied",
            ErrorKind::Unreachable => "unreachable",
            ErrorKind::Timeout => "timeout",
            ErrorKind::RefusedVersion => "refusedVersion",
            ErrorKind::RefusedPassword => "refusedPassword",
            ErrorKind::RefusedFull => "refusedFull",
            ErrorKind::RefusedNickname => "refusedNickname",
            ErrorKind::BadAddress => "badAddress",
            ErrorKind::PortInUse => "portInUse",
            ErrorKind::RoomLost => "roomLost",
            ErrorKind::Internal => "internal",
        }
    }
}

/// Classifies a `room::Connection::join` error message. The strings come from
/// pinned Zakuro room.rs: "could not reach …", "the room turned you away, …"
/// (version/password/full/nickname refusals), "the room did not answer, …".
fn classify_room_error(message: &str) -> ErrorKind {
    if message.contains("not an address") {
        return ErrorKind::BadAddress;
    }
    if message.contains("the room turned you away") {
        if message.contains("another version") {
            return ErrorKind::RefusedVersion;
        }
        if message.contains("password is wrong") {
            return ErrorKind::RefusedPassword;
        }
        if message.contains("room is full") {
            return ErrorKind::RefusedFull;
        }
        if message.contains("that nickname") {
            return ErrorKind::RefusedNickname;
        }
        return ErrorKind::Internal;
    }
    let lower = message.to_ascii_lowercase();
    if lower.contains("permission denied") || lower.contains("operation not permitted") {
        return ErrorKind::PermissionDenied;
    }
    if lower.contains("connection refused") {
        // The host is reachable but no room is listening any more (the room
        // ended or a saved address is stale): the page says the room is gone.
        return ErrorKind::RoomLost;
    }
    if lower.contains("no route to host")
        || lower.contains("network is unreachable")
        || lower.contains("host is down")
    {
        return ErrorKind::Unreachable;
    }
    if lower.contains("timed out")
        || lower.contains("did not answer")
        || lower.contains("would block")
    {
        return ErrorKind::Timeout;
    }
    ErrorKind::Internal
}

/// Classifies the `std::io::Error` a room host bind can fail with.
fn classify_io_error(error: &std::io::Error) -> ErrorKind {
    match error.kind() {
        std::io::ErrorKind::AddrInUse => ErrorKind::PortInUse,
        std::io::ErrorKind::PermissionDenied => ErrorKind::PermissionDenied,
        _ => classify_room_error(&error.to_string()),
    }
}

/// Counters for the diagnostic echo test; the status JSON carries them.
#[derive(Clone, Copy, Default)]
struct EchoStats {
    sent: u32,
    received: u32,
    verified: u32,
    bytes: u64,
}

/// The room this process holds open or is in.
struct Session {
    /// Distinguishes this attempt from a later one: a join thread that finishes
    /// after the app left (or after a newer join) must not touch the new state.
    generation: u64,
    state: State,
    echo: EchoStats,
    /// The title name reported to the room (zk_room_set_playing), if any.
    playing: Option<String>,
}

enum State {
    /// The app opened the room (the server is ours) and joined it.
    Hosting {
        server: Server,
        connection: Connection,
        link: Link,
        room_name: String,
        password_required: bool,
    },
    /// A background join is in flight; `started` is the deadline base.
    Joining {
        started: Instant,
        address: String,
        password_required: bool,
    },
    /// The app joined someone else's room.
    Connected {
        connection: Connection,
        link: Link,
        address: String,
        password_required: bool,
    },
    /// The last attempt failed; `kind` is what the page localises.
    Failed { kind: ErrorKind, message: String },
}

/// The one room session, or none. `Mutex<Option<_>>` so the static starts empty
/// without a const `Instant`.
static SESSION: Mutex<Option<Session>> = Mutex::new(None);

/// Hands out session generations (see `Session::generation`).
static GENERATION: AtomicU64 = AtomicU64::new(1);

// The last status document zk_room_status_json returned on this thread, kept
// apart from the runtime's error/status slots like the keyboard JSON is.
thread_local! {
    static ROOM_JSON: RefCell<CString> = RefCell::new(CString::default());
}

/// Runs `f` on the session, recovering a poisoned lock (no panic across FFI).
fn with_session<T>(f: impl FnOnce(&mut Option<Session>) -> T) -> T {
    match SESSION.lock() {
        Ok(mut slot) => f(&mut slot),
        Err(poisoned) => f(&mut poisoned.into_inner()),
    }
}

/// Whether a room is already open, being joined or connected.
fn session_is_free() -> bool {
    with_session(|slot| slot.is_none())
}

/// The next session generation, invalidating any in-flight join result.
fn next_generation() -> u64 {
    GENERATION.fetch_add(1, Ordering::SeqCst)
}

/// The room's `Link` when the session is up and its connection is still open;
/// `None` while off, joining, failed or after the room went away.
pub(crate) fn link() -> Option<Link> {
    with_session(|slot| match slot.as_ref() {
        Some(Session {
            state:
                State::Hosting {
                    connection, link, ..
                }
                | State::Connected {
                    connection, link, ..
                },
            ..
        }) if connection.open() && link.open() => Some(link.clone()),
        _ => None,
    })
}

/// Hands the current room to a load about to start: `System.room` is what UDS
/// HLE sends and receives through. Without a room this stores `None`, which is
/// exactly the 0.6.0 default (wireless off).
pub(crate) fn attach(system: &mut System) {
    system.room = link();
    if system.room.is_some() {
        eprintln!(
            "zk_create: a Local Play room is open; the title's local wireless goes through it"
        );
    }
}

/// Records `message` as the last error and returns -1, logging it as well.
fn fail(message: impl Into<String>) -> i32 {
    let message: String = message.into();
    eprintln!("{message}");
    crate::set_last_error(message);
    -1
}

/// Formats a virtual room MAC like the diagnostic page shows it.
fn format_mac(mac: [u8; 6]) -> String {
    format!(
        "{:02X}:{:02X}:{:02X}:{:02X}:{:02X}:{:02X}",
        mac[0], mac[1], mac[2], mac[3], mac[4], mac[5]
    )
}

/// Appends one member of the status member array.
fn push_member(out: &mut String, member: &Member) {
    out.push_str("{\"nickname\":");
    crate::push_json_string(out, &member.nickname);
    out.push_str(",\"game\":");
    crate::push_json_string(out, &member.game);
    out.push_str(",\"mac\":");
    crate::push_json_string(out, &format_mac(member.mac));
    out.push('}');
}

/// The port shown for a joined address (MVP addresses are `IPv4:port`; a host
/// name or IPv6 form gives 0 and the page keeps the typed address).
fn port_from_address(address: &str) -> u16 {
    address
        .rsplit(':')
        .next()
        .and_then(|port| port.parse().ok())
        .unwrap_or(0)
}

/// Builds the schema-2 status document for `session` at `now`. `now` is a
/// parameter so the join-deadline case can be tested without waiting 5 s.
fn status_json(session: Option<&Session>, now: Instant) -> String {
    let mut out = String::with_capacity(320);
    out.push_str("{\"schema\":2,\"state\":");

    let mut state = "off";
    let mut role = "none";
    let mut room_name = String::new();
    let mut port = 0u16;
    let protocol: u32 = ROOM_PROTOCOL_VERSION;
    let mut password_required = false;
    let mut address = String::new();
    let mut members: Vec<Member> = Vec::new();
    let mut error_kind = ErrorKind::None;
    let mut error_message = String::new();
    let mut elapsed_ms = 0u64;

    match session.map(|session| &session.state) {
        None => {}
        Some(State::Hosting {
            server,
            connection,
            room_name: name,
            password_required: password,
            ..
        }) => {
            role = "host";
            port = server.port();
            room_name = name.clone();
            password_required = *password;
            if connection.open() {
                state = "hosting";
                members = connection.members();
            } else {
                state = "roomLost";
                error_kind = ErrorKind::RoomLost;
                error_message = "the room connection was lost".to_owned();
            }
        }
        Some(State::Connected {
            connection,
            address: joined,
            password_required: password,
            ..
        }) => {
            role = "guest";
            address = joined.clone();
            port = port_from_address(joined);
            password_required = *password;
            if connection.open() {
                state = "connected";
                room_name = connection.room().to_owned();
                members = connection.members();
            } else {
                state = "roomLost";
                error_kind = ErrorKind::RoomLost;
                error_message = "the room connection was lost".to_owned();
            }
        }
        Some(State::Joining {
            started,
            address: joined,
            password_required: password,
        }) => {
            role = "guest";
            address = joined.clone();
            password_required = *password;
            let elapsed = now.saturating_duration_since(*started);
            elapsed_ms = elapsed.as_millis() as u64;
            if elapsed > JOIN_TIMEOUT {
                state = "failed";
                error_kind = ErrorKind::Timeout;
                error_message = format!(
                    "the room did not answer within {} s",
                    JOIN_TIMEOUT.as_secs()
                );
            } else {
                state = "joining";
            }
        }
        Some(State::Failed {
            kind,
            message: reason,
        }) => {
            role = "guest";
            state = "failed";
            error_kind = *kind;
            error_message = reason.clone();
        }
    }

    crate::push_json_string(&mut out, state);
    out.push_str(",\"role\":");
    crate::push_json_string(&mut out, role);
    out.push_str(",\"room\":{\"name\":");
    crate::push_json_string(&mut out, &room_name);
    out.push_str(&format!(
        ",\"port\":{port},\"protocol\":{protocol},\"passwordRequired\":{password_required}}}"
    ));
    out.push_str(",\"address\":");
    crate::push_json_string(&mut out, &address);
    out.push_str(",\"members\":[");
    for (index, member) in members.iter().enumerate() {
        if index > 0 {
            out.push(',');
        }
        push_member(&mut out, member);
    }
    out.push_str("],\"error\":{\"kind\":");
    crate::push_json_string(&mut out, error_kind.as_str());
    out.push_str(",\"message\":");
    crate::push_json_string(&mut out, &error_message);
    out.push_str(&format!("}},\"elapsedMs\":{elapsed_ms}"));
    let echo = session.map(|session| session.echo).unwrap_or_default();
    out.push_str(&format!(
        ",\"echo\":{{\"sent\":{},\"received\":{},\"verified\":{},\"bytes\":{}}}",
        echo.sent, echo.received, echo.verified, echo.bytes
    ));
    out.push('}');
    out
}

/// Stores `json` as this thread's room status and returns it, owned by this
/// library exactly like `zk_last_error`'s pointer.
fn store_status_json(json: String) -> *const c_char {
    let json = CString::new(json.replace('\0', "\\0")).unwrap_or_default();
    match ROOM_JSON.try_with(|slot| {
        let mut slot = slot.borrow_mut();
        *slot = json;
        slot.as_ptr()
    }) {
        Ok(pointer) => pointer,
        // TLS is gone during teardown; report an empty string instead of
        // panicking.
        Err(_) => std::ptr::null(),
    }
}

/// Checks a room name (1..=32 UTF-8 bytes). Returns the reason when it is bad.
fn check_room_name(name: &str) -> Option<String> {
    let bytes = name.len();
    if bytes == 0 || bytes > MAX_ROOM_NAME_BYTES {
        Some(format!(
            "the room name must be 1..={MAX_ROOM_NAME_BYTES} bytes, this one is {bytes}"
        ))
    } else {
        None
    }
}

/// Checks a nickname (1..=64 UTF-8 bytes).
fn check_nickname(nickname: &str) -> Option<String> {
    let bytes = nickname.len();
    if bytes == 0 || bytes > MAX_NICKNAME_BYTES {
        Some(format!(
            "the nickname must be 1..={MAX_NICKNAME_BYTES} bytes, this one is {bytes}"
        ))
    } else {
        None
    }
}

/// Checks a room password (0..=128 UTF-8 bytes; empty means no password).
fn check_password(password: &str) -> Option<String> {
    if password.len() > MAX_PASSWORD_BYTES {
        Some(format!(
            "the password must be at most {MAX_PASSWORD_BYTES} bytes, this one is {}",
            password.len()
        ))
    } else {
        None
    }
}

/// Opens a room on `port` (0 lets the system pick one) and joins it over
/// loopback. See `ios/ZakuroBridge.h`; returns 0 or -1 with `zk_last_error`.
#[no_mangle]
pub extern "C" fn zk_room_host(
    port: u16,
    name: *const c_char,
    password: *const c_char,
    nickname: *const c_char,
) -> i32 {
    let Some(name) = crate::read_c_string(name) else {
        return fail("zk_room_host: the room name is NULL or not UTF-8");
    };
    let Some(password) = crate::read_c_string(password) else {
        return fail("zk_room_host: the password is NULL or not UTF-8");
    };
    let Some(nickname) = crate::read_c_string(nickname) else {
        return fail("zk_room_host: the nickname is NULL or not UTF-8");
    };
    if let Some(message) = check_room_name(&name) {
        return fail(format!("zk_room_host: {message}"));
    }
    if let Some(message) = check_nickname(&nickname) {
        return fail(format!("zk_room_host: {message}"));
    }
    if let Some(message) = check_password(&password) {
        return fail(format!("zk_room_host: {message}"));
    }
    if !session_is_free() {
        return fail("zk_room_host: a room is already open or being joined; leave it first");
    }
    let server = match Server::start(port, &name, &password, ROOM_MAX_MEMBERS) {
        Ok(server) => server,
        Err(error) => {
            let kind = classify_io_error(&error);
            return fail(format!(
                "zk_room_host: could not open the room on port {port} ({kind:?}): {error}"
            ));
        }
    };
    let room_port = server.port();
    let address = format!("127.0.0.1:{room_port}");
    let connection = match Connection::join(&address, &nickname, &password) {
        Ok(connection) => connection,
        Err(error) => {
            return fail(format!(
                "zk_room_host: the room opened on port {room_port} but this device could not \
                 join it: {error}"
            ))
        }
    };
    let link = connection.link();
    let generation = next_generation();
    with_session(|slot| {
        *slot = Some(Session {
            generation,
            state: State::Hosting {
                server,
                connection,
                link,
                room_name: name.clone(),
                password_required: !password.is_empty(),
            },
            echo: EchoStats::default(),
            playing: None,
        });
    });
    eprintln!(
        "zk_room_host: room {name:?} open on port {room_port} (this device joined over loopback as {nickname:?})"
    );
    0
}

/// Joins the room at `address` (IP:port) on a background thread. Returns 0 once
/// the attempt started; poll `zk_room_status_json` for the result (5 s
/// deadline). Returns -1 when a room is already open or the arguments are bad.
#[no_mangle]
pub extern "C" fn zk_room_join(
    address: *const c_char,
    password: *const c_char,
    nickname: *const c_char,
) -> i32 {
    let Some(address) = crate::read_c_string(address) else {
        return fail("zk_room_join: the address is NULL or not UTF-8");
    };
    let Some(password) = crate::read_c_string(password) else {
        return fail("zk_room_join: the password is NULL or not UTF-8");
    };
    let Some(nickname) = crate::read_c_string(nickname) else {
        return fail("zk_room_join: the nickname is NULL or not UTF-8");
    };
    if address.is_empty() || address.len() > 256 {
        return fail("zk_room_join: the address must be 1..=256 bytes, like 192.168.1.11:24873");
    }
    if let Some(message) = check_nickname(&nickname) {
        return fail(format!("zk_room_join: {message}"));
    }
    if let Some(message) = check_password(&password) {
        return fail(format!("zk_room_join: {message}"));
    }
    if !session_is_free() {
        return fail("zk_room_join: a room is already open or being joined; leave it first");
    }
    let generation = next_generation();
    let started = Instant::now();
    let password_required = !password.is_empty();
    with_session(|slot| {
        *slot = Some(Session {
            generation,
            state: State::Joining {
                started,
                address: address.clone(),
                password_required,
            },
            echo: EchoStats::default(),
            playing: None,
        });
    });
    eprintln!(
        "zk_room_join: joining {address:?} in the background ({} s deadline)",
        JOIN_TIMEOUT.as_secs()
    );
    let spawn = std::thread::Builder::new()
        .name("room join".into())
        .spawn(move || {
            let outcome = Connection::join(&address, &nickname, &password);
            let elapsed = started.elapsed();
            with_session(|slot| {
                let Some(session) = slot.as_mut() else { return };
                if session.generation != generation {
                    // The app left (or started a newer attempt) meanwhile: the
                    // connection the thread made belongs to nobody.
                    return;
                }
                match outcome {
                    Ok(_connection) if elapsed > JOIN_TIMEOUT => {
                        session.state = State::Failed {
                            kind: ErrorKind::Timeout,
                            message: format!(
                                "the room did not answer within {} s",
                                JOIN_TIMEOUT.as_secs()
                            ),
                        };
                    }
                    Ok(connection) => {
                        let link = connection.link();
                        session.state = State::Connected {
                            connection,
                            link,
                            address,
                            password_required,
                        };
                    }
                    Err(message) => {
                        let kind = classify_room_error(&message);
                        eprintln!("zk_room_join: failed ({kind:?}): {message}");
                        session.state = State::Failed { kind, message };
                    }
                }
            });
        });
    if let Err(error) = spawn {
        with_session(|slot| *slot = None);
        return fail(format!(
            "zk_room_join: could not start the background join: {error}"
        ));
    }
    0
}

/// Leaves the room or closes the one this device opened. A title already running
/// sees the room go away on its next UDS tick (wireless lost); the next load
/// starts with no room, exactly like 0.6.0.
#[no_mangle]
pub extern "C" fn zk_room_leave() -> i32 {
    next_generation();
    with_session(|slot| *slot = None);
    eprintln!("zk_room_leave: no room is open");
    0
}

/// Reports the title name this device plays to the room (shown in other
/// members' lists); empty clears it. Returns 0, or -1 when no room is open.
#[no_mangle]
pub extern "C" fn zk_room_set_playing(game: *const c_char) -> i32 {
    let Some(game) = crate::read_c_string(game) else {
        return fail("zk_room_set_playing: the title name is NULL or not UTF-8");
    };
    with_session(|slot| {
        let Some(session) = slot.as_mut() else { return };
        session.playing = Some(game.clone());
        match &session.state {
            State::Hosting { connection, .. } | State::Connected { connection, .. } => {
                connection.playing(&game);
            }
            _ => {}
        }
        eprintln!("zk_room_set_playing: the room now shows {game:?}");
    });
    if session_is_free() {
        return fail("zk_room_set_playing: no room is open");
    }
    0
}

/// The room session as schema-2 JSON (see the module docs). Owned by this
/// library and valid until the next status call on this thread.
#[no_mangle]
pub extern "C" fn zk_room_status_json() -> *const c_char {
    let json = with_session(|slot| status_json(slot.as_ref(), Instant::now()));
    store_status_json(json)
}

/// The room's `Link` when there is one (the echo helpers below).
fn session_link() -> Option<Link> {
    link()
}

/// Sends `count` echo messages of `bytes` bytes each to every other member of
/// the room; the diagnostic page's round trip. Resets this run's counters.
/// Returns 0, or -1 when there is no room or the sizes are out of range.
#[no_mangle]
pub extern "C" fn zk_room_echo_send(count: u32, bytes: u32) -> i32 {
    if bytes == 0 || bytes > MAX_ECHO_BYTES {
        return fail(format!(
            "zk_room_echo_send: {bytes} bytes is not 1..{MAX_ECHO_BYTES}"
        ));
    }
    if count == 0 || count > MAX_ECHO_MESSAGES {
        return fail(format!(
            "zk_room_echo_send: {count} messages is not 1..{MAX_ECHO_MESSAGES}"
        ));
    }
    let Some(link) = session_link() else {
        return fail("zk_room_echo_send: no room is open");
    };
    let payload: Vec<u8> = (0..bytes as usize).map(echo_byte).collect();
    with_session(|slot| {
        if let Some(session) = slot.as_mut() {
            session.echo = EchoStats::default();
        }
    });
    for _ in 0..count {
        link.send(BROADCAST, payload.clone());
    }
    with_session(|slot| {
        if let Some(session) = slot.as_mut() {
            session.echo.sent = count;
        }
    });
    eprintln!("zk_room_echo_send: sent {count} x {bytes} bytes");
    0
}

/// Drains the room mailbox into the echo counters (messages that match the echo
/// pattern count as verified). Returns 0, or -1 when there is no room.
#[no_mangle]
pub extern "C" fn zk_room_echo_poll() -> i32 {
    let Some(link) = session_link() else {
        return fail("zk_room_echo_poll: no room is open");
    };
    let messages = link.receive();
    let mut received = 0u32;
    let mut verified = 0u32;
    let mut bytes = 0u64;
    for (_from, body) in &messages {
        received = received.saturating_add(1);
        bytes = bytes.saturating_add(body.len() as u64);
        if echo_pattern_matches(body) {
            verified = verified.saturating_add(1);
        }
    }
    with_session(|slot| {
        if let Some(session) = slot.as_mut() {
            session.echo.received = session.echo.received.saturating_add(received);
            session.echo.verified = session.echo.verified.saturating_add(verified);
            session.echo.bytes = session.echo.bytes.saturating_add(bytes);
        }
    });
    0
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::ffi::CStr;

    /// Serialises the tests: the session is process-wide.
    static TEST_LOCK: Mutex<()> = Mutex::new(());

    fn guard() -> std::sync::MutexGuard<'static, ()> {
        match TEST_LOCK.lock() {
            Ok(guard) => guard,
            Err(poisoned) => poisoned.into_inner(),
        }
    }

    fn c(text: &str) -> CString {
        CString::new(text).unwrap()
    }

    fn last_error() -> String {
        // SAFETY: the pointer belongs to the library and stays valid until the
        // next error/status call on this thread; the string is copied here.
        unsafe { CStr::from_ptr(crate::zk_last_error()) }
            .to_string_lossy()
            .into_owned()
    }

    fn status() -> String {
        let pointer = zk_room_status_json();
        assert!(!pointer.is_null(), "status JSON is NULL");
        // SAFETY: as above; copied before the next status call.
        unsafe { CStr::from_ptr(pointer) }
            .to_string_lossy()
            .into_owned()
    }

    fn wait_for_status(wanted: &str) -> String {
        let deadline = Instant::now() + Duration::from_secs(4);
        loop {
            let json = status();
            if json.contains(wanted) {
                return json;
            }
            assert!(
                Instant::now() < deadline,
                "status never contained {wanted:?}; last: {json}"
            );
            std::thread::sleep(Duration::from_millis(10));
        }
    }

    fn port_from_status() -> u16 {
        let json = status();
        let marker = "\"port\":";
        let start = json.find(marker).expect("status has a port") + marker.len();
        let digits: String = json[start..]
            .chars()
            .take_while(|character| character.is_ascii_digit())
            .collect();
        digits.parse().expect("the status port is a number")
    }

    fn reset() {
        zk_room_leave();
        assert!(link().is_none(), "a previous test left a room open");
    }

    /// The room a test joins lives outside this session (in the real app it is
    /// another device), so the host side is a plain room server here.
    fn external_room(name: &str, password: &str) -> (Server, String) {
        let server =
            Server::start(0, name, password, ROOM_MAX_MEMBERS).expect("a room on a free port");
        let address = format!("127.0.0.1:{}", server.port());
        (server, address)
    }

    #[test]
    fn off_is_the_default_and_never_attaches_a_room() {
        let _guard = guard();
        reset();
        let json = status();
        assert!(json.contains("\"schema\":2"), "{json}");
        assert!(json.contains("\"state\":\"off\""), "{json}");
        assert!(json.contains("\"role\":\"none\""), "{json}");
        assert!(
            json.contains(
                "\"room\":{\"name\":\"\",\"port\":0,\"protocol\":1,\"passwordRequired\":false}"
            ),
            "{json}"
        );
        assert!(json.contains("\"error\":{\"kind\":\"none\""), "{json}");
        assert!(json.contains("\"members\":[]"), "{json}");
        assert!(link().is_none(), "off must not hand a room to a load");
    }

    #[test]
    fn host_opens_a_room_and_leave_closes_it() {
        let _guard = guard();
        reset();
        let name = c("Example Room");
        let password = c("pw");
        let nickname = c("Host");
        assert_eq!(
            zk_room_host(0, name.as_ptr(), password.as_ptr(), nickname.as_ptr()),
            0
        );
        let json = status();
        assert!(json.contains("\"state\":\"hosting\""), "{json}");
        assert!(json.contains("\"role\":\"host\""), "{json}");
        assert!(json.contains("\"name\":\"Example Room\""), "{json}");
        assert!(json.contains("\"protocol\":1"), "{json}");
        assert!(json.contains("\"passwordRequired\":true"), "{json}");
        assert!(port_from_status() > 0, "{json}");
        // The member list arrives through the room server after the loopback join.
        wait_for_status("\"nickname\":\"Host\"");
        let room_link = link().expect("a hosted room hands its link to a load");
        assert!(room_link.open());
        assert_eq!(zk_room_leave(), 0);
        assert!(link().is_none(), "leave must stop attaching the room");
        assert!(status().contains("\"state\":\"off\""));
    }

    #[test]
    fn room_name_and_nickname_limits_are_enforced() {
        let _guard = guard();
        reset();
        let long_name = c(&"x".repeat(MAX_ROOM_NAME_BYTES + 1));
        assert_eq!(
            zk_room_host(0, long_name.as_ptr(), c("").as_ptr(), c("Host").as_ptr()),
            -1
        );
        assert!(
            last_error().contains("room name"),
            "error: {:?}",
            last_error()
        );
        let long_nick = c(&"n".repeat(MAX_NICKNAME_BYTES + 1));
        assert_eq!(
            zk_room_join(
                c("127.0.0.1:1").as_ptr(),
                c("").as_ptr(),
                long_nick.as_ptr()
            ),
            -1
        );
        assert!(
            last_error().contains("nickname"),
            "error: {:?}",
            last_error()
        );
    }

    #[test]
    fn joining_a_room_connects_on_a_background_thread() {
        let _guard = guard();
        reset();
        let (server, address) = external_room("Example Room", "pw");
        let joined = c(&address);
        let password = c("pw");
        let nickname = c("Guest");
        assert_eq!(
            zk_room_join(joined.as_ptr(), password.as_ptr(), nickname.as_ptr()),
            0
        );
        let json = wait_for_status("\"state\":\"connected\"");
        assert!(json.contains("\"role\":\"guest\""), "{json}");
        assert!(json.contains("\"address\":\""), "{json}");
        assert!(json.contains("\"name\":\"Example Room\""), "{json}");
        assert!(json.contains("\"nickname\":\"Guest\""), "{json}");
        assert!(link().is_some(), "a joined room hands its link to a load");
        reset();
        drop(server);
    }

    #[test]
    fn wrong_password_is_refused_with_the_structured_kind() {
        let _guard = guard();
        reset();
        let (server, address) = external_room("Example Room", "pw");
        let joined = c(&address);
        let password = c("wrong");
        let nickname = c("Guest");
        assert_eq!(
            zk_room_join(joined.as_ptr(), password.as_ptr(), nickname.as_ptr()),
            0
        );
        wait_for_status("\"kind\":\"refusedPassword\"");
        assert!(link().is_none());
        reset();
        drop(server);
    }

    #[test]
    fn a_taken_nickname_is_refused_with_the_structured_kind() {
        let _guard = guard();
        reset();
        let (server, address) = external_room("Example Room", "");
        let _first = Connection::join(&address, "Guest", "").expect("first Guest joins");
        assert_eq!(
            zk_room_join(c(&address).as_ptr(), c("").as_ptr(), c("Guest").as_ptr()),
            0
        );
        wait_for_status("\"kind\":\"refusedNickname\"");
        reset();
        drop(server);
    }

    #[test]
    fn a_bad_address_is_classified_as_bad_address() {
        let _guard = guard();
        reset();
        assert_eq!(
            zk_room_join(
                c("not an address").as_ptr(),
                c("").as_ptr(),
                c("Guest").as_ptr()
            ),
            0
        );
        wait_for_status("\"kind\":\"badAddress\"");
        assert!(link().is_none());
        reset();
    }

    #[test]
    fn a_closed_room_is_reported_as_room_lost() {
        let _guard = guard();
        reset();
        let (server, address) = external_room("Example Room", "");
        assert_eq!(
            zk_room_join(c(&address).as_ptr(), c("").as_ptr(), c("Guest").as_ptr()),
            0
        );
        wait_for_status("\"state\":\"connected\"");
        drop(server);
        let json = wait_for_status("\"state\":\"roomLost\"");
        assert!(json.contains("\"kind\":\"roomLost\""), "{json}");
        assert!(link().is_none(), "a lost room must not attach");
        reset();
    }

    #[test]
    fn a_second_room_is_refused_until_the_first_is_left() {
        let _guard = guard();
        reset();
        assert_eq!(
            zk_room_host(
                0,
                c("Example Room").as_ptr(),
                c("").as_ptr(),
                c("Host").as_ptr()
            ),
            0
        );
        assert_eq!(
            zk_room_join(
                c("127.0.0.1:1").as_ptr(),
                c("").as_ptr(),
                c("Guest").as_ptr()
            ),
            -1
        );
        assert!(
            last_error().contains("already open"),
            "error was {:?}",
            last_error()
        );
        reset();
        assert_eq!(zk_room_echo_send(1, 1024), -1);
        assert_eq!(zk_room_echo_poll(), -1);
    }

    #[test]
    fn set_playing_reaches_the_member_list() {
        let _guard = guard();
        reset();
        assert_eq!(
            zk_room_host(
                0,
                c("Example Room").as_ptr(),
                c("").as_ptr(),
                c("Host").as_ptr()
            ),
            0
        );
        let game = c("Example Game");
        assert_eq!(zk_room_set_playing(game.as_ptr()), 0);
        let json = wait_for_status("\"game\":\"Example Game\"");
        assert!(json.contains("\"state\":\"hosting\""), "{json}");
        reset();
    }

    #[test]
    fn joining_past_the_deadline_reports_a_timeout_without_waiting() {
        let session = Session {
            generation: 1,
            state: State::Joining {
                started: Instant::now() - JOIN_TIMEOUT - Duration::from_millis(250),
                address: "192.0.2.1:24873".to_owned(),
                password_required: false,
            },
            echo: EchoStats::default(),
            playing: None,
        };
        let json = status_json(Some(&session), Instant::now());
        assert!(json.contains("\"state\":\"failed\""), "{json}");
        assert!(json.contains("\"kind\":\"timeout\""), "{json}");
        assert!(json.contains("did not answer within 5 s"), "{json}");
        assert!(json.contains("\"role\":\"guest\""), "{json}");
    }

    #[test]
    fn room_error_classification_covers_the_room_refusals() {
        assert_eq!(
            classify_room_error(
                "the room turned you away, the room is for another version of Zakuro"
            ),
            ErrorKind::RefusedVersion
        );
        assert_eq!(
            classify_room_error("the room turned you away, the password is wrong"),
            ErrorKind::RefusedPassword
        );
        assert_eq!(
            classify_room_error("the room turned you away, the room is full"),
            ErrorKind::RefusedFull
        );
        assert_eq!(
            classify_room_error("the room turned you away, someone in the room has that nickname"),
            ErrorKind::RefusedNickname
        );
        assert_eq!(classify_room_error("not an address"), ErrorKind::BadAddress);
        assert_eq!(
            classify_room_error("10.0.0.1:1 is not an address, invalid socket address"),
            ErrorKind::BadAddress
        );
        assert_eq!(
            classify_room_error("could not reach 192.0.2.1:24873, No route to host (os error 65)"),
            ErrorKind::Unreachable
        );
        assert_eq!(
            classify_room_error("could not reach 127.0.0.1:1, Connection refused (os error 61)"),
            ErrorKind::RoomLost
        );
        assert_eq!(
            classify_room_error("the room did not answer, timed out"),
            ErrorKind::Timeout
        );
        assert_eq!(
            classify_room_error("could not reach 1.2.3.4:1, Operation not permitted"),
            ErrorKind::PermissionDenied
        );
        assert_eq!(classify_room_error("something odd"), ErrorKind::Internal);
    }

    #[test]
    fn io_error_classification_covers_bind_failures() {
        use std::io::{Error, ErrorKind as IoErrorKind};
        assert_eq!(
            classify_io_error(&Error::from(IoErrorKind::AddrInUse)),
            ErrorKind::PortInUse
        );
        assert_eq!(
            classify_io_error(&Error::from(IoErrorKind::PermissionDenied)),
            ErrorKind::PermissionDenied
        );
        assert_eq!(
            classify_io_error(&Error::from(IoErrorKind::Other)),
            ErrorKind::Internal
        );
    }

    #[test]
    fn echo_messages_carry_the_checked_pattern() {
        for size in [1usize, 1024, 16384] {
            let payload: Vec<u8> = (0..size).map(echo_byte).collect();
            assert!(echo_pattern_matches(&payload), "size {size}");
            let mut wrong = payload.clone();
            wrong[size / 2] ^= 0x01;
            assert!(
                !echo_pattern_matches(&wrong),
                "size {size} accepted a changed byte"
            );
        }
        assert_eq!(echo_byte(0), 0);
        assert_eq!(echo_byte(251), 0);
    }

    #[test]
    fn status_json_escapes_names() {
        let session = Session {
            generation: 1,
            state: State::Failed {
                kind: ErrorKind::Internal,
                message: "the room \"x\"\nended".to_owned(),
            },
            echo: EchoStats::default(),
            playing: None,
        };
        let json = status_json(Some(&session), Instant::now());
        assert!(json.contains("\"kind\":\"internal\""), "{json}");
        assert!(json.contains("\\\"x\\\""), "{json}");
        assert!(json.contains("\\n"), "{json}");
    }
}
