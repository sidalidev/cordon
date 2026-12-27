package dev.sidali.cordon

import android.app.Activity
import android.content.Intent
import android.net.VpnService
import android.os.Bundle

/**
 * Opened by Android when a computer running Cordon is plugged in. It shows nothing: it starts the
 * tunnel and leaves, so plugging the cable does not take the user away from what they were doing.
 * The first time, Android's own request has to be answered, and that needs a screen.
 */
class AttachActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // Android can refuse a service started from behind the lock screen: the app's screen then
        // takes over, and starts it once it is in front.
        val started = VpnService.prepare(this) == null && runCatching { LinkService.start(this) }.isSuccess
        // The screen is also shown once to put Android's question about notifications.
        if (!started || Notifications.shouldAsk(this)) {
            MainActivity.connectWhenShown = true
            startActivity(Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        }
        finish()
    }
}
