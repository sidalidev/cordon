package dev.sidali.cordon

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.os.Build

/** Whether Android's question about notifications still has to be put, which happens once. */
object Notifications {
    private const val PREFERENCES = "cordon"
    private const val ASKED = "asked_to_notify"

    fun allowed(context: Context): Boolean =
        Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU ||
            context.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED

    fun shouldAsk(context: Context): Boolean =
        !allowed(context) && !context.getSharedPreferences(PREFERENCES, Context.MODE_PRIVATE).getBoolean(ASKED, false)

    fun asked(context: Context) {
        context.getSharedPreferences(PREFERENCES, Context.MODE_PRIVATE).edit().putBoolean(ASKED, true).apply()
    }
}
