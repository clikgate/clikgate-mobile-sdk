package com.clikgate.messages.guidance.internal

import android.os.Handler
import android.os.HandlerThread
import android.os.Process

/**
 * The add-on's own queue for work that waits on the network (its report, the guidance list, pictures, anchor names),
 * so Clikgate Engage's work threads stay free for its own short work. One thread, made when first needed; a job
 * never throws out.
 */
internal object Lane {
    private val handler: Handler by lazy {
        val t = HandlerThread("clikgate-guidance", Process.THREAD_PRIORITY_BACKGROUND)
        t.start()
        Handler(t.looper)
    }

    /** Tests run each job at once, on their own thread. */
    @JvmField
    var inline = false

    fun run(task: () -> Unit): Boolean = if (inline) {
        try {
            task()
        } catch (_: Throwable) {
        }
        true
    } else try {
        handler.post {
            try {
                task()
            } catch (_: Throwable) {
            }
        }
    } catch (_: Throwable) {
        false
    }
}
