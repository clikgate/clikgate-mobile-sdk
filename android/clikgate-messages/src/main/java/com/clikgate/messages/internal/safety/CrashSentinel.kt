package com.clikgate.messages.internal.safety

import org.json.JSONObject

/**
 * The guard can't catch a native crash, a freeze the system ends, or the app being killed for memory. So before a
 * message's views are built its id is written down ([arm]), and the note is removed once the message has been on
 * screen for a moment or has left it ([disarm]).
 *
 * A note still there at the next launch ([recover]) means the app ended while that message was being drawn: that
 * message version isn't drawn on this phone again for [blockForMs] (a week; ten minutes with a test key, where
 * developers stop the app all the time) and is reported once ([SkipReason.PREVIOUS_CRASH]).
 *
 * A launch that ended with notes is one strike, however many messages were being drawn in it (two places on the
 * first screen, a place that rotates five messages): a process also ends because the person swiped the app away,
 * the system needed its memory, or the app's own code crashed. Only a second such launch within
 * [STRIKE_WINDOW_MS] switches the whole module off on this phone for [SAFE_MODE_MS].
 *
 * State thread and work threads only (it writes a file). Every change is one step under the store's lock
 * ([StateStore.edit]): two places prepare their messages on two threads at the same moment.
 */
internal class CrashSentinel(private val store: StateStore, private val clock: () -> Long = System::currentTimeMillis) {
    /** How long a suspected message version stays off this phone's screen. Set once the key's mode is known. */
    @Volatile
    @JvmField
    var blockForMs: Long = LIVE_BLOCK_MS

    /** Called once when the module wakes. Returns the message versions suspected of ending the last launch. */
    fun recover(): List<MessageRef> {
        val suspects = ArrayList<MessageRef>()
        var safe = false
        store.edit { state ->
            val armed = state.optJSONObject(K_ARMED) ?: return@edit false
            val keys = armed.keys()
            while (keys.hasNext()) {
                val key = keys.next()
                val id = key.substringBeforeLast(':')
                val version = key.substringAfterLast(':').toIntOrNull() ?: continue
                if (id.isNotEmpty()) suspects.add(MessageRef(id, version))
            }
            state.remove(K_ARMED)
            if (suspects.isEmpty()) return@edit true
            val now = clock()
            val blocked = state.optJSONObject(K_BLOCKED) ?: JSONObject()
            for (s in suspects) blocked.put(s.key, now)
            // Only the most recent ones are kept
            while (blocked.length() > MAX_BLOCKED) {
                val oldest = blocked.keys().asSequence().minByOrNull { blocked.optLong(it) } ?: break
                blocked.remove(oldest)
            }
            state.put(K_BLOCKED, blocked)
            // One strike for the launch that ended, whatever the number of messages noted in it
            val last = state.optLong(K_LAST_STRIKE, 0L)
            if (last > 0 && now - last in 0..STRIKE_WINDOW_MS) {
                state.put(K_SAFE_UNTIL, now + SAFE_MODE_MS)
                safe = true
            }
            state.put(K_LAST_STRIKE, now)
            true
        }
        if (safe) MsgLog.w("in-app messages are off on this phone for a day (the app closed twice while one was drawn)")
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
        val at = store.longIn(K_BLOCKED, ref.key)
        if (at <= 0L) return false
        val age = clock() - at
        // A clock set back must not block for ever either
        return age < blockForMs && age > -blockForMs
    }

    /** Forgets every suspected message (the developer's "Clear cache"). */
    fun forgive() {
        store.edit { state ->
            val had = state.has(K_BLOCKED) || state.has(K_SAFE_UNTIL) || state.has(K_LAST_STRIKE)
            state.remove(K_BLOCKED)
            state.remove(K_SAFE_UNTIL)
            state.remove(K_LAST_STRIKE)
            had
        }
    }

    /**
     * Before the views of one showing of [ref] are built. Each showing has a note of its own, counted under the
     * message: a story's next part, or a message drawn again, is noted while the one before it is still up, and
     * the end of that one leaves the newer note standing. False when the note couldn't be written (then the
     * message isn't drawn, and nothing of the note is kept, in memory either).
     */
    fun arm(ref: MessageRef): Boolean = count(ref, 1, true) || !count(ref, -1, false)

    /** One showing of [ref] has been on screen for a moment, or has left it. */
    fun disarm(ref: MessageRef) {
        count(ref, -1, true)
    }

    /** Adds [by] to the showings of [ref] that are being drawn; [save] false changes what is in memory only. */
    private fun count(ref: MessageRef, by: Int, save: Boolean): Boolean = store.edit { state ->
        val armed = state.optJSONObject(K_ARMED) ?: JSONObject()
        val had = armed.optInt(ref.key)
        if (had + by > 0) armed.put(ref.key, had + by) else armed.remove(ref.key)
        if (armed.length() > 0) state.put(K_ARMED, armed) else state.remove(K_ARMED)
        save && had + by >= 0
    }

    companion object {
        const val STRIKE_WINDOW_MS = 24 * 60 * 60 * 1000L
        const val SAFE_MODE_MS = 24 * 60 * 60 * 1000L
        /**
         * How long a message must be on screen before its note is removed: its opening animation (220 ms at
         * most) and time for several frames after it, on a slow phone too. Not longer: every process that ends
         * while a note stands is blamed on the message, whatever really ended it.
         */
        const val SETTLE_MS = 400L
        private const val MAX_BLOCKED = 20
        const val LIVE_BLOCK_MS = 7 * 24 * 60 * 60 * 1000L
        const val TEST_BLOCK_MS = 10 * 60 * 1000L
        const val K_ARMED = "armed"
        const val K_BLOCKED = "blocked"
        const val K_LAST_STRIKE = "last_strike"
        const val K_SAFE_UNTIL = "safe_until"
    }
}
