package com.clikgate.reactnative.messages

/**
 * The organisation's public signing keys, as the first `configure` that brought any gave them. They hold for
 * the life of the process: a later call, from this run of the JavaScript or the next, can't change the keys a
 * message's signature is checked against. New keys come with a new version of the app.
 */
internal object SigningKeys {
  /** The keys to give the add-on, and whether they are earlier ones kept in place of the ones given now. */
  class Held(val keys: List<String>, val kept: Boolean)

  private var first: List<String>? = null

  @Synchronized
  fun hold(given: List<String>): Held {
    val held = first
    if (held == null) {
      if (given.isNotEmpty()) first = ArrayList(given)
      return Held(given, false)
    }
    return Held(held, HashSet(given) != HashSet(held))
  }
}
