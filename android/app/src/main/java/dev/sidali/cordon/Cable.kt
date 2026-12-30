package dev.sidali.cordon

import android.os.ParcelFileDescriptor
import java.io.Closeable
import java.io.FileInputStream
import java.io.FileOutputStream

/**
 * The pipe to the computer, one transfer at a time. On a phone it is the USB accessory Android
 * hands over. Debug builds can also reach a computer over TCP, for the emulator, which has no USB
 * port (src/debug, tools/e2e.sh).
 */
interface Cable : Closeable {
    /** Reads the next transfer into [transfer] and returns its length, or -1 at the end. */
    fun read(transfer: ByteArray): Int

    /** Sends the first [length] bytes of [transfer] as one transfer. */
    fun write(transfer: ByteArray, length: Int)

    /**
     * Whether a cable that failed may still be there to be opened again. A USB cable says yes:
     * Android is asked whether it is still plugged in when it is opened.
     */
    val plugged: Boolean get() = true
}

class UsbCable(private val pipe: ParcelFileDescriptor) : Cable {
    private val input = FileInputStream(pipe.fileDescriptor)
    private val output = FileOutputStream(pipe.fileDescriptor)

    override fun read(transfer: ByteArray): Int = input.read(transfer)

    override fun write(transfer: ByteArray, length: Int) = output.write(transfer, 0, length)

    override fun close() = pipe.close()
}
