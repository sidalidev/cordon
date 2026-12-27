package dev.sidali.cordon

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** The same cases as the tests of core/src/frame.rs: both ends must read frames alike. */
class FramesTest {
    private fun payloads(transfer: ByteArray, size: Int = transfer.size): List<ByteArray> {
        val got = mutableListOf<ByteArray>()
        Frames.forEachPayload(transfer, size) { offset, length -> got += transfer.copyOfRange(offset, offset + length) }
        return got
    }

    private fun frame(vararg payloads: ByteArray): Pair<ByteArray, Int> {
        val transfer = ByteArray(Frames.TRANSFER_SIZE)
        var used = 0
        for (payload in payloads) used = Frames.push(transfer, used, payload, 0, payload.size)
        return transfer to used
    }

    @Test fun framesComeBackInOrder() {
        val a = byteArrayOf(0x45, 1, 2, 3)
        val b = byteArrayOf(Frames.PING)
        val c = ByteArray(40) { 0x60 }
        val (transfer, used) = frame(a, b, c)
        val got = payloads(transfer, used)
        assertEquals(3, got.size)
        assertArrayEquals(a, got[0])
        assertArrayEquals(b, got[1])
        assertArrayEquals(c, got[2])
    }

    @Test fun paddingIsSkipped() {
        val transfer = byteArrayOf(0, 0, 0, 1, 0x45, 0, 0)
        val got = payloads(transfer)
        assertEquals(1, got.size)
        assertArrayEquals(byteArrayOf(0x45), got[0])
    }

    @Test fun aTruncatedFrameDropsTheRest() {
        val transfer = byteArrayOf(0, 2, 0x45, 9, 0, 10, 1, 2, 3)
        val got = payloads(transfer)
        assertEquals(1, got.size)
        assertArrayEquals(byteArrayOf(0x45, 9), got[0])
    }

    @Test fun anOversizedLengthDropsTheTransfer() {
        assertTrue(payloads(byteArrayOf(0xFF.toByte(), 0xFF.toByte(), 1, 2, 3)).isEmpty())
    }

    @Test fun aFinishedTransferNeverEndsOnAFullPacket() {
        for (length in intArrayOf(510, 1022, 4094, 15_870)) {
            val (transfer, used) = frame(ByteArray(length) { 0x45 })
            assertEquals(0, used % 512)
            val finished = Frames.finish(transfer, used)
            assertNotEquals(0, finished % 512)
            assertTrue(finished <= Frames.TRANSFER_SIZE)
            assertEquals(1, payloads(transfer, finished).size)
        }
    }

    @Test fun theLargestPacketFitsInOneTransfer() {
        assertTrue(Frames.fits(0, Frames.MAX_PAYLOAD))
        assertFalse(Frames.fits(2 + Frames.MAX_PAYLOAD, 1500))
    }

    @Test fun ipPacketsAreToldFromControlMessages() {
        assertTrue(Frames.isIpPacket(byteArrayOf(0x45, 0), 0, 2))
        assertTrue(Frames.isIpPacket(byteArrayOf(0x60, 0), 0, 2))
        assertFalse(Frames.isIpPacket(byteArrayOf(Frames.HELLO, '{'.code.toByte()), 0, 2))
        assertFalse(Frames.isIpPacket(byteArrayOf(), 0, 0))
    }

    @Test
    fun twoPacketsOfTheSizeTheComputerAsksForFillATransfer() {
        // 8188 is the packet size the computer picks (PACKED_MTU in core/src/frame.rs).
        val packet = ByteArray(8188) { 0x45 }
        val transfer = ByteArray(Frames.TRANSFER_SIZE)
        var used = Frames.push(transfer, 0, packet, 0, packet.size)
        assertTrue(Frames.fits(used, packet.size))
        used = Frames.push(transfer, used, packet, 0, packet.size)
        used = Frames.finish(transfer, used)
        assertTrue(used <= Frames.TRANSFER_SIZE)
        assertTrue(Frames.TRANSFER_SIZE - used < 16)
    }
}
