package com.clikgate.messages.internal.safety

import org.json.JSONObject

/**
 * The guard can't catch a native crash, a freeze the system ends, or the app being killed for memory. So before a
 * message's views are built its id is written down ([arm]), and the note is removed once the message has been on
 * screen for a moment or has left it ([disarm]).
 *
 * A note still there at the next launch ([recover]) means the app ended while that message was being drawn: that
 * message version isn't drawn on this phone again for [blockForMs] (a week; ten minutes with a test key, where
 * developers stop the app all the time) and is reported once ([SkipReason.PREVIOUS_CRASH]). A second note within
 * [STRIKE_WINDOW_MS] switches the whole module off on this phone for [SAFE_MODE_MS].
 *
 * State thread and work threads only (it writes a file).
 */
internal class CrashSentinel(private val store: StateStore, private val clock: () -> Long = System::currentTimeMillis) {
    /** How long a suspected message version stays off this phone's screen. Set once the key's mode is known. */
    @Volatile
    @JvmField
    var blockForMs: Long = LIVE_BLOCK_MS

    /** Called once when the module wakes. Returns the message versions suspected of ending the last launch. */
    fun recover(): List<MessageRef> {
        val armed = store.json(K_ARMED) ?: return emptyList()
        val suspects = ArrayList<MessageRef>()
        val keys = armed.keys()
        while (keys.hasNext()) {
            val key = keys.next()
            val id = key.substringBeforeLast(':')
            val version = key.substringAfterLast(':').toIntOrNull() ?: continue
            if (id.isNotEmpty()) suspects.add(MessageRef(id, version))
        }
        store.put(K_ARMED, null)
        if (suspects.isEmpty()) return suspects
        val now = clock()
        val blocked = blocked()
        for (s in suspects) blocked.put(s.key, now)
        // Only the most recent ones are kept
        while (blocked.length() > MAX_BLOCKED) {
            val oldest = blocked.keys().asSequence().minByOrNull { blocked.optLong(it) } ?: break
            blocked.remove(oldest)
        }
        store.put(K_BLOCKED, blocked)
        val last = store.long(K_LAST_STRIKE)
        if (suspects.size > 1 || (last > 0 && now - last in 0..STRIKE_WINDOW_MS)) {
            store.put(K_SAFE_UNTIL, now + SAFE_MODE_MS)
            MsgLog.w("in-app messages are off on this phone for a day (the app closed twice while one was drawn)")
        }
        store.put(K_LAST_STRIKE, now)
        return suspects
    }

    /** When safe mode ends (0: not in safe mode). */
    fun safeModeUntil(): Long = store.long(K_SAFE_UNTIL)

    /** True while the module is switched off on this phone after repeated suspected crashes. */
    fun safeMode(): Boolean {
        val until = safeModeUntil()
        val now = clock()
        // A clock set far back must not keep the module off for ever
        return until > now && until - now <= SAFE_MODE_MS
    }

    fun isBlocked(ref: MessageRef): Boolean {
        val at = blocked().optLong(ref.key, 0L)
        if (at <= 0L) return false
        val age = clock() - at
        // A clock set back must not block for ever either
        return age < blockForMs && age > -blockForMs
    }

    /** Forgets every suspected message (the developer's "Clear cache"). */
    fun forgive() {
        store.put(K_BLOCKED, null)
        store.put(K_SAFE_UNTIL, null)
        store.put(K_LAST_STRIKE, null)
    }

    /** Before [ref]'s views are built. False when the note couldn't be written (then the message isn't drawn). */
    fun arm(ref: MessageRef): Boolean {
        val armed = store.json(K_ARMED) ?: JSONObject()
        armed.put(ref.key, clock())
        return store.put(K_ARMED, armed)
    }

    /** [ref] has been on screen for a moment, or has left it. */
    fun disarm(ref: MessageRef) {
        val armed = store.json(K_ARMED) ?: return
        if (!armed.has(ref.key)) return
        armed.remove(ref.key)
        store.put(K_ARMED, if (armed.length() == 0) null else armed)
    }

    /** Suspected message versions and when each was noted. */
    private fun blocked(): JSONObject = store.json(K_BLOCKED) ?: JSONObject()

    companion object {
        const val STRIKE_WINDOW_MS = 24 * 60 * 60 * 1000L
        const val SAFE_MODE_MS = 24 * 60 * 60 * 1000L
        /** How long a message must be on screen before its note is removed. */
        const val SETTLE_MS = 1_000L
        private const val MAX_BLOCKED = 20
        const val LIVE_BLOCK_MS = 7 * 24 * 60 * 60 * 1000L
        const val TEST_BLOCK_MS = 10 * 60 * 1000L
        const val K_ARMED = "armed"
        const val K_BLOCKED = "blocked"
        const val K_LAST_STRIKE = "last_strike"
        const val K_SAFE_UNTIL = "safe_until"
    }
}
