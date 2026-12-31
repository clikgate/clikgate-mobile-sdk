package com.clikgate.richpush

import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The code this package shares with the rich push add-on for apps with native Clikgate Engage: each of these files
 * is that add-on's file with only its package, its imports and its resource names changed. What differs between the
 * two (keys, threads, in-app messages and custom actions) lives in `Host.kt` and the public object.
 */
class SharedFilesTest {
    private val here = File("src/main/java/com/clikgate/richpush/internal")
    private val native = File("../clikgate-rich-push/src/main/java/com/clikgate/messages/richpush/internal")
    private val shared = listOf(
        "AddonReport.kt", "Design.kt", "DesignSeal.kt", "Drawer.kt", "Engine.kt", "Net.kt", "Pictures.kt", "Push.kt", "Settings.kt",
        "Store.kt", "Taps.kt",
    )

    /** The native add-on's text as it reads in this package. */
    private fun mapped(text: String): String = text.lines().joinToString("\n") { line ->
        when {
            line == "package com.clikgate.messages.richpush.internal" -> "package com.clikgate.richpush.internal"
            line == "import com.clikgate.messages.richpush.R" -> "import com.clikgate.richpush.R"
            line.startsWith("import com.clikgate.messages.internal.") -> "import com.clikgate.richpush.internal.kit." + line.substringAfterLast('.')
            else -> line.replace("clikgate_rich_push", "clikgate_rpc").replace("clikgate_rp_", "clikgate_rpc_")
        }
    }

    @Test
    fun eachSharedFileIsTheNativeAddOnsOwn() {
        for (name in shared) {
            val from = File(native, name)
            assertTrue("$name not found in the native add-on", from.isFile)
            assertEquals("$name differs from the native add-on's", mapped(from.readText()), File(here, name).readText())
        }
    }

    @Test
    fun everyOtherFileIsListedAsThisPackagesOwn() {
        val own = setOf("Host.kt")
        val present = here.listFiles().orEmpty().filter { it.isFile && it.name.endsWith(".kt") }.map { it.name }.toSet()
        assertEquals(emptySet<String>(), present - shared.toSet() - own)
    }
}
