package dev.sidali.cordon

import android.content.Intent
import android.net.VpnService
import java.io.DataInputStream
import java.io.DataOutputStream
import java.io.IOException
import java.net.InetSocketAddress
import java.net.Socket
import java.util.concurrent.atomic.AtomicInteger

/**
 * Debug builds only: the emulator has no USB port, so the app reaches `cordon test-listen` on the
 * computer over TCP (10.0.2.2 is the computer, seen from the emulator). Each transfer is a 4-byte
 * length followed by its bytes. This is why debug builds, and only they, have the INTERNET
 * permission (src/debug/AndroidManifest.xml).
 */
object TestCable {
    const val EXTRA_PORT = "test_port"

    /**
     * For tools/e2e.sh: the cable refuses this many transfers from the phone, once it has taken a
     * few, while it goes on bringing those of the computer. A cable that fails one way only.
     */
    const val EXTRA_REFUSE = "test_refuse"

    /**
     * Where the computer is. 10.0.2.2 by default, the computer seen from the emulator's own
     * network. With 127.0.0.1 and `adb reverse`, the cable goes through adb itself: it then works
     * on a phone that has neither Wi-Fi nor mobile data.
     */
    const val EXTRA_HOST = "test_host"
    private const val HOST = "10.0.2.2"
    private const val CONNECT_MS = 5_000
    private const val TAKEN_FIRST = 6

    /** Transfers still to refuse. Asked for once: the cable taken again afterwards works. */
    private val refuse = AtomicInteger()
    private var asked = false

    fun open(service: VpnService, intent: Intent?): Cable? {
        val port = intent?.getIntExtra(EXTRA_PORT, 0) ?: 0
        val refused = intent?.getIntExtra(EXTRA_REFUSE, 0) ?: 0
        if (refused > 0 && !asked) {
            asked = true
            refuse.set(refused)
        }
        return if (port > 0) Tcp(service, intent?.getStringExtra(EXTRA_HOST) ?: HOST, port) else null
    }

    private class Tcp(private val service: VpnService, private val host: String, private val port: Int) : Cable {
        // Connected by the first thread that needs it: never on the main thread.
        private val socket: Socket by lazy {
            Socket().also {
                // Outside the tunnel, or the cable would go through itself. A socket only has
                // something to protect once it is bound.
                it.bind(null)
                if (!service.protect(it)) throw IOException("the test cable could not be kept out of the tunnel")
                it.connect(InetSocketAddress(host, port), CONNECT_MS)
                it.tcpNoDelay = true
            }
        }
        private val input by lazy { DataInputStream(socket.getInputStream().buffered()) }
        private val output by lazy { DataOutputStream(socket.getOutputStream().buffered()) }

        /** The computer's end is closed: this cable is unplugged, not one to take again. */
        @Volatile private var ended = false
        private var written = 0

        override val plugged: Boolean get() = !ended

        override fun read(transfer: ByteArray): Int {
            try {
                val length = input.readInt()
                if (length < 0 || length > transfer.size) throw IOException("transfer too long")
                input.readFully(transfer, 0, length)
                return length
            } catch (error: IOException) {
                ended = true
                throw error
            }
        }

        @Synchronized
        override fun write(transfer: ByteArray, length: Int) {
            written += 1
            if (written > TAKEN_FIRST && refuse.get() > 0) {
                refuse.decrementAndGet()
                throw IOException("refused, for the test")
            }
            output.writeInt(length)
            output.write(transfer, 0, length)
            output.flush()
        }

        override fun close() {
            runCatching { socket.close() }
        }
    }
}
