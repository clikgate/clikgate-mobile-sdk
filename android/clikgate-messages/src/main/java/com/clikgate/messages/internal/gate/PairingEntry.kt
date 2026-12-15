package com.clikgate.messages.internal.gate

import android.app.Activity
import android.app.AlertDialog
import android.content.pm.ApplicationInfo
import android.text.InputFilter
import android.text.InputType
import android.widget.EditText
import com.clikgate.messages.internal.assets.MessageHttp
import com.clikgate.messages.internal.safety.Guard
import com.clikgate.messages.internal.safety.GuardSite

/**
 * A small screen to type or paste the dashboard's pairing code into, for developers: one text field and a
 * button, in the system's own dialog.
 *
 * It exists in debuggable builds only. In any other build [show] does nothing and answers false, whatever calls
 * it, so nothing of it can ever appear in an app people install from a store (there the app hands the code over
 * itself, with `ClikgateMessages.pair`, which asks the person first). This screen names the app and says what
 * pairing does itself, so its "Pair" is the person's answer and no second question follows. It asks for no
 * permission (no camera: the code is typed, or pasted from the QR code's text).
 */
internal object PairingEntry {
    /** What can be typed: the code itself (6 to 12 letters and digits), or the whole text of the QR code. */
    const val MAX_LENGTH = 64

    /**
     * Shows the screen over [activity]. [done] runs on the main thread with true when the phone is paired, false
     * when it isn't or the screen was closed. Returns false, and never calls [done], when the screen isn't shown:
     * the app isn't debuggable, or [activity] is closing. Main thread.
     */
    fun show(activity: Activity, http: MessageHttp, gate: ActivationGate, done: (Boolean) -> Unit): Boolean =
        Guard.main(GuardSite.CALLBACK, null, false) {
            val debuggable = (activity.applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE) != 0
            if (!debuggable || activity.isFinishing || activity.isDestroyed) return@main false
            val field = EditText(activity)
            field.setSingleLine()
            field.hint = HINT
            field.inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS or InputType.TYPE_TEXT_FLAG_CAP_CHARACTERS
            field.filters = arrayOf(InputFilter.LengthFilter(MAX_LENGTH))
            var answered = false
            val answer = { paired: Boolean ->
                if (!answered) {
                    answered = true
                    Guard.mainDo(GuardSite.CALLBACK, null) { done(paired) }
                }
            }
            val no = { Guard.mainDo(GuardSite.CALLBACK, null) { answer(false) } }
            val dialog = AlertDialog.Builder(activity)
                .setTitle(TITLE)
                // The screen a code is typed on names the app and says what pairing does
                .setMessage(PairingConfirm.words(activity))
                .setView(field)
                .setPositiveButton(PAIR) { _, _ ->
                    Guard.mainDo(GuardSite.CALLBACK, null) {
                        val code = Pairing.codeFrom(field.text?.toString())
                        if (code == null) answer(false) else Pairing.pair(code, http, gate) { answer(it) }
                    }
                }
                .setNegativeButton(android.R.string.cancel) { _, _ -> no() }
                .setOnCancelListener { Guard.mainDo(GuardSite.CALLBACK, null) { answer(false) } }
                .create()
            dialog.show()
            true
        }

    private const val TITLE = "Pair with the Clikgate dashboard"
    private const val HINT = "Pairing code"
    private const val PAIR = "Pair"
}
