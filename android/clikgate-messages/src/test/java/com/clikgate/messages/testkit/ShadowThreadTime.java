package com.clikgate.messages.testkit;

import android.os.Debug;
import org.robolectric.annotation.Implementation;
import org.robolectric.annotation.Implements;
import org.robolectric.shadows.ShadowDebug;

/**
 * Gives the tests what every phone has: the time a thread itself has run, as opposed to the time that passed
 * while it waited for a processor. With it the module's time limits behave in tests as they do on a phone, however
 * busy the machine that runs the tests is.
 */
@Implements(Debug.class)
public class ShadowThreadTime extends ShadowDebug {
    @Implementation
    protected static long threadCpuTimeNanos() {
        return ThreadTime.nanos();
    }
}
