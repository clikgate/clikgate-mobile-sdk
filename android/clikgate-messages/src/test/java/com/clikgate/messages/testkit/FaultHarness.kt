package com.clikgate.messages.testkit

import com.clikgate.messages.internal.safety.FaultHook
import com.clikgate.messages.internal.safety.Guard
import com.clikgate.messages.internal.safety.GuardSite
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger

/**
 * The fault-injection harness. It runs a flow once to learn every guarded step the flow goes through (each entry
 * of each [GuardSite], by how many times that site has been entered), then runs the flow again once for every
 * step, breaking exactly that step with an error: an ordinary exception, an out-of-memory error and a stack
 * overflow in turn. After each run the caller checks that nothing escaped and nothing is left half-shown.
 *
 * A new renderer, block component or format gets its fault test by putting its flow through [exhaust].
 */
internal class FaultHarness {
    /** One broken step: the [occurrence]-th entry (from 1) of [site], failing with [error]. */
    class Fault(val site: GuardSite, val occurrence: Int, val error: Throwable) {
        val hit = AtomicBoolean(false)
        override fun toString(): String = "$site #$occurrence with ${error.javaClass.simpleName}"
    }

    /** The steps the last [record] saw: site to how often it was entered. */
    val seen = ConcurrentHashMap<GuardSite, AtomicInteger>()

    /** Runs [flow] with nothing broken and notes every guarded step it takes. */
    fun record(flow: () -> Unit) {
        seen.clear()
        Guard.faults = FaultHook { site -> seen.getOrPut(site) { AtomicInteger() }.incrementAndGet() }
        try {
            flow()
        } finally {
            Guard.faults = null
        }
    }

    /** Every step to break, at most [perSite] entries of each site (the first ones and the last). */
    fun faults(perSite: Int = 4): List<Fault> {
        val out = ArrayList<Fault>()
        var n = 0
        for (site in GuardSite.values()) {
            val count = seen[site]?.get() ?: continue
            val picks = ((1..minOf(count, perSite - 1)) + count).distinct()
            for (k in picks) out.add(Fault(site, k, error(n++)))
        }
        return out
    }

    private fun error(n: Int): Throwable = when (n % 3) {
        0 -> IllegalStateException("injected")
        1 -> OutOfMemoryError("injected")
        else -> StackOverflowError("injected")
    }

    /** Breaks [fault] while [flow] runs. */
    fun inject(fault: Fault, flow: () -> Unit) {
        val counts = ConcurrentHashMap<GuardSite, AtomicInteger>()
        Guard.faults = FaultHook { site ->
            if (site == fault.site && counts.getOrPut(site) { AtomicInteger() }.incrementAndGet() == fault.occurrence) {
                fault.hit.set(true)
                throw fault.error
            }
        }
        try {
            flow()
        } finally {
            Guard.faults = null
        }
    }
}
