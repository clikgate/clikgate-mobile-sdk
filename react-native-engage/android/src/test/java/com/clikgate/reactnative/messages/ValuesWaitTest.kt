package com.clikgate.reactnative.messages

import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicReference
import kotlin.concurrent.thread
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The wait between the add-on's question for the app's values and JavaScript's answer. The add-on asks on a
 * thread of its own; here that thread is the test's, and JavaScript is another thread.
 */
class ValuesWaitTest {
  private val needed = listOf("first_name", "balance")

  /** Runs [work] and says how many milliseconds it took. */
  private fun <T> timed(work: () -> T): Pair<T, Long> {
    val started = System.nanoTime()
    val result = work()
    return result to (System.nanoTime() - started) / 1_000_000
  }

  @Test
  fun anAnswerInTimeIsWhatTheAskingThreadGets() {
    // (A long wait: this is about the answer, not the clock, on a machine that may be busy)
    val wait = ValuesWait(waitMs = 10_000)
    val (given, took) = timed {
      wait.ask(needed) { ask, names ->
        thread { assertTrue(wait.answer(ask) { asked -> asked.associateWith { "value of $it" } }) }
        assertEquals(needed, names)
        true
      }
    }
    assertEquals(mapOf("first_name" to "value of first_name", "balance" to "value of balance"), given)
    // It went on when the answer came, not when the wait ran out
    assertTrue("took $took ms", took < 5_000)
    assertEquals(0, wait.open)
  }

  @Test
  fun anAnswerGivenBeforeTheQuestionWasEvenHandedOverIsTaken() {
    val wait = ValuesWait()
    val given = wait.ask(needed) { ask, _ ->
      assertTrue(wait.answer(ask) { mapOf("first_name" to "Ada") })
      true
    }
    assertEquals(mapOf("first_name" to "Ada"), given)
  }

  @Test
  fun noAnswerMeansNothingAfterTheWaitAndNeverLonger() {
    val wait = ValuesWait()
    val (given, took) = timed { wait.ask(needed) { _, _ -> true } }
    assertEquals(emptyMap<String, String?>(), given)
    assertTrue("took $took ms", took in 290..1_500)
    assertEquals(0, wait.open)
  }

  @Test
  fun theWaitIsTheAddOnsOwn300Milliseconds() {
    assertEquals(300L, ValuesWait.WAIT_MS)
  }

  @Test
  fun aLateAnswerIsDroppedUnread() {
    val wait = ValuesWait(waitMs = 30)
    val number = AtomicInteger()
    assertEquals(emptyMap<String, String?>(), wait.ask(needed) { ask, _ -> number.set(ask); true })
    var read = false
    assertFalse(wait.answer(number.get()) { read = true; mapOf("first_name" to "Ada") })
    assertFalse(read)
    assertEquals(0, wait.open)
  }

  @Test
  fun aSecondAnswerIsDroppedUnread() {
    val wait = ValuesWait()
    val second = AtomicReference<Boolean?>()
    var readTwice = false
    val given = wait.ask(needed) { ask, _ ->
      assertTrue(wait.answer(ask) { mapOf("first_name" to "Ada") })
      second.set(wait.answer(ask) { readTwice = true; mapOf("first_name" to "Eve") })
      true
    }
    assertEquals(mapOf("first_name" to "Ada"), given)
    assertEquals(false, second.get())
    assertFalse(readTwice)
  }

  @Test
  fun anAnswerToAQuestionNobodyAskedIsDropped() {
    val wait = ValuesWait()
    assertFalse(wait.answer(7) { mapOf("first_name" to "Ada") })
    assertFalse(wait.answer(0) { mapOf("first_name" to "Ada") })
    assertFalse(wait.answer(-1) { mapOf("first_name" to "Ada") })
    assertEquals(0, wait.open)
  }

  @Test
  fun aQuestionThatCouldNotBeHandedOverIsNotWaitedFor() {
    val wait = ValuesWait()
    val (given, took) = timed { wait.ask(needed) { _, _ -> false } }
    assertEquals(emptyMap<String, String?>(), given)
    assertTrue("took $took ms", took < 1_000)
    assertEquals(0, wait.open)
  }

  @Test
  fun aHandOverThatThrowsIsNotWaitedForAndNothingIsThrown() {
    val wait = ValuesWait()
    val (given, took) = timed { wait.ask(needed) { _, _ -> throw IllegalStateException("no JavaScript") } }
    assertEquals(emptyMap<String, String?>(), given)
    assertTrue("took $took ms", took < 1_000)
    assertEquals(0, wait.open)
  }

  @Test
  fun anAnswerThatCannotBeReadIsNothing() {
    val wait = ValuesWait(waitMs = 10_000)
    // What the answering thread (JavaScript's) gets back: true, never the exception
    val taken = AtomicReference<Any?>()
    val given = wait.ask(needed) { ask, _ ->
      thread {
        taken.set(
          try {
            wait.answer(ask) { throw IllegalArgumentException("not a map") }
          } catch (t: Throwable) {
            t
          },
        )
      }.join()
      true
    }
    assertEquals(true, taken.get())
    assertEquals(emptyMap<String, String?>(), given)
    assertEquals(0, wait.open)
  }

  @Test
  fun whenTheJavaScriptGoesEveryWaitingThreadGoesOnAtOnceWithNothing() {
    val wait = ValuesWait(waitMs = 5_000)
    val asking = CountDownLatch(3)
    val results = Array(3) { AtomicReference<Map<String, String?>?>() }
    val threads = (0 until 3).map { i ->
      thread {
        results[i].set(wait.ask(needed) { _, _ -> asking.countDown(); true })
      }
    }
    assertTrue(asking.await(2, TimeUnit.SECONDS))
    assertEquals(3, wait.open)
    val (_, took) = timed {
      wait.release()
      threads.forEach { it.join(2_000) }
    }
    assertTrue("took $took ms", took < 1_000)
    for (result in results) assertEquals(emptyMap<String, String?>(), result.get())
    assertEquals(0, wait.open)
  }

  @Test
  fun anAnswerAfterTheJavaScriptWentIsDropped() {
    val wait = ValuesWait(waitMs = 5_000)
    val number = AtomicInteger()
    val handed = CountDownLatch(1)
    val result = AtomicReference<Map<String, String?>?>()
    val asker = thread { result.set(wait.ask(needed) { ask, _ -> number.set(ask); handed.countDown(); true }) }
    assertTrue(handed.await(2, TimeUnit.SECONDS))
    wait.release()
    asker.join(2_000)
    assertFalse(wait.answer(number.get()) { mapOf("first_name" to "Ada") })
    assertEquals(emptyMap<String, String?>(), result.get())
  }

  @Test
  fun moreOpenQuestionsThanTheAddOnEverHasAreNotWaitedFor() {
    val wait = ValuesWait(waitMs = 5_000, most = 2)
    val asking = CountDownLatch(2)
    val threads = (0 until 2).map { thread { wait.ask(needed) { _, _ -> asking.countDown(); true } } }
    assertTrue(asking.await(2, TimeUnit.SECONDS))
    var handed = false
    val (given, took) = timed { wait.ask(needed) { _, _ -> handed = true; true } }
    assertEquals(emptyMap<String, String?>(), given)
    assertFalse(handed)
    assertTrue("took $took ms", took < 1_000)
    wait.release()
    threads.forEach { it.join(2_000) }
    assertEquals(0, wait.open)
  }

  @Test
  fun eachQuestionGetsItsOwnAnswerWhenSeveralAreOpen() {
    val wait = ValuesWait(waitMs = 5_000)
    val numbers = Array(3) { AtomicInteger() }
    val handed = CountDownLatch(3)
    val results = Array(3) { AtomicReference<Map<String, String?>?>() }
    val threads = (0 until 3).map { i ->
      thread {
        results[i].set(wait.ask(listOf("n$i")) { ask, _ -> numbers[i].set(ask); handed.countDown(); true })
      }
    }
    assertTrue(handed.await(2, TimeUnit.SECONDS))
    // Answered in another order than they were asked
    for (i in listOf(2, 0, 1)) {
      assertTrue(wait.answer(numbers[i].get()) { asked -> mapOf(asked[0] to "for $i") })
    }
    threads.forEach { it.join(2_000) }
    for (i in 0 until 3) assertEquals(mapOf("n$i" to "for $i"), results[i].get())
    assertEquals(setOf(1, 2, 3), numbers.map { it.get() }.toSet())
  }

  @Test
  fun aThreadTheAddOnStopsLeavesAtOnceAndStaysMarkedAsStopped() {
    val wait = ValuesWait(waitMs = 5_000)
    val handed = CountDownLatch(1)
    val interrupted = AtomicReference<Boolean?>()
    val result = AtomicReference<Map<String, String?>?>()
    val asker = thread {
      result.set(wait.ask(needed) { _, _ -> handed.countDown(); true })
      interrupted.set(Thread.currentThread().isInterrupted)
    }
    assertTrue(handed.await(2, TimeUnit.SECONDS))
    val (_, took) = timed {
      asker.interrupt()
      asker.join(2_000)
    }
    assertTrue("took $took ms", took < 1_000)
    assertEquals(emptyMap<String, String?>(), result.get())
    assertEquals(true, interrupted.get())
    assertEquals(0, wait.open)
  }

  @Test
  fun nothingOfAnAnswerStaysAfterItWasTaken() {
    val wait = ValuesWait()
    repeat(200) { round ->
      val given = wait.ask(needed) { ask, _ ->
        wait.answer(ask) { mapOf("first_name" to "Ada $round") }
        true
      }
      assertEquals(mapOf("first_name" to "Ada $round"), given)
    }
    assertEquals(0, wait.open)
    // The class holds the open questions and a counter, and nothing else
    val fields = ValuesWait::class.java.declaredFields.filter { !java.lang.reflect.Modifier.isStatic(it.modifiers) }.map { it.name }.sorted()
    assertEquals(listOf("last", "lock", "most", "waitMs", "waiting"), fields)
  }

  @Test
  fun aThousandQuestionsAnsweredFromAnotherThreadEachGetTheirOwnValue() {
    val wait = ValuesWait(waitMs = 10_000)
    val wrong = AtomicInteger()
    repeat(1_000) { round ->
      val given = wait.ask(listOf("n")) { ask, _ ->
        thread { wait.answer(ask) { mapOf("n" to "v$round") } }
        true
      }
      if (given != mapOf("n" to "v$round")) wrong.incrementAndGet()
    }
    assertEquals(0, wrong.get())
    assertEquals(0, wait.open)
  }
}
