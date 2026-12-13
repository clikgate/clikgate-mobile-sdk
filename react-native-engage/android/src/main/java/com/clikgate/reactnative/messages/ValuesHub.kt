package com.clikgate.reactnative.messages

import android.os.Looper
import com.clikgate.messages.ClikgateMessageValues
import com.clikgate.messages.ClikgateMessages
import com.facebook.react.bridge.ReadableMap
import com.facebook.react.bridge.ReadableType
import java.lang.ref.WeakReference

/**
 * The app's own values, for the life of the process. The add-on keeps the function it is given for good, and
 * JavaScript comes and goes (a reload makes a new module): so the add-on is given one function, once, which asks
 * whichever module is alive now, and only while that run of the JavaScript has a function of the app's to ask.
 *
 * What the add-on does with a value (matching by name, taking only text, cleaning, cutting, the fallbacks, its
 * own 300 ms) is the add-on's. Here a value is passed on and nothing else: see [ValuesWait].
 */
internal object ValuesHub {
  private val wait = ValuesWait()
  private var module: WeakReference<ClikgateMessagesModule>? = null
  private var present = false
  private var given = false

  /** [m] is the module of the JavaScript that runs now, and says whether that JavaScript has a function to ask. */
  fun listen(m: ClikgateMessagesModule, has: Boolean) {
    val first = synchronized(this) {
      module = WeakReference(m)
      present = has
      if (has && !given) {
        given = true
        true
      } else {
        false
      }
    }
    if (!has) wait.release()
    if (first) ClikgateMessages.onMessageValues(ClikgateMessageValues { needed -> ask(needed) })
  }

  /** [m]'s run of the JavaScript is over: a question it was asked is answered with nothing, now. */
  fun detach(m: ClikgateMessagesModule) {
    synchronized(this) {
      if (module?.get() !== m) return
      module = null
      present = false
    }
    wait.release()
  }

  /** JavaScript's answer to the question [ask]: for the names asked for, what it gave as text. Any thread. */
  fun answer(ask: Int, values: ReadableMap): Boolean =
    wait.answer(ask) { needed ->
      val out = HashMap<String, String?>()
      for (name in needed) {
        if (values.hasKey(name) && values.getType(name) == ReadableType.String) out[name] = values.getString(name)
      }
      out
    }

  /**
   * Runs on a thread of the add-on's, just before a message that uses [needed] is drawn. Waits for JavaScript
   * no longer than the add-on gives the app, and never on the main thread.
   */
  private fun ask(needed: List<String>): Map<String, String?> {
    val m = synchronized(this) { if (present) module?.get() else null }
    // No JavaScript with a function to ask (none was given, or a reload is in progress): the fallbacks show
    if (m == null || Looper.myLooper() == Looper.getMainLooper()) return emptyMap()
    return wait.ask(needed) { ask, names -> m.emitValues(ask, names) }
  }
}
