package dev.sidali.cordon

import android.content.Intent
import android.net.VpnService
import java.io.DataInputStream
import java.io.DataOutputStream
import java.io.IOException
import java.net.InetSocketAddress
import java.net.Socket

/**
 * Debug builds only: the emulator has no USB port, so the app reaches `cordon test-listen` on the
 * computer over TCP (10.0.2.2 is the computer, seen from the emulator). Each transfer is a 4-byte
 * length followed by its bytes. This is why debug builds, and only they, have the INTERNET
 * permission (src/debug/AndroidManifest.xml).
 */
object TestCable {
    const val EXTRA_PORT = "test_port"
    private const val HOST = "10.0.2.2"
    private const val CONNECT_MS = 5_000

    fun open(service: VpnService, intent: Intent?): Cable? {
        val port = intent?.getIntExtra(EXTRA_PORT, 0) ?: 0
        return if (port > 0) Tcp(service, port) else null
    }

    private class Tcp(private val service: VpnService, private val port: Int) : Cable {
        // Connected by the first thread that needs it: never on the main thread.
        private val socket: Socket by lazy {
            Socket().also {
                // Outside the tunnel, or the cable would go through itself. A socket only has
                // something to protect once it is bound.
                it.bind(null)
                if (!service.protect(it)) throw IOException("the test cable could not be kept out of the tunnel")
                it.connect(InetSocketAddress(HOST, port), CONNECT_MS)
                it.tcpNoDelay = true
            }
        }
        private val input by lazy { DataInputStream(socket.getInputStream().buffered()) }
        private val output by lazy { DataOutputStream(socket.getOutputStream().buffered()) }

        override fun read(transfer: ByteArray): Int {
            val length = input.readInt()
            if (length < 0 || length > transfer.size) throw IOException("transfer too long")
            input.readFully(transfer, 0, length)
            return length
        }

        @Synchronized
        override fun write(transfer: ByteArray, length: Int) {
            output.writeInt(length)
            output.write(transfer, 0, length)
            output.flush()
        }

        override fun close() {
            runCatching { socket.close() }
        }
    }
}
