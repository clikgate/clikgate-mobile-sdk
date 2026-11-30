package com.clikgate.messages.testkit;

import java.lang.reflect.Method;

/**
 * The time the current thread itself has run, from the Java runtime the tests run on. (Looked up by name: the
 * Android classes the tests compile against don't have it, the runtime underneath does.)
 */
public final class ThreadTime {
    private static final Object BEAN;
    private static final Method RUNNING;

    static {
        try {
            BEAN = Class.forName("java.lang.management.ManagementFactory").getMethod("getThreadMXBean").invoke(null);
            RUNNING = Class.forName("java.lang.management.ThreadMXBean").getMethod("getCurrentThreadCpuTime");
        } catch (ReflectiveOperationException e) {
            throw new IllegalStateException(e);
        }
    }

    private ThreadTime() {}

    /** Nanoseconds the current thread has run. */
    public static long nanos() {
        try {
            return (Long) RUNNING.invoke(BEAN);
        } catch (ReflectiveOperationException e) {
            throw new IllegalStateException(e);
        }
    }
}
