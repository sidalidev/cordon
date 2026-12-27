//! The library seen from C, for the Mac app (declared in include/cordon.h).
//!
//! Three calls and a callback. Events are the JSON lines of [`crate::host::Event::to_json`]. The
//! callback runs on a thread of the library: the app hops to its own.

use crate::host::{self, Command, Policy};
use std::{
    collections::HashSet,
    ffi::{CStr, CString, c_char, c_void},
    thread::JoinHandle,
};
use tokio::sync::mpsc;

pub type EventFn = extern "C" fn(json: *const c_char, context: *mut c_void);

pub struct Host {
    commands: mpsc::UnboundedSender<Command>,
    thread: Option<JoinHandle<()>>,
}

/// The pointer the app handed over, passed back on every event.
struct Context(*mut c_void);
// The app promises its callback may be called from another thread with this pointer.
unsafe impl Send for Context {}
unsafe impl Sync for Context {}

/// Starts watching the USB ports. `allowed` is a JSON array of the keys of the phones to share
/// with, or null to share with every phone. Returns null when it cannot start.
///
/// # Safety
/// `allowed` is null or a valid C string. `on_event` may be called from another thread until
/// `cordon_stop` returns, with `context` as given.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn cordon_start(allowed: *const c_char, on_event: EventFn, context: *mut c_void) -> *mut Host {
    crate::trace::start_if_asked();
    let policy = if allowed.is_null() {
        Policy::Everyone
    } else {
        let text = unsafe { CStr::from_ptr(allowed) }.to_string_lossy();
        let keys: Vec<String> = serde_json::from_str(&text).unwrap_or_default();
        Policy::Only(HashSet::from_iter(keys))
    };
    let Ok(runtime) = tokio::runtime::Builder::new_multi_thread().enable_all().build() else {
        return std::ptr::null_mut();
    };
    let (commands, receiver) = mpsc::unbounded_channel();
    let context = Context(context);
    let emit = move |event: host::Event| {
        let context = &context;
        if let Ok(json) = CString::new(event.to_json()) {
            on_event(json.as_ptr(), context.0);
        }
    };
    let thread = std::thread::Builder::new().name("cordon".into()).spawn(move || {
        let _ = runtime.block_on(host::run(policy, emit, receiver));
    });
    match thread {
        Ok(thread) => Box::into_raw(Box::new(Host { commands, thread: Some(thread) })),
        Err(_) => std::ptr::null_mut(),
    }
}

/// Shares with this phone from now on.
///
/// # Safety
/// `host` comes from `cordon_start` and was not stopped. `key` is a valid C string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn cordon_allow(host: *mut Host, key: *const c_char) {
    if let Some(command) = unsafe { key_of(key) }.map(Command::Allow) {
        let _ = unsafe { &*host }.commands.send(command);
    }
}

/// Stops sharing with this phone.
///
/// # Safety
/// As for `cordon_allow`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn cordon_forget(host: *mut Host, key: *const c_char) {
    if let Some(command) = unsafe { key_of(key) }.map(Command::Forget) {
        let _ = unsafe { &*host }.commands.send(command);
    }
}

/// Tells the phones to drop their tunnels, waits for that, and frees `host`. No event is sent
/// after it returns.
///
/// # Safety
/// `host` comes from `cordon_start` and is not used again.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn cordon_stop(host: *mut Host) {
    if host.is_null() {
        return;
    }
    let mut host = unsafe { Box::from_raw(host) };
    let _ = host.commands.send(Command::Stop);
    if let Some(thread) = host.thread.take() {
        let _ = thread.join();
    }
}

unsafe fn key_of(key: *const c_char) -> Option<String> {
    if key.is_null() {
        return None;
    }
    Some(unsafe { CStr::from_ptr(key) }.to_string_lossy().into_owned())
}
