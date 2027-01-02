package dev.sidali.cordon

import android.net.ConnectivityManager
import android.net.LinkProperties
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.net.VpnService
import android.os.Handler
import android.os.ParcelFileDescriptor
import android.os.SystemClock
import android.util.Log

/**
 * Keeps apps told that the phone is online while the cable shares, airplane mode included.
 *
 * Android describes a tunnel to apps by the network that carries it: Wi-Fi or mobile data. A phone
 * that has neither, which is what the cable is for, has none to describe, and an app that asks the
 * way apps did for years ("is there an active network?") is told there is none while everything
 * works. So, while the phone has no network of its own, the tunnel is declared as carried by
 * itself, and Android answers with the tunnel: a connected network. As soon as the phone has a
 * network of its own again, Android is left to describe that one, as it always did.
 *
 * Apps ask when Android announces a network, and nothing is announced when a declaration changes
 * later. So the declaration is made when the tunnel is born: Android numbers its networks in turn,
 * and a scout tunnel that only this app goes into shows the number the tunnel is about to get
 * ([carriersAtBirth]). When the phone loses its own network while the tunnel is up, the tunnel is
 * born again for the same reason ([onOwnNetworkGone]).
 *
 * This is what the app reads the state of the networks for (ACCESS_NETWORK_STATE). It still opens
 * no connection of its own.
 */
class Online(private val service: VpnService, private val handler: Handler) {
    private val connectivity = service.getSystemService(ConnectivityManager::class.java)

    /** Called on [handler]'s thread when the phone's last network of its own goes while the tunnel is up. */
    var onOwnNetworkGone: (() -> Unit)? = null

    /** The phone's own networks that lead to the Internet: Wi-Fi, mobile data, Ethernet. Read from the cable's thread too. */
    private val own = HashSet<Network>()

    // Only touched on [handler]'s thread.
    /** The tunnel as Android names it, while it is up. */
    private var tunnel: Network? = null

    /** What Android was told carries the tunnel: the tunnel itself, or nothing for Android to pick. */
    private var declared: Network? = null

    // Only touched on the cable's thread, except [expected], read on [handler]'s.
    /** The number the coming tunnel was declared under when it was built, if it was. */
    @Volatile private var expected: Network? = null

    private var scoutTunnel: ParcelFileDescriptor? = null

    private val tunnels = object : ConnectivityManager.NetworkCallback() {
        override fun onLinkPropertiesChanged(network: Network, properties: LinkProperties) {
            // Other tunnels, the scout's included, are told apart by their address.
            if (properties.linkAddresses.none { it.address.hostAddress == LinkService.PHONE_V4 }) return
            if (network == tunnel) return
            tunnel = network
            // What the builder declared: the tunnel, if the number was right, or nothing.
            declared = expected
            if (expected != null) {
                Log.i(TAG, if (network == expected) "the tunnel was born carried by itself" else "the tunnel got another number than expected")
            }
            tell()
        }

        override fun onLost(network: Network) {
            if (network != tunnel) return
            tunnel = null
            declared = null
        }
    }

    private val networks = object : ConnectivityManager.NetworkCallback() {
        override fun onAvailable(network: Network) {
            synchronized(own) { own.add(network) }
            tell()
        }

        override fun onLost(network: Network) {
            val gone = synchronized(own) { own.remove(network) && own.isEmpty() }
            // Apps were just told that the phone has no network, and a declaration made now would
            // not be announced: the tunnel is born again, declared from the start.
            if (gone && tunnel != null) {
                Log.i(TAG, "the phone's own network went, the tunnel is born again")
                onOwnNetworkGone?.invoke()
            } else {
                tell()
            }
        }
    }

    fun start() {
        val tunnelsOnly = NetworkRequest.Builder().clearCapabilities().addTransportType(NetworkCapabilities.TRANSPORT_VPN).build()
        // A request leaves tunnels out unless it says otherwise: these are the phone's own networks.
        val ownOnly = NetworkRequest.Builder().addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET).build()
        connectivity.registerNetworkCallback(tunnelsOnly, tunnels, handler)
        connectivity.registerNetworkCallback(ownOnly, networks, handler)
    }

    fun stop() {
        runCatching { connectivity.unregisterNetworkCallback(tunnels) }
        runCatching { connectivity.unregisterNetworkCallback(networks) }
        born()
    }

    /**
     * For the builder of a new tunnel, on the cable's thread: what to declare it as carried by.
     * Null while the phone has a network of its own, which Android then describes. Otherwise the
     * tunnel itself, under the number Android is about to give it. Takes a moment: [SCOUT_WAIT_MS]
     * at most. Call [born] once the tunnel is built.
     */
    fun carriersAtBirth(): Array<Network>? {
        expected = null
        if (synchronized(own) { own.isNotEmpty() }) return null
        val scout = scout() ?: return null
        // A network's handle is its number shifted left by 32 bits, above a fixed tag.
        val next = runCatching { Network.fromNetworkHandle(scout.networkHandle + NEXT_NUMBER) }.getOrNull() ?: return null
        expected = next
        return arrayOf(next)
    }

    /** The tunnel is built (or could not be): the scout has done its job. On the cable's thread. */
    fun born() {
        scoutTunnel?.let { runCatching { it.close() } }
        scoutTunnel = null
    }

    /**
     * A tunnel that only this app goes into, with no route: nothing changes for the phone's
     * traffic, and Android gives it a number. Building the real tunnel right after, with other
     * apps in it, makes Android start a new network, numbered next.
     */
    private fun scout(): Network? {
        born()
        val built = runCatching {
            service.Builder()
                .setSession(service.getString(R.string.app_name))
                .addAddress(SCOUT_V4, 32)
                .addAllowedApplication(service.packageName)
                .establish()
        }.getOrNull() ?: return null
        scoutTunnel = built
        val until = SystemClock.elapsedRealtime() + SCOUT_WAIT_MS
        while (SystemClock.elapsedRealtime() < until) {
            @Suppress("DEPRECATION")
            val found = connectivity.allNetworks.firstOrNull { network ->
                connectivity.getLinkProperties(network)?.linkAddresses?.any { it.address.hostAddress == SCOUT_V4 } == true
            }
            if (found != null) return found
            SystemClock.sleep(SCOUT_LOOK_MS)
        }
        Log.w(TAG, "the scout tunnel did not show")
        return null
    }

    /** Brings what Android was told in line with what the phone has. On [handler]'s thread. */
    private fun tell() {
        val tunnel = tunnel ?: return
        if (synchronized(own) { own.isEmpty() }) {
            if (declared == tunnel) return
            // Late, so apps that asked when the tunnel was announced may have been told "no
            // network": only when the number was guessed wrong. Emptied first: Android mixes into
            // a tunnel what its carrier is (Wi-Fi, not metered), and a tunnel that carries itself
            // would keep for ever what it had from the last one.
            if (declare(arrayOf()) && declare(arrayOf(tunnel))) {
                declared = tunnel
                Log.i(TAG, "apps are told the tunnel is the network")
            }
        } else if (declared != null) {
            if (declare(null)) {
                declared = null
                Log.i(TAG, "apps are told of the phone's own network")
            }
        }
    }

    /** Whether Android took it: it only does from the app whose tunnel is up. */
    private fun declare(carriers: Array<Network>?): Boolean =
        runCatching { service.setUnderlyingNetworks(carriers) }.getOrDefault(false)

    private companion object {
        const val TAG = "Cordon"

        /** The scout's address, inside the range of the tunnel's (docs/PROTOCOL.md, section 4). */
        const val SCOUT_V4 = "10.111.222.3"
        const val SCOUT_WAIT_MS = 1_500L
        const val SCOUT_LOOK_MS = 10L

        /** One more in a network's number, as its handle carries it. */
        const val NEXT_NUMBER = 1L shl 32
    }
}
