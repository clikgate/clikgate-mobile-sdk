package com.clikgate.messages.richpush.internal

/** What the app chose for the add-on's notifications. */
internal object Settings {
    @Volatile
    @JvmField
    var channel: String? = null

    @Volatile
    @JvmField
    var smallIcon: Int = 0

    @Volatile
    @JvmField
    var color: Int = 0
}
