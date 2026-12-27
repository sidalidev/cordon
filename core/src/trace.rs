//! Debug output, on request only: it names the addresses the phone talks to.
//!
//! Nothing is written unless `CORDON_VERBOSE` is set in the environment (or the command line is
//! given `--verbose`). The lines go to standard error and nowhere else.

use log::{Level, LevelFilter, Log, Metadata, Record};
use std::time::{SystemTime, UNIX_EPOCH};

struct Stderr;

impl Log for Stderr {
    fn enabled(&self, metadata: &Metadata) -> bool {
        // The USB library logs every transfer: too much to keep up with the traffic.
        metadata.level() <= Level::Info || !metadata.target().starts_with("nusb")
    }

    fn log(&self, record: &Record) {
        if !self.enabled(record.metadata()) {
            return;
        }
        // The IP stack reports as an error each connection that was still open when a phone
        // left. It is the normal end of a session, and it would bury the lines that matter.
        if record.target().starts_with("ipstack") && record.args().to_string().starts_with("Failed to send session removal") {
            return;
        }
        let now = SystemTime::now().duration_since(UNIX_EPOCH).unwrap_or_default();
        let day = now.as_secs() % 86_400;
        eprintln!("{:02}:{:02}:{:02}.{:03}Z {} {}: {}", day / 3600, day / 60 % 60, day % 60, now.subsec_millis(), record.level(), record.target(), record.args());
    }

    fn flush(&self) {}
}

/// Turns the debug output on. `CORDON_VERBOSE=trace` adds every packet the IP stack handles.
pub fn start(level: LevelFilter) {
    log::set_logger(&Stderr).ok();
    log::set_max_level(level);
}

/// Turns the debug output on when the environment asks for it.
pub fn start_if_asked() {
    match std::env::var("CORDON_VERBOSE").ok().as_deref() {
        None | Some("") | Some("0") => {}
        Some("trace") => start(LevelFilter::Trace),
        Some(_) => start(LevelFilter::Debug),
    }
}
