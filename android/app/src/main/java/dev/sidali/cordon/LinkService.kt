package dev.sidali.cordon

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.ServiceInfo
import android.hardware.usb.UsbManager
import android.net.VpnService
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.ParcelFileDescriptor
import android.os.SystemClock
import android.system.ErrnoException
import android.system.Os
import android.system.OsConstants
import android.system.StructPollfd
import android.util.Log
import androidx.core.content.ContextCompat
import java.io.FileDescriptor
import java.io.IOException
import java.util.concurrent.ConcurrentLinkedQueue
import kotlin.concurrent.thread
import org.json.JSONObject

/**
 * Carries the phone's traffic to the computer through the cable (docs/PROTOCOL.md).
 *
 * Android hands the service a pipe to the computer (the USB accessory) and, once the computer has
 * answered, a tunnel that every app's traffic goes into. Two threads copy packets between the two.
 * The service opens no network connection of its own: the app has no INTERNET permission.
 *
 * The tunnel only exists while the computer is heard. Unplugged, stopped or asleep, it falls silent,
 * the tunnel is dropped within seconds and the phone is back on its own network.
 */
class LinkService : VpnService() {
    private val main = Handler(Looper.getMainLooper())
    private var session: Session? = null

    /** The next try at opening the cable, while it is not free yet. */
    private var opening: Runnable? = null

    /** What the service was last started with: a debug build's test cable is opened from it. */
    private var startedWith: Intent? = null

    /** Keeps apps told that the phone is online while the tunnel is the only network it has. */
    private val online by lazy { Online(this, main) }

    private val detached = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) = stop(Link.State.Off, unplugged = true)
    }

    /** Whether the phone shared since the service started: a wait after that is a lost connection. */
    private var shared = false

    /** Whether the user was told that the connection is lost, and is owed word of its return. */
    private var alerted = false

    private val lostAlert = Runnable { alertLost() }

    /** Until when the notification says "Back online", after a loss the user was told of. */
    private var backUntil = 0L

    private val settle = Runnable { if (Link.state.value == Link.State.Sharing) notifyState(Link.State.Sharing) }

    override fun onCreate() {
        super.onCreate()
        val filter = IntentFilter(UsbManager.ACTION_USB_ACCESSORY_DETACHED)
        ContextCompat.registerReceiver(this, detached, filter, ContextCompat.RECEIVER_NOT_EXPORTED)
        getSystemService(NotificationManager::class.java).createNotificationChannel(
            NotificationChannel(CHANNEL, getString(R.string.notification_channel), NotificationManager.IMPORTANCE_LOW),
        )
        // Heard and seen at once: the phone may have no other way to the Internet.
        getSystemService(NotificationManager::class.java).createNotificationChannel(
            NotificationChannel(CHANNEL_LOST, getString(R.string.lost_channel), NotificationManager.IMPORTANCE_HIGH),
        )
        online.onOwnNetworkGone = { session?.rebirth() }
        online.start()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP) stop(Link.State.Off) else start(intent)
        return START_NOT_STICKY
    }

    /** The user turned the VPN off in Settings, or another VPN took its place. Not on the main thread. */
    override fun onRevoke() {
        main.post { stop(Link.State.Off) }
    }

    override fun onDestroy() {
        online.stop()
        unregisterReceiver(detached)
        opening?.let(main::removeCallbacks)
        opening = null
        session?.close()
        session = null
        if (Link.state.value !is Link.State.Failed) Link.state.value = Link.State.Off
        super.onDestroy()
    }

    private fun start(intent: Intent?) {
        // Android only accepts this kind of foreground service from an app the user allowed to
        // carry the traffic, so the request is checked first.
        if (prepare(this) != null) return stop(Link.State.Failed(Link.Reason.Vpn))
        val notification = notification(if (session != null) Link.state.value else Link.State.Waiting)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            startForeground(NOTIFICATION, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_SYSTEM_EXEMPTED)
        } else {
            startForeground(NOTIFICATION, notification)
        }
        if (session != null || opening != null) return
        startedWith = intent
        open(intent, tries = 0, renewing = false)
    }

    /**
     * Opens the cable and starts the session. The cable is not always free: right after a Stop,
     * or after a cable that failed, the thread that was reading it only lets go when the computer
     * next says something, and until then Android refuses to open it again. So it is tried again,
     * often at first, then every couple of seconds for as long as the cable is plugged in.
     *
     * [renewing]: a cable that was in use is taken again. If it is gone by now, it was unplugged,
     * which is not a failure.
     */
    private fun open(intent: Intent?, tries: Int, renewing: Boolean) {
        opening = null
        val cable = TestCable.open(this, intent) ?: when (val found = openAccessory()) {
            is Found.Open -> found.cable
            Found.Absent -> return stop(if (renewing) Link.State.Off else Link.State.Failed(Link.Reason.Cable))
            Found.Busy -> {
                Link.state.value = Link.State.Waiting
                notifyState(Link.State.Waiting)
                val wait = if (tries < OPEN_TRIES) OPEN_AGAIN_MS else OPEN_LATER_MS
                opening = Runnable { open(intent, tries + 1, renewing) }.also { main.postDelayed(it, wait) }
                return
            }
        }
        Link.received.set(0)
        Link.sent.set(0)
        session = Session(cable).also { it.start() }
        show(Link.State.Waiting)
    }

    /** What became of asking Android for the pipe to the computer. */
    private sealed interface Found {
        class Open(val cable: Cable) : Found

        /** The cable is there and this app may use it, but it does not open yet. */
        data object Busy : Found

        /** No computer running Cordon on the cable, or one this app was not given. */
        data object Absent : Found
    }

    /** The pipe to the computer Android granted this app when the cable was plugged in. */
    private fun openAccessory(): Found {
        val usb = getSystemService(UsbManager::class.java)
        val accessory = usb.accessoryList?.firstOrNull { it.manufacturer == MANUFACTURER && it.model == MODEL } ?: return Found.Absent
        if (!usb.hasPermission(accessory)) return Found.Absent
        return runCatching { usb.openAccessory(accessory) }.getOrNull()?.let { Found.Open(UsbCable(it)) } ?: Found.Busy
    }

    /**
     * A cable that failed while it is still plugged in is let go and taken again, and the
     * computer is asked for a new tunnel. Without this, a cable that only fails one way would
     * leave the other thread waiting on it for ever. Called on the main thread.
     */
    private fun renew(failed: Session) {
        if (session !== failed) return
        if (!failed.plugged) return stop(Link.State.Off)
        Log.i(TAG, "the cable failed, taking it again")
        failed.close()
        session = null
        Link.state.value = Link.State.Waiting
        notifyState(Link.State.Waiting)
        // A cable that fails as soon as it is taken is not taken again in a tight loop.
        val wait = if (SystemClock.elapsedRealtime() - failed.startedAt < RENEW_PACE_MS) OPEN_LATER_MS else 0L
        opening = Runnable { open(startedWith, tries = 0, renewing = true) }.also { main.postDelayed(it, wait) }
    }

    /** [unplugged]: the cable was pulled out, which the user hears of if the phone was sharing. */
    private fun stop(state: Link.State, unplugged: Boolean = false) {
        Log.i(TAG, "stop: $state")
        opening?.let(main::removeCallbacks)
        opening = null
        session?.close()
        session = null
        Link.state.value = state
        main.removeCallbacks(lostAlert)
        main.removeCallbacks(settle)
        backUntil = 0L
        val notifications = getSystemService(NotificationManager::class.java)
        notifications.cancel(NOTICE_LOST)
        if (unplugged && shared) notifications.notify(NOTICE, notice(R.string.unplugged_title, R.string.unplugged_text, COLOR_WAITING))
        shared = false
        alerted = false
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()
    }

    private fun show(state: Link.State) {
        if (session == null) return
        Log.i(TAG, "state: $state")
        Link.state.value = state
        notifyState(state)
    }

    /**
     * Shows [state] in the notification that stays while the cable is open, and tells the user of
     * what they would want to know without looking: the connection lost for a while, then back.
     */
    private fun notifyState(state: Link.State) {
        val notifications = getSystemService(NotificationManager::class.java)
        notifications.notify(NOTIFICATION, notification(state))
        when (state) {
            Link.State.Sharing -> {
                shared = true
                main.removeCallbacks(lostAlert)
                notifications.cancel(NOTICE_LOST)
                notifications.cancel(NOTICE)
                // Said by the notification that stays, turned green: a second one would have
                // Android bundle the two under a summary of its own colour.
                if (alerted) {
                    alerted = false
                    backUntil = SystemClock.elapsedRealtime() + NOTICE_MS
                    notifications.notify(NOTIFICATION, notification(state))
                    main.removeCallbacks(settle)
                    main.postDelayed(settle, NOTICE_MS)
                }
            }
            // A short wait goes unsaid: the tunnel starting over after a cable error takes a second.
            Link.State.Waiting -> if (shared && !alerted && !main.hasCallbacks(lostAlert)) main.postDelayed(lostAlert, LOST_ALERT_MS)
            else -> Unit
        }
    }

    private fun alertLost() {
        if (Link.state.value != Link.State.Waiting || session == null && opening == null) return
        alerted = true
        val notifications = getSystemService(NotificationManager::class.java)
        notifications.cancel(NOTICE)
        notifications.notify(
            NOTICE_LOST,
            Notification.Builder(this, CHANNEL_LOST)
                .setColor(COLOR_LOST)
                .setSmallIcon(R.drawable.ic_notification)
                .setContentTitle(getString(R.string.lost_title))
                .setContentText(getString(R.string.lost_text))
                .setStyle(Notification.BigTextStyle().bigText(getString(R.string.lost_text)))
                .setContentIntent(openApp())
                .setCategory(Notification.CATEGORY_STATUS)
                .setVisibility(Notification.VISIBILITY_PUBLIC)
                .build(),
        )
    }

    /** A word that goes away by itself, without a sound. */
    private fun notice(title: Int, text: Int, color: Int): Notification =
        Notification.Builder(this, CHANNEL)
            .setColor(color)
            .setSmallIcon(R.drawable.ic_notification)
            .setContentTitle(getString(title))
            .setContentText(getString(text))
            .setContentIntent(openApp())
            .setTimeoutAfter(NOTICE_MS)
            .setVisibility(Notification.VISIBILITY_PUBLIC)
            .build()

    private fun openApp(): PendingIntent =
        PendingIntent.getActivity(this, 0, Intent(this, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE)

    private fun notification(state: Link.State): Notification {
        val open = openApp()
        val stop = PendingIntent.getService(this, 1, Intent(this, LinkService::class.java).setAction(ACTION_STOP), PendingIntent.FLAG_IMMUTABLE)
        val sharing = state is Link.State.Sharing
        val (title, text, chip) = when {
            sharing && SystemClock.elapsedRealtime() < backUntil -> Triple(R.string.back_title, R.string.back_text, R.string.chip_online)
            sharing -> Triple(R.string.notification_title, R.string.notification_text, R.string.chip_online)
            shared -> Triple(R.string.notification_lost, R.string.notification_lost_text, R.string.chip_lost)
            else -> Triple(R.string.notification_waiting, R.string.notification_text, R.string.chip_waiting)
        }
        // The state in a glance: green online, red lost, amber while the computer has not answered yet.
        val color = when {
            sharing -> COLOR_ONLINE
            shared -> COLOR_LOST
            else -> COLOR_WAITING
        }
        val builder = Notification.Builder(this, CHANNEL).setColor(color)
        // Android 16 and later keep it in the status bar, as a chip that says whether the phone is online.
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.BAKLAVA) {
            builder.setShortCriticalText(getString(chip))
            builder.addExtras(Bundle().apply { putBoolean(EXTRA_REQUEST_PROMOTED_ONGOING, true) })
        }
        return builder
            .setSmallIcon(R.drawable.ic_notification)
            .setContentTitle(getString(title))
            .setContentText(getString(text))
            .setContentIntent(open)
            .setOngoing(true)
            // Shown at once: Android otherwise holds such a notification back for ten seconds, and
            // it is where sharing is seen and stopped.
            .setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE)
            .setOnlyAlertOnce(true)
            .setVisibility(Notification.VISIBILITY_PUBLIC)
            .addAction(Notification.Action.Builder(null, getString(R.string.stop), stop).build())
            .build()
    }

    /** One opening of the cable: its two threads, and the tunnel when the computer is there. */
    private inner class Session(private val cable: Cable) {
        private val wake: Array<FileDescriptor> = Os.pipe()
        private val control = ConcurrentLinkedQueue<ByteArray>()

        /** Guards [tunnel]: it is closed from the main thread while the two others use it. */
        private val tunnelLock = Any()
        private var tunnel: ParcelFileDescriptor? = null

        @Volatile private var running = true
        @Volatile private var lastHeard = SystemClock.elapsedRealtime()

        val startedAt = SystemClock.elapsedRealtime()

        /** Whether the cable, after a failure, may still be there to be taken again. */
        val plugged: Boolean get() = cable.plugged

        /** When the computer was last asked for a tunnel. */
        @Volatile private var helloSentAt = 0L

        /** When it may be asked again: a while after the last time, or after it said to do without. */
        @Volatile private var nextHelloAt = 0L

        /** Drops the tunnel when the computer has not been heard for a while. Runs on the main thread. */
        private val watchdog = object : Runnable {
            override fun run() {
                if (!running) return
                if (SystemClock.elapsedRealtime() - lastHeard > SILENCE_MS && dropTunnel()) show(Link.State.Waiting)
                main.postDelayed(this, WATCHDOG_MS)
            }
        }

        fun start() {
            thread(isDaemon = true, name = "cordon-out") { writeLoop() }
            thread(isDaemon = true, name = "cordon-in") { readLoop() }
            main.postDelayed(watchdog, WATCHDOG_MS)
        }

        /** Called on the main thread. The phone is back on its own network when this returns. */
        fun close() {
            if (!running) return
            dropTunnel()
            // The computer is told on a best effort: the writer may be stuck on a cable nobody reads.
            control.add(byteArrayOf(Frames.BYE))
            wakeWriter()
            main.removeCallbacks(watchdog)
            main.postDelayed({
                running = false
                wakeWriter()
                runCatching { cable.close() }
            }, GOODBYE_MS)
        }

        private fun dropTunnel(): Boolean = synchronized(tunnelLock) {
            val open = tunnel ?: return false
            tunnel = null
            runCatching { open.close() }
            true
        }

        private fun wakeWriter() {
            runCatching { Os.write(wake[1], byteArrayOf(1), 0, 1) }
        }

        /** The computer answered: open the tunnel it described. Called from the reader thread. */
        private fun onHello(text: String) {
            val hello = runCatching { JSONObject(text) }.getOrNull() ?: return
            if (hello.optInt("v") != PROTOCOL) return
            if (tunnel != null || !running) return
            // Before the tunnel exists: apps ask when Android announces it (Online.kt).
            val carriers = online.carriersAtBirth()
            synchronized(tunnelLock) {
                if (tunnel != null || !running) return online.born()
                // The computer picks the packet size, within what this side takes.
                val mtu = hello.optInt("mtu", MTU).coerceIn(SMALLEST_MTU, MTU)
                val builder = Builder()
                    .setSession(getString(R.string.app_name))
                    // Android's own panel about the tunnel then leads to this app, and to its Stop button.
                    .setConfigureIntent(openApp())
                    .setMtu(mtu)
                    .setBlocking(true)
                    .setMetered(false)
                    .addAddress(PHONE_V4, 32)
                    .addRoute("0.0.0.0", 0)
                    .addDnsServer(DNS_V4)
                // Without these, Android refuses IPv6 at once while the tunnel is up, and apps use
                // IPv4. Better than IPv6 leaving through the phone's own network.
                if (hello.optBoolean("ipv6")) {
                    builder.addAddress(PHONE_V6, 128).addRoute("::", 0).addDnsServer(DNS_V6)
                }
                if (carriers != null) builder.setUnderlyingNetworks(carriers)
                tunnel = runCatching { builder.establish() }.getOrNull()
                online.born()
                if (tunnel == null) {
                    main.post { stop(Link.State.Failed(Link.Reason.Vpn)) }
                    return
                }
            }
            wakeWriter()
            main.post { show(Link.State.Sharing) }
        }

        /**
         * The phone lost its own network while the tunnel was up: apps were told it has none. A
         * new tunnel, declared from its birth, is announced to them (Online.kt). It costs the
         * connections under way, which a phone changing networks loses anyway. On the main thread.
         */
        fun rebirth() {
            if (!dropTunnel()) return
            nextHelloAt = 0L
            wakeWriter()
        }

        /**
         * The computer has no session for this phone: its program was restarted with the cable
         * still plugged in, or it gave this session up. A tunnel kept now would lead nowhere, so
         * it is dropped, and the computer is asked for a new one at once. Called from the reader
         * thread.
         */
        private fun onAgain() {
            val dropped = dropTunnel()
            // Without a tunnel, a HELLO that has just left is already the answer to this.
            if (!dropped && SystemClock.elapsedRealtime() - helloSentAt < HELLO_PATIENCE_MS) return
            // The computer asks: whatever wait was under way is over, even one it asked for itself
            // when its program quit a moment ago.
            nextHelloAt = 0L
            wakeWriter()
            if (dropped) main.post { show(Link.State.Waiting) }
        }

        private fun readLoop() {
            val transfer = ByteArray(Frames.TRANSFER_SIZE)
            try {
                while (running) {
                    val size = cable.read(transfer)
                    if (size < 0) break
                    lastHeard = SystemClock.elapsedRealtime()
                    Frames.forEachPayload(transfer, size) { offset, length ->
                        if (Frames.isIpPacket(transfer, offset, length)) {
                            synchronized(tunnelLock) {
                                val to = tunnel ?: return@synchronized
                                try {
                                    Os.write(to.fileDescriptor, transfer, offset, length)
                                    Link.received.addAndGet(length.toLong())
                                } catch (_: ErrnoException) {
                                    // A packet Android refuses is one packet lost, nothing more.
                                } catch (_: IOException) {
                                }
                            }
                        } else {
                            when (transfer[offset]) {
                                Frames.HELLO -> onHello(String(transfer, offset + 1, length - 1, Charsets.UTF_8))
                                Frames.BYE -> {
                                    // The computer stops sharing: it is not asked again at once.
                                    nextHelloAt = SystemClock.elapsedRealtime() + HELLO_AGAIN_MS
                                    if (dropTunnel()) main.post { show(Link.State.Waiting) }
                                }
                                Frames.AGAIN -> onAgain()
                            }
                        }
                    }
                }
            } catch (error: IOException) {
                Log.i(TAG, "cable closed while reading: ${error.message}")
            }
            // The cable is gone, or it failed: one that is still plugged in is taken again.
            if (running) main.post { if (session === this) renew(this) }
        }

        private fun writeLoop() {
            val packet = ByteArray(Frames.MAX_PAYLOAD)
            val transfer = ByteArray(Frames.TRANSFER_SIZE)
            var lastSent = 0L
            try {
                while (running) {
                    val now = SystemClock.elapsedRealtime()
                    val from = synchronized(tunnelLock) { tunnel }

                    // Without a tunnel the computer is asked for one, again if it does not answer.
                    val queued = control.poll()
                    val message = when {
                        queued != null -> queued
                        from == null && now >= nextHelloAt -> hello().also {
                            helloSentAt = now
                            nextHelloAt = now + HELLO_AGAIN_MS
                        }
                        now - lastSent >= KEEPALIVE_MS -> byteArrayOf(Frames.PING)
                        else -> null
                    }
                    if (message != null) {
                        // A HELLO the cable refused is said again as soon as it takes something.
                        if (!send(transfer, Frames.finish(transfer, Frames.push(transfer, 0, message, 0, message.size))) && message[0] == Frames.HELLO) nextHelloAt = 0L
                        lastSent = now
                        continue
                    }

                    val woken = StructPollfd().apply { fd = wake[0]; events = OsConstants.POLLIN.toShort() }
                    val ready = from?.let { StructPollfd().apply { fd = it.fileDescriptor; events = OsConstants.POLLIN.toShort() } }
                    try {
                        Os.poll(if (ready == null) arrayOf(woken) else arrayOf(woken, ready), (KEEPALIVE_MS - (now - lastSent)).toInt())
                        if (woken.revents.toInt() != 0) Os.read(wake[0], packet, 0, WAKE_BYTES)
                        if (ready == null || ready.revents.toInt() and OsConstants.POLLIN == 0) continue

                        // Send everything that is waiting, several packets per transfer.
                        var used = 0
                        while (true) {
                            val length = Os.read(from.fileDescriptor, packet, 0, packet.size)
                            if (length <= 0) break
                            Link.sent.addAndGet(length.toLong())
                            if (!Frames.fits(used, length)) {
                                send(transfer, Frames.finish(transfer, used))
                                used = 0
                            }
                            used = Frames.push(transfer, used, packet, 0, length)
                            ready.revents = 0
                            if (Os.poll(arrayOf(ready), 0) <= 0 || ready.revents.toInt() and OsConstants.POLLIN == 0) break
                        }
                        if (used > 0) {
                            send(transfer, Frames.finish(transfer, used))
                            lastSent = SystemClock.elapsedRealtime()
                        }
                    } catch (_: ErrnoException) {
                        // The tunnel was closed under us: the next turn sees it gone.
                    }
                }
            } catch (error: IOException) {
                // The cable no longer takes anything. The reader may hear nothing of it: a cable
                // can fail one way only. It is let go and taken again.
                Log.i(TAG, "cable closed while writing: ${error.message}")
                if (running) main.post { renew(this) }
            }
            runCatching { Os.close(wake[0]) }
            runCatching { Os.close(wake[1]) }
        }

        /** Transfers the cable refused in a row. Only the writer thread touches it. */
        private var refused = 0

        /**
         * Sends a transfer. One the cable refuses is lost, like a packet on any network, and the
         * cable is given a moment: it can fail for an instant and go on. After a few in a row it
         * is given up for closed. Returns whether the transfer left.
         */
        private fun send(transfer: ByteArray, length: Int): Boolean {
            try {
                cable.write(transfer, length)
                refused = 0
                return true
            } catch (error: IOException) {
                if (!running) return false
                refused += 1
                if (refused >= WRITE_TRIES) throw error
                Log.i(TAG, "the cable refused a transfer: ${error.message}")
                SystemClock.sleep(WRITE_AGAIN_MS)
                return false
            }
        }

        private fun hello(): ByteArray {
            val json = JSONObject().put("v", PROTOCOL).put("mtu", MTU).put("app", BuildConfig.VERSION_NAME)
            return byteArrayOf(Frames.HELLO) + json.toString().toByteArray(Charsets.UTF_8)
        }
    }

    companion object {
        /** For logcat. States and failures only, never anything about the traffic. */
        private const val TAG = "Cordon"
        private const val ACTION_STOP = "dev.sidali.cordon.STOP"
        private const val CHANNEL = "sharing"
        private const val CHANNEL_LOST = "lost"
        private const val NOTIFICATION = 1
        /** The connection lost, on [CHANNEL_LOST]. */
        private const val NOTICE_LOST = 2
        /** Unplugged: on [CHANNEL], silent, gone after [NOTICE_MS]. */
        private const val NOTICE = 3
        private const val NOTICE_MS = 8_000L
        /** How long the phone goes without the computer before the user is told. */
        private const val LOST_ALERT_MS = 10_000L
        /** The notifications' colors, those of the app's states (Tokens.kt, light theme). */
        private const val COLOR_ONLINE = 0xFF17803F.toInt()
        private const val COLOR_LOST = 0xFFB3261E.toInt()
        private const val COLOR_WAITING = 0xFF8A5100.toInt()
        /** Notification.EXTRA_REQUEST_PROMOTED_ONGOING, not in the SDK this app builds with. */
        private const val EXTRA_REQUEST_PROMOTED_ONGOING = "android.requestPromotedOngoing"

        /** The accessory a computer running Cordon says it is (res/xml/accessory_filter.xml). */
        const val MANUFACTURER = "sidali.dev"
        const val MODEL = "Cordon"
        private const val PROTOCOL = 1

        /**
         * Size of the largest packet this side takes in the tunnel: 10000 is the most Android accepts
         * without complaining. The computer picks the size in use, up to this one.
         */
        private const val MTU = 10_000
        private const val SMALLEST_MTU = 1_280

        /** Addresses inside the tunnel (docs/PROTOCOL.md, section 4). */
        const val PHONE_V4 = "10.111.222.2"
        private const val DNS_V4 = "10.111.222.1"
        private const val PHONE_V6 = "fd00:c0d0::2"
        private const val DNS_V6 = "fd00:c0d0::1"

        /** A side with nothing to send says so this often. */
        private const val KEEPALIVE_MS = 2_000L
        /** A side that has heard nothing for this long considers the other one gone. */
        private const val SILENCE_MS = 6_000L
        private const val HELLO_AGAIN_MS = 6_000L
        /** How long the answer to a HELLO is given before the computer's AGAIN makes this side say it once more. */
        private const val HELLO_PATIENCE_MS = 1_000L
        private const val WATCHDOG_MS = 1_000L
        private const val GOODBYE_MS = 300L
        /** The cable is tried often for a little longer than the computer takes to say PING, then now and then. */
        private const val OPEN_TRIES = 12
        private const val OPEN_AGAIN_MS = 300L
        private const val OPEN_LATER_MS = 2_000L
        /** A cable that fails sooner than this after it was taken is given [OPEN_LATER_MS] before the next time. */
        private const val RENEW_PACE_MS = 1_000L
        /** Transfers in a row the cable may refuse, and the wait after each. */
        private const val WRITE_TRIES = 5
        private const val WRITE_AGAIN_MS = 1_000L
        private const val WAKE_BYTES = 64

        /** [extras]: what a debug build needs to use its test cable (TestCable). */
        fun start(context: Context, extras: Intent? = null) {
            val intent = Intent(context, LinkService::class.java)
            extras?.extras?.let(intent::putExtras)
            context.startForegroundService(intent)
        }

        fun stop(context: Context) {
            context.startService(Intent(context, LinkService::class.java).setAction(ACTION_STOP))
        }
    }
}
