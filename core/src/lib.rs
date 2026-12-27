//! Shares this computer's Internet connection with an Android phone over the USB cable.
//!
//! No administrator rights, no driver, and USB debugging stays off on the phone:
//!
//! * [`aoa`] reaches the app on the phone through Android's accessory mode;
//! * [`frame`] and [`link`] carry IP packets and a few control messages over that pipe;
//! * [`relay`] turns the phone's packets into ordinary sockets on this computer;
//! * [`ports`] decides what to do about each phone that is plugged in;
//! * [`host`] watches the USB ports and ties it all together.

pub mod aoa;
pub mod cable;
pub mod dns;
pub mod ffi;
pub mod frame;
pub mod host;
pub mod link;
pub mod pipe;
pub mod ports;
pub mod relay;
pub mod trace;
