package com.clikgate.messages.internal.gate

import android.app.Activity
import android.app.AlertDialog
import com.clikgate.messages.R
import com.clikgate.messages.internal.safety.Guard
import com.clikgate.messages.internal.safety.GuardSite
import java.lang.ref.WeakReference

/**
 * The question a phone asks before it is paired with the dashboard: "Pair this phone to preview drafts?", with
 * the app's name and what pairing does, in the system's own dialog. A phone becomes a preview phone only by what
 * its user does on it: a code the app hands over is sent, and a link that opens the app pairs, only once the
 * person has answered "Pair" here.
 *
 * One question at a time. Main thread.
 */
internal object PairingConfirm {
    private const val MAX_NAME = 60

    private class Question(@JvmField val dialog: AlertDialog, @JvmField val on: WeakReference<Activity>, @JvmField val answer: (Boolean?) -> Unit)

    private var up: Question? = null

    /**
     * The last "Pair" answer was "Pair and show my values": pictures this phone takes for the dashboard show the
     * app's own values (on this phone only; they are covered otherwise).
     */
    @Volatile
    @JvmField
    var showValues = false

    /** True while the question is on screen. */
    val showing: Boolean get() = up != null

    /** The app's name as the phone shows it under its icon; its package name when it has none. */
    fun appName(activity: Activity): String {
        val label = try {
            activity.applicationInfo.loadLabel(activity.packageManager).toString().trim()
        } catch (_: Throwable) {
            ""
        }
        return label.ifEmpty { activity.packageName }.take(MAX_NAME)
    }

    /** What pairing does, with the app's name in it: the words of the question, and of the screen a code is typed on. */
    fun words(activity: Activity): String = activity.getString(R.string.clikgate_msg_pair_text, appName(activity))

    /**
     * Asks over [activity]. [done] runs once, on the main thread: true for "Pair", false for "Not now" and for a
     * question the person closed, null when the question went without an answer (its screen closed under it).
     * Returns false, and [done] never runs, when the question couldn't be shown: [activity] is closing, or a
     * question is already up.
     */
    fun show(activity: Activity, done: (Boolean?) -> Unit): Boolean = Guard.main(GuardSite.CALLBACK, null, false) {
        if (up != null || activity.isFinishing || activity.isDestroyed) return@main false
        var answered = false
        val answer = { yes: Boolean? ->
            if (!answered) {
                answered = true
                up = null
                done(yes)
            }
        }
        val dialog = AlertDialog.Builder(activity)
            .setTitle(R.string.clikgate_msg_pair_title)
            .setMessage(words(activity))
            .setPositiveButton(R.string.clikgate_msg_pair_yes) { _, _ ->
                Guard.mainDo(GuardSite.CALLBACK, null) {
                    showValues = false
                    answer(true)
                }
            }
            .setNeutralButton(R.string.clikgate_msg_pair_values) { _, _ ->
                Guard.mainDo(GuardSite.CALLBACK, null) {
                    showValues = true
                    answer(true)
                }
            }
            .setNegativeButton(R.string.clikgate_msg_pair_no) { _, _ -> Guard.mainDo(GuardSite.CALLBACK, null) { answer(false) } }
            .setOnCancelListener { Guard.mainDo(GuardSite.CALLBACK, null) { answer(false) } }
            // After a button or a cancel this changes nothing; alone, the question went with its screen
            .setOnDismissListener { Guard.mainDo(GuardSite.CALLBACK, null) { answer(null) } }
            .create()
        dialog.show()
        up = Question(dialog, WeakReference(activity), answer)
        true
    }

    /** [activity] is closing: a question that is up on it goes with it, unanswered. */
    fun screenGone(activity: Activity) {
        val question = up ?: return
        if (question.on.get() !== activity) return
        try {
            question.dialog.dismiss()
        } catch (_: Throwable) {
        }
        Guard.mainDo(GuardSite.CALLBACK, null) { question.answer(null) }
    }

    /** Tests only: no question is up, and none is answered. */
    fun resetForTests() {
        val question = up ?: return
        up = null
        try {
            question.dialog.setOnDismissListener(null)
            question.dialog.dismiss()
        } catch (_: Throwable) {
        }
    }
}
