package dev.sidali.cordon

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.hardware.usb.UsbManager
import android.net.VpnService

/**
 * Cordon was just updated, by Obtainium or by hand. Android stops an app to update it while the
 * cable stays plugged in, so nothing tells the new version that a computer is there, and the phone
 * would stay without its Internet until the cable is plugged in again. So the new version takes
 * the cable back by itself, when a computer running Cordon is on it and the user already allowed
 * both the cable and the tunnel.
 */
class Updated : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != Intent.ACTION_MY_PACKAGE_REPLACED) return
        val usb = context.getSystemService(UsbManager::class.java)
        val cable = usb.accessoryList.orEmpty().any {
            it.manufacturer == LinkService.MANUFACTURER && it.model == LinkService.MODEL && usb.hasPermission(it)
        }
        if (!cable || VpnService.prepare(context) != null) return
        // Android lets an app that was just updated start its service from here.
        runCatching { LinkService.start(context) }
    }
}
