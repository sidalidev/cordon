package dev.sidali.cordon

/**
 * Frames on the USB link (docs/PROTOCOL.md, section 2), the same rules as core/src/frame.rs.
 *
 * A frame is a 2-byte big-endian length followed by that many bytes. A length of zero is padding.
 * The first byte of a payload says what it carries: an IP packet starts with its version (4 or 6),
 * anything else is a control message. A USB transfer always holds whole frames.
 */
object Frames {
    /** Largest payload either side sends. It is also the MTU of the tunnel. */
    const val MAX_PAYLOAD = 16_000

    /** One read from the cable returns at most this much, so no transfer is larger. */
    const val TRANSFER_SIZE = 16_384

    const val HELLO: Byte = 0x01
    const val BYE: Byte = 0x02
    const val PING: Byte = 0x03

    /** From the computer: it has no session with this phone, which is to say HELLO again. */
    const val AGAIN: Byte = 0x04

    private const val PACKET_SIZE = 512

    fun isIpPacket(buffer: ByteArray, offset: Int, length: Int): Boolean {
        if (length <= 0) return false
        val version = (buffer[offset].toInt() and 0xF0) ushr 4
        return version == 4 || version == 6
    }

    /** Whether one more frame of [payloadLength] bytes fits in a transfer already [used] bytes long. */
    fun fits(used: Int, payloadLength: Int): Boolean = used + 2 + payloadLength + 2 <= TRANSFER_SIZE

    /** Appends a frame to [transfer] at [used] and returns the new length. */
    fun push(transfer: ByteArray, used: Int, payload: ByteArray, offset: Int, length: Int): Int {
        transfer[used] = (length ushr 8).toByte()
        transfer[used + 1] = length.toByte()
        System.arraycopy(payload, offset, transfer, used + 2, length)
        return used + 2 + length
    }

    /**
     * Makes the transfer end with a short USB packet, so the other side's read returns at once: a
     * length that is a multiple of the packet size gets a padding frame. Returns the new length.
     */
    fun finish(transfer: ByteArray, used: Int): Int {
        if (used % PACKET_SIZE != 0) return used
        transfer[used] = 0
        transfer[used + 1] = 0
        return used + 2
    }

    /**
     * Calls [handle] with the offset and length of each payload in a received transfer. Stops at
     * the first frame that does not fit, which drops the rest of the transfer.
     */
    inline fun forEachPayload(transfer: ByteArray, size: Int, handle: (offset: Int, length: Int) -> Unit) {
        var at = 0
        while (size - at >= 2) {
            val length = ((transfer[at].toInt() and 0xFF) shl 8) or (transfer[at + 1].toInt() and 0xFF)
            if (length > MAX_PAYLOAD || size - at - 2 < length) return
            if (length > 0) handle(at + 2, length)
            at += 2 + length
        }
    }
}
