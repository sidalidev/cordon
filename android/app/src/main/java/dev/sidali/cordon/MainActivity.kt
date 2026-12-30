package dev.sidali.cordon

import android.Manifest
import android.app.PendingIntent
import android.app.StatusBarManager
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.content.res.Resources
import android.graphics.drawable.Icon
import android.hardware.usb.UsbManager
import android.net.VpnService
import android.os.Build
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.systemBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.PathMeasure
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.platform.LocalResources
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.core.content.ContextCompat
import kotlinx.coroutines.delay

class MainActivity : ComponentActivity() {
    /** Whether a computer running Cordon is at the other end of the cable right now. */
    private var cable by mutableStateOf(false)

    /** Whether Android still has to ask the user before Cordon may carry the traffic. */
    private var mustAsk by mutableStateOf(false)
    private var canNotify by mutableStateOf(true)

    /** Whether to offer Cordon's tile for Quick Settings: Android can add it on request, and it is not there yet. */
    private var offerTile by mutableStateOf(false)

    private val asked = registerForActivityResult(ActivityResultContracts.StartActivityForResult()) { result ->
        if (result.resultCode == RESULT_OK) share() else Link.state.value = Link.State.Failed(Link.Reason.Vpn)
        look()
    }
    private val notifications = registerForActivityResult(ActivityResultContracts.RequestPermission()) { allowed ->
        look()
        // The notification could not be shown until now: the service posts it again.
        if (allowed && Link.state.value.let { it is Link.State.Sharing || it is Link.State.Waiting }) LinkService.start(this)
    }

    /** Android's answer when the app asked for the cable itself. */
    private val granted = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            if (intent.getBooleanExtra(UsbManager.EXTRA_PERMISSION_GRANTED, false)) connect()
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        setContent {
            CordonTheme {
                val state by Link.state.collectAsState()
                Home(
                    state = state, cable = cable, mustAsk = mustAsk, canNotify = canNotify,
                    onStart = ::connect,
                    onStop = { LinkService.stop(this) },
                    onAllowNotifications = { if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) notifications.launch(Manifest.permission.POST_NOTIFICATIONS) },
                    onAbout = { AboutActivity.open(this) },
                    onAddTile = if (offerTile) ::addTile else null,
                )
            }
        }
        ContextCompat.registerReceiver(this, granted, IntentFilter(ACTION_GRANTED), ContextCompat.RECEIVER_NOT_EXPORTED)
        if (savedInstanceState == null) act(intent)
    }

    override fun onDestroy() {
        unregisterReceiver(granted)
        super.onDestroy()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        act(intent)
    }

    private fun act(intent: Intent) {
        test(intent)
        // The cable was plugged in before Android's request was answered: ask now.
        if (connectWhenShown) {
            connectWhenShown = false
            connect()
        }
    }

    /** Debug builds: `am start ... --ei test_port N` shares through the test cable (tools/e2e.sh). */
    private fun test(intent: Intent) {
        if (BuildConfig.DEBUG && intent.getIntExtra("test_port", 0) > 0 && VpnService.prepare(this) == null) {
            LinkService.start(this, intent)
        }
    }

    override fun onResume() {
        super.onResume()
        look()
    }

    private fun look() {
        val usb = getSystemService(UsbManager::class.java)
        cable = usb.accessoryList?.any { it.manufacturer == LinkService.MANUFACTURER && it.model == LinkService.MODEL } == true
        mustAsk = VpnService.prepare(this) != null
        canNotify = Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU ||
            checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED
        offerTile = Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU && !ShareTile.added(this)
    }

    /** Android asks the user whether to add the tile, and says what came of it. */
    private fun addTile() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return
        val tile = ComponentName(this, ShareTile::class.java)
        val icon = Icon.createWithResource(this, R.drawable.ic_notification)
        getSystemService(StatusBarManager::class.java).requestAddTileService(tile, getString(R.string.app_name), icon, mainExecutor) { result ->
            val there = result == StatusBarManager.TILE_ADD_REQUEST_RESULT_TILE_ADDED ||
                result == StatusBarManager.TILE_ADD_REQUEST_RESULT_TILE_ALREADY_ADDED
            if (there) ShareTile.remember(this, true)
            look()
        }
    }

    private fun connect() {
        // Plugged in before the app was installed, or opened by hand: Android has not handed the
        // cable over yet, so it is asked for.
        val usb = getSystemService(UsbManager::class.java)
        val accessory = usb.accessoryList?.firstOrNull { it.manufacturer == LinkService.MANUFACTURER && it.model == LinkService.MODEL }
        if (accessory != null && !usb.hasPermission(accessory)) {
            val answer = PendingIntent.getBroadcast(this, 0, Intent(ACTION_GRANTED).setPackage(packageName), PendingIntent.FLAG_MUTABLE)
            usb.requestPermission(accessory, answer)
            return
        }
        val ask = VpnService.prepare(this)
        if (ask == null) share() else asked.launch(ask)
    }

    private fun share() {
        LinkService.start(this)
        askToNotify()
    }

    /**
     * The notification is how sharing is seen and stopped from anywhere, so Android's question is
     * put the first time sharing starts. Once: after that the card on this screen offers it.
     */
    private fun askToNotify() {
        if (!Notifications.shouldAsk(this)) return
        Notifications.asked(this)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) notifications.launch(Manifest.permission.POST_NOTIFICATIONS)
    }

    companion object {
        /**
         * Set by [AttachActivity] when the cable was plugged in before the user answered Android's
         * requests. Not an extra of the intent: another app could set that.
         */
        @Volatile var connectWhenShown = false
        private const val ACTION_GRANTED = "dev.sidali.cordon.CABLE_GRANTED"
    }
}

@Composable
private fun Home(
    state: Link.State,
    cable: Boolean,
    mustAsk: Boolean,
    canNotify: Boolean,
    onStart: () -> Unit,
    onStop: () -> Unit,
    onAllowNotifications: () -> Unit,
    onAbout: () -> Unit,
    onAddTile: (() -> Unit)?,
) {
    val c = Tokens.colors
    val on = state is Link.State.Sharing || state is Link.State.Waiting
    Column(Modifier.fillMaxSize().systemBarsPadding().padding(horizontal = Tokens.gutter)) {
        Column(Modifier.weight(1f).verticalScroll(rememberScrollState())) {
            Spacer(Modifier.height(Tokens.space32))
            Text(stringResource(R.string.app_name), style = MaterialTheme.typography.headlineLarge)
            Spacer(Modifier.height(Tokens.space24))
            Hero(flowing = state is Link.State.Sharing, plugged = on || cable)
            Spacer(Modifier.height(Tokens.space24))

            Card {
                val (title, body) = when {
                    state is Link.State.Sharing -> R.string.sharing_title to R.string.sharing_body
                    state is Link.State.Waiting -> R.string.waiting_title to R.string.waiting_body
                    state is Link.State.Failed && state.reason == Link.Reason.Vpn -> R.string.failed_title to R.string.failed_vpn
                    state is Link.State.Failed -> R.string.failed_title to R.string.failed_cable
                    cable && mustAsk -> R.string.consent_title to R.string.consent_body
                    cable -> R.string.ready_title to R.string.ready_body
                    else -> R.string.off_title to R.string.off_body
                }
                Row(verticalAlignment = Alignment.CenterVertically) {
                    StatusDot(
                        color = when (state) {
                            is Link.State.Sharing -> c.success
                            is Link.State.Waiting -> c.warning
                            is Link.State.Failed -> c.danger
                            Link.State.Off -> c.outline
                        },
                        live = on,
                    )
                    Spacer(Modifier.width(Tokens.space12))
                    Text(stringResource(title), style = MaterialTheme.typography.titleMedium)
                }
                Spacer(Modifier.height(Tokens.space8))
                Text(stringResource(body), style = MaterialTheme.typography.bodyMedium, color = c.secondaryText)
                if (state is Link.State.Sharing) {
                    // Some apps only believe in Wi-Fi or mobile data: Android does not show them
                    // the tunnel as a network while the phone has neither.
                    Spacer(Modifier.height(Tokens.space8))
                    Text(stringResource(R.string.sharing_offline), style = MaterialTheme.typography.bodyMedium, color = c.secondaryText)
                    Spacer(Modifier.height(Tokens.space16))
                    Traffic()
                }
            }

            if (on && !canNotify) {
                Spacer(Modifier.height(Tokens.cardGap))
                Card {
                    Text(stringResource(R.string.notify_title), style = MaterialTheme.typography.titleMedium)
                    Spacer(Modifier.height(Tokens.space8))
                    Text(stringResource(R.string.notify_body), style = MaterialTheme.typography.bodyMedium, color = c.secondaryText)
                    Spacer(Modifier.height(Tokens.space8))
                    Capsule(stringResource(R.string.notify_allow), onAllowNotifications)
                }
            }
            Spacer(Modifier.height(Tokens.space16))
            Column(Modifier.fillMaxWidth(), horizontalAlignment = Alignment.CenterHorizontally) {
                if (onAddTile != null) TextLink(stringResource(R.string.tile_add), onAddTile)
                TextLink(stringResource(R.string.about_open), onAbout)
            }
            Spacer(Modifier.height(Tokens.space16))
        }

        when {
            on -> PrimaryButton(stringResource(R.string.stop), onClick = onStop)
            cable && mustAsk -> PrimaryButton(stringResource(R.string.consent_button), onClick = onStart)
            cable -> PrimaryButton(stringResource(R.string.start), onClick = onStart)
        }
        Spacer(Modifier.height(Tokens.space24))
    }
}

/** Received and sent, refreshed every second while the screen is shown. */
@Composable
private fun Traffic() {
    val totals by produceState(Link.received.get() to Link.sent.get()) {
        while (true) {
            value = Link.received.get() to Link.sent.get()
            delay(Tokens.refreshMs)
        }
    }
    val resources = LocalResources.current
    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(Tokens.space24)) {
        Figure(stringResource(R.string.received), bytes(resources, totals.first))
        Figure(stringResource(R.string.sent), bytes(resources, totals.second))
    }
}

@Composable
private fun Figure(label: String, value: String) {
    Column {
        SectionLabel(label)
        Spacer(Modifier.height(Tokens.space4))
        Text(value, style = MaterialTheme.typography.titleMedium)
    }
}

private fun bytes(resources: Resources, count: Long): String = when {
    count < 1_000 -> resources.getString(R.string.bytes, count)
    count < 1_000_000 -> resources.getString(R.string.kilobytes, count / 1e3)
    count < 1_000_000_000 -> resources.getString(R.string.megabytes, count / 1e6)
    else -> resources.getString(R.string.gigabytes, count / 1e9)
}

/**
 * A computer, a cable, a phone. The cable takes the app's color once plugged. While the connection
 * is shared it turns green, and three beads travel along it from the computer to the phone. Each
 * bead is set off from the cable by a ring of the page's color, so it shows whatever is behind it.
 */
@Composable
private fun Hero(flowing: Boolean, plugged: Boolean) {
    val c = Tokens.colors
    val travel by rememberInfiniteTransition(label = "hero").animateFloat(
        0f, 1f, infiniteRepeatable(tween(Tokens.heroLoopMs, easing = LinearEasing), RepeatMode.Restart), label = "travel",
    )
    Canvas(Modifier.fillMaxWidth().height(Tokens.heroHeight).clearAndSetSemantics {}) {
        val stroke = Stroke(Tokens.heroStroke.toPx(), cap = StrokeCap.Round, join = StrokeJoin.Round)
        val u = size.height / 100f
        val middle = size.width / 2f

        // Computer: a screen on a base.
        val screen = Size(70 * u, 46 * u)
        val screenAt = Offset(middle - 78 * u, 14 * u)
        drawRoundRect(c.text, screenAt, screen, CornerRadius(7 * u), style = stroke)
        drawLine(c.text, Offset(screenAt.x - 9 * u, 68 * u), Offset(screenAt.x + screen.width + 9 * u, 68 * u), stroke.width, StrokeCap.Round)

        // Phone.
        val phone = Size(30 * u, 56 * u)
        val phoneAt = Offset(middle + 50 * u, 30 * u)
        drawRoundRect(c.text, phoneAt, phone, CornerRadius(8 * u), style = stroke)

        // The cable, from under the computer to under the phone.
        val from = Offset(screenAt.x + screen.width / 2, 68 * u)
        val to = Offset(phoneAt.x + phone.width / 2, phoneAt.y + phone.height)
        val cable = Path().apply {
            moveTo(from.x, from.y)
            cubicTo(from.x, 104 * u, to.x, 110 * u, to.x, to.y)
        }
        drawPath(cable, if (flowing) c.success else if (plugged) c.accent else c.outline, style = stroke)

        if (flowing) {
            val measure = PathMeasure().apply { setPath(cable, false) }
            for (bead in 0 until 3) {
                val along = (travel + bead / 3f) % 1f
                // A bead grows out of the computer and shrinks into the phone, clear of their outlines.
                val size = (minOf(along, 1f - along) / 0.14f).coerceAtMost(1f)
                val at = measure.getPosition((0.06f + 0.88f * along) * measure.length)
                drawCircle(c.page, 6.2f * u * size, at)
                drawCircle(c.success, 4.4f * u * size, at)
            }
        }
    }
}
