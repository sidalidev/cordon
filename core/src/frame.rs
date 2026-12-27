//! Frames on the USB link (docs/PROTOCOL.md, section 2).
//!
//! A frame is a 2-byte big-endian length followed by that many bytes. A length of zero is
//! padding. The first byte of a payload says what it carries: an IP packet starts with its
//! version nibble (4 or 6), anything else is a control message.
//!
//! One rule keeps both ends in step without any resynchronisation: a USB transfer always holds
//! whole frames. A transfer that ends in the middle of a frame is dropped as a whole.

/// Largest payload either side sends. It is also the MTU of the tunnel on the phone.
pub const MAX_PAYLOAD: usize = 16_000;

/// The phone reads 16384 bytes at a time, so no transfer is larger than that.
pub const TRANSFER_SIZE: usize = 16_384;

/// Room kept free in a transfer for the padding frame added by [`finish`].
const PADDING: usize = 2;

/// The tunnel's packet size the computer asks for: two full packets fill one transfer exactly,
/// so no transfer leaves half empty. This is what makes the cable fast.
pub const PACKED_MTU: usize = 8188;

/// Control messages. The byte is the first one of the payload.
pub const HELLO: u8 = 0x01;
pub const BYE: u8 = 0x02;
pub const PING: u8 = 0x03;
/// From the computer: it has no session with this phone, which is to say HELLO again.
pub const AGAIN: u8 = 0x04;

/// A transfer that carries nothing: one padding frame. Whatever the other side had begun to read
/// before ends with it.
pub const EMPTY_TRANSFER: [u8; 2] = [0, 0];

pub fn is_ip_packet(payload: &[u8]) -> bool {
    matches!(payload.first().map(|b| b >> 4), Some(4) | Some(6))
}

/// Whether one more frame carrying `payload_len` bytes still fits in `transfer`.
pub fn fits(transfer: &[u8], payload_len: usize) -> bool {
    transfer.len() + 2 + payload_len + PADDING <= TRANSFER_SIZE
}

/// Appends a frame to a transfer under construction.
pub fn push(transfer: &mut Vec<u8>, payload: &[u8]) {
    debug_assert!(!payload.is_empty() && payload.len() <= MAX_PAYLOAD);
    transfer.extend_from_slice(&(payload.len() as u16).to_be_bytes());
    transfer.extend_from_slice(payload);
}

/// Makes the transfer end with a short USB packet.
///
/// The phone's read only returns when a packet shorter than the endpoint's packet size (512 or
/// 1024 bytes) arrives. A transfer whose length is a multiple of that size would sit in the
/// phone's driver until the next one, so it gets a padding frame. A zero-length packet would do
/// the same job, but Android reports it to the app as the end of the stream.
pub fn finish(transfer: &mut Vec<u8>) {
    if transfer.len() % 512 == 0 {
        transfer.extend_from_slice(&[0, 0]);
    }
}

/// The payloads of the frames in a received transfer. Stops at the first frame that does not
/// fit, which drops the rest of the transfer.
pub fn payloads(transfer: &[u8]) -> impl Iterator<Item = &[u8]> {
    let mut rest = transfer;
    std::iter::from_fn(move || {
        loop {
            if rest.len() < 2 {
                return None;
            }
            let len = u16::from_be_bytes([rest[0], rest[1]]) as usize;
            if len > MAX_PAYLOAD || rest.len() < 2 + len {
                rest = &[];
                return None;
            }
            let payload = &rest[2..2 + len];
            rest = &rest[2 + len..];
            if len > 0 {
                return Some(payload);
            }
        }
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn frames_come_back_in_order() {
        let mut transfer = Vec::new();
        push(&mut transfer, &[0x45, 1, 2, 3]);
        push(&mut transfer, &[PING]);
        push(&mut transfer, &[0x60; 40]);
        let got: Vec<&[u8]> = payloads(&transfer).collect();
        assert_eq!(got, vec![&[0x45, 1, 2, 3][..], &[PING][..], &[0x60; 40][..]]);
    }

    #[test]
    fn padding_is_skipped() {
        let mut transfer = vec![0, 0];
        push(&mut transfer, &[0x45]);
        transfer.extend_from_slice(&[0, 0]);
        assert_eq!(payloads(&transfer).collect::<Vec<_>>(), vec![&[0x45][..]]);
    }

    #[test]
    fn a_truncated_frame_drops_the_rest() {
        let mut transfer = Vec::new();
        push(&mut transfer, &[0x45, 9]);
        transfer.extend_from_slice(&[0, 10, 1, 2, 3]);
        assert_eq!(payloads(&transfer).collect::<Vec<_>>(), vec![&[0x45, 9][..]]);
    }

    #[test]
    fn an_oversized_length_drops_the_transfer() {
        let transfer = [0xff, 0xff, 1, 2, 3];
        assert_eq!(payloads(&transfer).count(), 0);
    }

    #[test]
    fn two_full_packets_fill_a_transfer() {
        let mut transfer = Vec::new();
        push(&mut transfer, &vec![0x45; PACKED_MTU]);
        assert!(fits(&transfer, PACKED_MTU));
        push(&mut transfer, &vec![0x45; PACKED_MTU]);
        finish(&mut transfer);
        assert!(transfer.len() <= TRANSFER_SIZE);
        assert!(TRANSFER_SIZE - transfer.len() < 16);
    }

    #[test]
    fn a_finished_transfer_never_ends_on_a_full_packet() {
        for len in [510usize, 1022, 4094, 15_870] {
            let mut transfer = Vec::new();
            push(&mut transfer, &vec![0x45; len]);
            assert_eq!(transfer.len() % 512, 0);
            finish(&mut transfer);
            assert_ne!(transfer.len() % 512, 0);
            assert!(transfer.len() <= TRANSFER_SIZE);
            assert_eq!(payloads(&transfer).count(), 1);
        }
    }

    #[test]
    fn the_largest_packet_fits_in_one_transfer() {
        assert!(fits(&[], MAX_PAYLOAD));
        let mut transfer = Vec::new();
        push(&mut transfer, &vec![0x45; MAX_PAYLOAD]);
        assert!(!fits(&transfer, 1500));
    }

    #[test]
    fn ip_packets_are_told_from_control_messages() {
        assert!(is_ip_packet(&[0x45, 0]));
        assert!(is_ip_packet(&[0x60, 0]));
        assert!(!is_ip_packet(&[HELLO, b'{']));
        assert!(!is_ip_packet(&[]));
    }
}
