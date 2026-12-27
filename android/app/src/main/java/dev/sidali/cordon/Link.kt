package dev.sidali.cordon

import java.util.concurrent.atomic.AtomicLong
import kotlinx.coroutines.flow.MutableStateFlow

/** What the screen and the notification show. Written by [LinkService], read by everyone. */
object Link {
    sealed interface State {
        /** No cable, or sharing stopped here. */
        data object Off : State

        /** The cable is open, the computer has not answered (yet, or any more). */
        data object Waiting : State

        /** Packets are flowing. */
        data object Sharing : State

        data class Failed(val reason: Reason) : State
    }

    enum class Reason { Vpn, Cable }

    val state = MutableStateFlow<State>(State.Off)

    /** Bytes through the tunnel since sharing started. */
    val received = AtomicLong()
    val sent = AtomicLong()
}
