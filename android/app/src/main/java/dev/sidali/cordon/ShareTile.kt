package dev.sidali.cordon

import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.hardware.usb.UsbManager
import android.net.VpnService
import android.os.Build
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService
import kotlinx.coroutines.Job
import kotlinx.coroutines.MainScope
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch

/**
 * Cordon in Quick Settings: whether the phone is using the computer's Internet, and one tap to
 * stop or start, from anywhere and without opening the app.
 */
class ShareTile : TileService() {
    private val scope = MainScope()
    private var watching: Job? = null

    override fun onTileAdded() = remember(this, true)

    override fun onTileRemoved() = remember(this, false)

    override fun onStartListening() {
        watching?.cancel()
        watching = scope.launch { Link.state.collect(::show) }
    }

    override fun onStopListening() {
        watching?.cancel()
        watching = null
    }

    override fun onDestroy() {
        scope.cancel()
        super.onDestroy()
    }

    override fun onClick() {
        val state = Link.state.value
        when {
            state is Link.State.Sharing || state is Link.State.Waiting -> LinkService.stop(this)
            // Android's first request needs a screen, and so does a refusal: the app shows both.
            plugged(this) && VpnService.prepare(this) == null && runCatching { LinkService.start(this) }.isSuccess -> Unit
            else -> openApp()
        }
    }

    private fun show(state: Link.State) {
        val tile = qsTile ?: return
        val on = state is Link.State.Sharing || state is Link.State.Waiting
        tile.state = if (on) Tile.STATE_ACTIVE else Tile.STATE_INACTIVE
        tile.label = getString(R.string.app_name)
        tile.subtitle = getString(
            when {
                state is Link.State.Sharing -> R.string.tile_on
                state is Link.State.Waiting -> R.string.tile_waiting
                plugged(this) -> R.string.tile_off
                else -> R.string.tile_unplugged
            },
        )
        tile.updateTile()
    }

    private fun openApp() {
        if (plugged(this)) MainActivity.connectWhenShown = true
        val intent = Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            startActivityAndCollapse(PendingIntent.getActivity(this, 0, intent, PendingIntent.FLAG_IMMUTABLE))
        } else {
            @Suppress("DEPRECATION", "StartActivityAndCollapseDeprecated")
            startActivityAndCollapse(intent)
        }
    }

    companion object {
        private const val PREFERENCES = "cordon"
        private const val ADDED = "tile_added"

        /** Whether a computer running Cordon is at the other end of the cable. */
        fun plugged(context: Context): Boolean =
            context.getSystemService(UsbManager::class.java).accessoryList
                ?.any { it.manufacturer == LinkService.MANUFACTURER && it.model == LinkService.MODEL } == true

        /** Whether the tile is among the user's Quick Settings, as far as Android said. */
        fun added(context: Context): Boolean =
            context.getSharedPreferences(PREFERENCES, Context.MODE_PRIVATE).getBoolean(ADDED, false)

        fun remember(context: Context, added: Boolean) {
            context.getSharedPreferences(PREFERENCES, Context.MODE_PRIVATE).edit().putBoolean(ADDED, added).apply()
        }
    }
}
