package dev.sidali.cordon

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.util.Log

/**
 * Debug builds only, for tools/e2e.sh: says in the log what Android tells an ordinary app about
 * the network, the two ways apps ask. This app goes through the tunnel like any other, so what it
 * is told is what they are told.
 *
 *   adb shell am broadcast -n dev.sidali.cordon/.Probe
 */
class Probe : BroadcastReceiver() {
    companion object { @Volatile var watching = false }

    @Suppress("DEPRECATION")
    override fun onReceive(context: Context, intent: Intent) {
        val connectivity = context.getSystemService(ConnectivityManager::class.java)
        if (intent.getBooleanExtra("watch", false)) {
            if (watching) return
            watching = true
            context.applicationContext.registerReceiver(
                object : BroadcastReceiver() {
                    override fun onReceive(context: Context, intent: Intent) {
                        val told = connectivity.activeNetworkInfo
                        Log.i("Cordon", "heard: " + (told?.let { "${it.typeName} connected=${it.isConnected}" } ?: "no network"))
                    }
                },
                android.content.IntentFilter(ConnectivityManager.CONNECTIVITY_ACTION),
            )
            return
        }
        // The way apps asked for years, and many still do.
        val old = connectivity.activeNetworkInfo
        // The way Android asks them to now.
        val network = connectivity.activeNetwork
        val now = network?.let(connectivity::getNetworkCapabilities)
        val transports = listOf(
            NetworkCapabilities.TRANSPORT_CELLULAR to "cellular",
            NetworkCapabilities.TRANSPORT_WIFI to "wifi",
            NetworkCapabilities.TRANSPORT_ETHERNET to "ethernet",
            NetworkCapabilities.TRANSPORT_VPN to "vpn",
        ).filter { now?.hasTransport(it.first) == true }.joinToString("+") { it.second }
        Log.i(
            "Cordon",
            "probe: old way: " + (old?.let { "${it.typeName} connected=${it.isConnected}" } ?: "no network") +
                "; new way: " + (if (now == null) "no network" else "$transports" +
                " internet=${now.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)}" +
                " validated=${now.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED)}" +
                " unmetered=${now.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED)}"),
        )
    }
}
