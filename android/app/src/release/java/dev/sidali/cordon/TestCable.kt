package dev.sidali.cordon

import android.content.Intent
import android.net.VpnService

/** Release builds only talk to a computer through the USB cable. */
object TestCable {
    @Suppress("UNUSED_PARAMETER")
    fun open(service: VpnService, intent: Intent?): Cable? = null
}
