//! Android Open Accessory: how the computer reaches an app on the phone through the cable.
//!
//! The computer asks the phone to restart its USB side in "accessory mode" and names the
//! accessory it claims to be. Android then opens the app registered for that name and hands it a
//! pipe to the computer. It works with USB debugging off and asks nothing of the user beyond a
//! confirmation the first time (docs/PROTOCOL.md, section 1).

use crate::cable::{UsbIn, UsbOut};
use nusb::{
    DeviceInfo,
    descriptors::TransferType,
    transfer::{Bulk, ControlIn, ControlOut, ControlType, Direction, In, Out, Recipient},
};
use std::{io, time::Duration};

const GOOGLE: u16 = 0x18d1;
/// Product ids a phone takes in accessory mode, with or without debugging and audio.
const ACCESSORY_PRODUCTS: std::ops::RangeInclusive<u16> = 0x2d00..=0x2d05;

const GET_PROTOCOL: u8 = 51;
const SEND_STRING: u8 = 52;
const START: u8 = 53;
const TIMEOUT: Duration = Duration::from_secs(2);

/// What the phone is told about the accessory. Android picks the app whose accessory filter
/// matches manufacturer, model and version, and shows the description and the address when no
/// installed app does. The version is the protocol version.
const IDENTITY: [&str; 6] = [
    "sidali.dev",
    "Cordon",
    "Internet from your computer, through the cable",
    "1",
    "https://github.com/sidalidev/cordon",
    "",
];

/// USB vendors of Android phones. Only their devices are asked whether they speak the accessory
/// protocol, so keyboards, drives and the like are never sent a request they do not know.
const PHONE_VENDORS: [u16; 17] = [
    0x18d1, // Google
    0x04e8, // Samsung
    0x22b8, // Motorola
    0x2717, // Xiaomi
    0x2a70, // OnePlus
    0x22d9, // Oppo, Realme
    0x2d95, // Vivo
    0x12d1, // Huawei
    0x339b, // Honor
    0x0fce, // Sony
    0x2ae5, // Fairphone
    0x2970, // Nothing
    0x0b05, // Asus
    0x17ef, // Lenovo
    0x19d2, // ZTE
    0x2e04, // HMD
    0x0489, // Foxconn, used by several brands
];

pub fn is_accessory(device: &DeviceInfo) -> bool {
    device.vendor_id() == GOOGLE && ACCESSORY_PRODUCTS.contains(&device.product_id())
}

pub fn may_be_a_phone(device: &DeviceInfo) -> bool {
    !is_accessory(device) && PHONE_VENDORS.contains(&device.vendor_id()) && looks_like_a_phone(device.class(), device.interfaces().map(|interface| interface.class()))
}

/// Phone makers also sell mice, keyboards, screens and headsets, under the same USB vendor. What
/// a device says it is tells those apart before anything is sent to it: no phone shows up as a
/// hub, or with the kind of interface keyboards and mice have (HID). Anything else from a phone
/// maker is still taken for a phone, and so is a device that says nothing about its interfaces.
fn looks_like_a_phone(device_class: u8, interfaces: impl Iterator<Item = u8>) -> bool {
    const HID: u8 = 0x03;
    const HUB: u8 = 0x09;
    device_class != HUB && interfaces.into_iter().all(|class| class != HID && class != HUB)
}

/// The accessory protocol version the device speaks, or `None` when it does not.
pub async fn protocol(device: &DeviceInfo) -> Option<u16> {
    let device = device.open().await.ok()?;
    let request = ControlIn { control_type: ControlType::Vendor, recipient: Recipient::Device, request: GET_PROTOCOL, value: 0, index: 0, length: 2 };
    let answer = device.control_in(request, TIMEOUT).await.ok()?;
    let version = u16::from_le_bytes([*answer.first()?, *answer.get(1)?]);
    (version >= 1).then_some(version)
}

/// Asks the phone to come back as an accessory. It leaves the bus and returns a second or two
/// later under one of the accessory product ids.
pub async fn switch(device: &DeviceInfo) -> io::Result<()> {
    let device = device.open().await?;
    let request = ControlIn { control_type: ControlType::Vendor, recipient: Recipient::Device, request: GET_PROTOCOL, value: 0, index: 0, length: 2 };
    let answer = device.control_in(request, TIMEOUT).await?;
    if answer.len() < 2 || u16::from_le_bytes([answer[0], answer[1]]) < 1 {
        return Err(io::Error::new(io::ErrorKind::Unsupported, "not an Android device"));
    }
    for (index, text) in IDENTITY.iter().enumerate() {
        let mut data = text.as_bytes().to_vec();
        data.push(0);
        let request = ControlOut { control_type: ControlType::Vendor, recipient: Recipient::Device, request: SEND_STRING, value: 0, index: index as u16, data: &data };
        device.control_out(request, TIMEOUT).await?;
    }
    let request = ControlOut { control_type: ControlType::Vendor, recipient: Recipient::Device, request: START, value: 0, index: 0, data: &[] };
    device.control_out(request, TIMEOUT).await?;
    Ok(())
}

/// Opens the two ends of the pipe to the app, on a phone already in accessory mode.
pub async fn open(device: &DeviceInfo) -> io::Result<(UsbIn, UsbOut)> {
    let device = device.open().await?;
    // The accessory interface is always the first one. With debugging on, adb comes second.
    let interface = device.claim_interface(0).await?;
    let descriptor = interface.descriptor().ok_or_else(|| io::Error::other("the accessory interface has no descriptor"))?;
    let mut bulk_in = None;
    let mut bulk_out = None;
    for endpoint in descriptor.endpoints() {
        if endpoint.transfer_type() != TransferType::Bulk {
            continue;
        }
        match endpoint.direction() {
            Direction::In => bulk_in = bulk_in.or(Some(endpoint.address())),
            Direction::Out => bulk_out = bulk_out.or(Some(endpoint.address())),
        }
    }
    let (Some(bulk_in), Some(bulk_out)) = (bulk_in, bulk_out) else {
        return Err(io::Error::other("the accessory interface lacks a bulk endpoint"));
    };
    let from_phone = interface.endpoint::<Bulk, In>(bulk_in)?;
    let to_phone = interface.endpoint::<Bulk, Out>(bulk_out)?;
    Ok((UsbIn::new(from_phone, interface), UsbOut(to_phone)))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn phones_are_told_from_the_other_things_their_makers_sell() {
        // File transfer and debugging, tethering, photos, sound, a camera: a phone in one of its modes.
        assert!(looks_like_a_phone(0, [0xff, 0xff].into_iter()));
        assert!(looks_like_a_phone(0, [0x06, 0xff].into_iter()));
        assert!(looks_like_a_phone(0xef, [0xe0, 0x0a].into_iter()));
        assert!(looks_like_a_phone(0, [0x06].into_iter()));
        assert!(looks_like_a_phone(0, [0x01, 0x01].into_iter()));
        assert!(looks_like_a_phone(0xef, [0x0e, 0x0e].into_iter()));
        // Nothing known about it: asked, as before.
        assert!(looks_like_a_phone(0, std::iter::empty()));

        // A mouse, a keyboard with its media keys, a headset with buttons, a screen's hub.
        assert!(!looks_like_a_phone(0, [0x03].into_iter()));
        assert!(!looks_like_a_phone(0, [0x03, 0x03, 0x03].into_iter()));
        assert!(!looks_like_a_phone(0, [0x01, 0x01, 0x03].into_iter()));
        assert!(!looks_like_a_phone(0x09, [0x09].into_iter()));
        assert!(!looks_like_a_phone(0, [0x09].into_iter()));
    }
}
