package com.clikgate.messages.richpush.internal

import android.content.Context
import android.os.Handler
import android.os.HandlerThread
import android.os.Process
import com.clikgate.ClikgateRequestContext
import com.clikgate.messages.internal.gate.SigningState
import com.clikgate.messages.internal.layout.DesignMode
import com.clikgate.messages.internal.layout.FramePlan
import com.clikgate.messages.internal.manifest.Manifest
import com.clikgate.messages.internal.manifest.Messages
import com.clikgate.messages.internal.runtime.ActionSource
import com.clikgate.messages.internal.runtime.MessagesRuntime
import com.clikgate.messages.internal.safety.MessageRef
import com.clikgate.messages.internal.safety.MessageSession
import com.clikgate.messages.internal.safety.MessageThreads
import java.io.File
import org.json.JSONObject

/**
 * What the add-on takes from Clikgate Engage: its signing keys and signed settings, its threads, and its in-app
 * messages and custom actions for a tap.
 */
internal object Host {
    /** Work that waits on the network runs here, never on Clikgate Engage's own work threads. */
    private val lane: Handler by lazy {
        val t = HandlerThread("clikgate-rich-push", Process.THREAD_PRIORITY_BACKGROUND)
        t.start()
        Handler(t.looper)
    }

    fun isMain(): Boolean = MessageThreads.isMain()

    /** Short work: drawing again from what the phone holds, writing an event down. */
    fun work(task: () -> Unit): Boolean = MessageThreads.onWork { task() }

    /** Work that waits on the network (the start, sending what waits, a push handed over on the main thread). */
    fun lane(task: () -> Unit): Boolean = try {
        lane.post {
            try {
                task()
            } catch (_: Throwable) {
            }
        }
    } catch (_: Throwable) {
        false
    }

    fun main(delayMs: Long = 0L, task: () -> Unit) = MessageThreads.postMain({ task() }, delayMs)

    /** Runs [task] after [delayMs] (a time limit's cut-off); the returned task cancels it. */
    fun later(delayMs: Long, task: () -> Unit): () -> Unit {
        val f = MessageThreads.onStateLater(delayMs, task)
        return { f?.cancel(false) }
    }

    /** The organisation's public signing keys the app gave Clikgate Engage. */
    fun keys(store: Store): List<String> = MessagesRuntime.signingKeys

    /**
     * The organisation's signed settings Clikgate Engage holds, read as Engage reads them for its action checks (the
     * allowed web domains count for designs too); null when it holds none.
     */
    fun settings(context: Context, mode: String): JSONObject? = try {
        SigningState(SigningState.fileFor(File(context.noBackupFilesDir, "clikgate_messages"), mode)).held?.let { h ->
            Manifest(JSONObject()).also { it.rule(JSONObject(h.optString("signed")), h) }.policy
        }
    } catch (_: Throwable) {
        null
    }

    /** A request context saved by an earlier process; Clikgate Engage apps configure the core first, so none. */
    @Suppress("UNUSED_PARAMETER")
    fun saved(context: Context?): ClikgateRequestContext? = null

    @Suppress("UNUSED_PARAMETER")
    fun seen(context: Context?, ctx: ClikgateRequestContext) = Unit

    @Suppress("UNUSED_PARAMETER")
    fun forget(context: Context?) = Unit

    /** Hands the in-app message [id] to Clikgate Engage once it is running, as a message's own button would. */
    fun message(context: Context, id: String, data: Map<String, String>): Boolean {
        if (!Taps.launch(context)) return false
        follow(id, 0)
        return true
    }

    private fun follow(id: String, tries: Int) {
        val front = MessagesRuntime.tracker.current
        if (MessagesRuntime.active && front != null) {
            val frame = FramePlan(0, null, DesignMode.MATCH_APP, "", 0.0, 0.0, 1.0, 0, 0, emptyList(), emptyMap(), null, 0, false)
            Messages.followOn(id, ActionSource(MessageSession(MessageRef(id, 0)), frame, null, front))
        } else if (tries < 20) {
            main(500L) { follow(id, tries + 1) }
        }
    }

    /** The app's own action [key], registered with Clikgate Engage. */
    fun custom(context: Context, key: String, data: Map<String, String>): Boolean {
        val handler = Messages.actions[key] ?: return false
        if (!Taps.launch(context)) return false
        main {
            try {
                handler(data)
            } catch (_: Throwable) {
            }
        }
        return true
    }
}
