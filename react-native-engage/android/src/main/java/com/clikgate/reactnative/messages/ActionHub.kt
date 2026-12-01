package com.clikgate.reactnative.messages

import com.clikgate.messages.ClikgateActionHandler
import com.clikgate.messages.ClikgateMessages
import java.lang.ref.WeakReference

/**
 * Custom actions, for the life of the process. The add-on keeps a handler for good once it is registered, and
 * JavaScript comes and goes (a reload makes a new module): so each key is registered once, with a handler that
 * passes the tap on to whichever module is alive now.
 */
internal object ActionHub {
  private var module: WeakReference<ClikgateMessagesModule>? = null
  private val registered = HashSet<String>()

  @Synchronized
  fun attach(m: ClikgateMessagesModule) {
    module = WeakReference(m)
  }

  @Synchronized
  fun detach(m: ClikgateMessagesModule) {
    if (module?.get() === m) module = null
  }

  fun register(keys: List<String>) {
    for (key in keys) {
      val fresh = synchronized(this) { registered.add(key) }
      if (fresh) ClikgateMessages.registerAction(key, ClikgateActionHandler { values -> deliver(key, values) })
    }
  }

  /** Runs on the main thread, just after the tap. Never waits for JavaScript. */
  private fun deliver(key: String, values: Map<String, String>) {
    val m = synchronized(this) { module?.get() }
    // No JavaScript to run it (a reload in progress, or none any more): the add-on reports the tap as failed
    if (m == null || !m.emitAction(key, values)) throw IllegalStateException("no JavaScript to run the action")
  }
}
