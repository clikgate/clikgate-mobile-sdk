package com.clikgate.reactnative.messages

import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/**
 * One question of the Clikgate Engage add-on for the app's own values, waiting for JavaScript's answer.
 *
 * The add-on asks on a thread of its own and wants the answer as the result of that call; JavaScript can only
 * answer later, from another thread. So the asking thread waits here, never longer than the add-on itself gives
 * the app ([WAIT_MS]), and goes on with nothing when no answer came: the message then shows its fallbacks.
 *
 * A value is in here only between JavaScript's answer and the moment the asking thread takes it, which is at
 * once. Nothing is kept after that, nothing is written anywhere, and an answer that comes late, twice or for a
 * question nobody asked is dropped unread.
 *
 * It touches nothing of React Native or the platform, and is run as unit tests.
 */
internal class ValuesWait(private val waitMs: Long = WAIT_MS, private val most: Int = MOST_WAITING) {
  private class Asked(val needed: List<String>) {
    val done = CountDownLatch(1)
    var given: Map<String, String?>? = null
  }

  private val lock = Any()
  private val waiting = HashMap<Int, Asked>()
  private var last = 0

  /**
   * Asks for [needed] and waits for the answer. [send] hands the question, by its number, to JavaScript and
   * says whether it could: when it couldn't, or threw, nothing is waited for. Answers what JavaScript gave for
   * this question, or nothing. Never throws.
   */
  fun ask(needed: List<String>, send: (ask: Int, needed: List<String>) -> Boolean): Map<String, String?> {
    val asked = Asked(needed)
    val ask = synchronized(lock) {
      // More questions than the add-on ever has open at once: something is wrong, and nobody waits
      if (waiting.size >= most) return emptyMap()
      last = if (last == Int.MAX_VALUE) 1 else last + 1
      waiting[last] = asked
      last
    }
    try {
      if (send(ask, needed)) asked.done.await(waitMs, TimeUnit.MILLISECONDS)
    } catch (stopped: InterruptedException) {
      // The add-on is stopping its thread: it hears of it as it would have without this wait
      Thread.currentThread().interrupt()
    } catch (t: Throwable) {
      // The question couldn't be handed over: the fallbacks show
    }
    synchronized(lock) {
      waiting.remove(ask)
      val given = asked.given
      asked.given = null
      return given ?: emptyMap()
    }
  }

  /**
   * JavaScript's answer to the question [ask]. [read] is given the names that question asked for and answers
   * the values for them; it runs only while the question is still open. False when nobody waits for it.
   */
  fun answer(ask: Int, read: (needed: List<String>) -> Map<String, String?>): Boolean {
    val asked = synchronized(lock) { waiting[ask] } ?: return false
    val given = try {
      read(asked.needed)
    } catch (t: Throwable) {
      emptyMap()
    }
    synchronized(lock) {
      // Answered, or given up, while the answer was read: this one is dropped
      if (waiting[ask] !== asked) return false
      waiting.remove(ask)
      asked.given = given
    }
    asked.done.countDown()
    return true
  }

  /** There is no JavaScript to answer any more (it is being loaded again, or is gone): nobody waits on. */
  fun release() {
    val all = synchronized(lock) {
      val open = ArrayList(waiting.values)
      waiting.clear()
      open
    }
    for (asked in all) asked.done.countDown()
  }

  /** How many questions are open. */
  val open: Int get() = synchronized(lock) { waiting.size }

  companion object {
    /** As long as the add-on gives the app for its values. */
    const val WAIT_MS = 300L

    /** The add-on asks one question at a time; a few more are let wait before something is taken to be wrong. */
    const val MOST_WAITING = 4
  }
}
