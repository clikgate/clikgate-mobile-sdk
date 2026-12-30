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

    /** The organisation's public signing keys the app gave at install; empty until then. */
    @Volatile
    @JvmField
    var keys: List<String> = emptyList()

    /** The app's handler for a design's "another in-app message" and custom actions; null opens the app. */
    @Volatile
    @JvmField
    var onAction: ((String, String, Map<String, String>) -> Boolean)? = null
}
