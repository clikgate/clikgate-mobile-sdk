package com.clikgate.messages.safety

import android.app.Activity
import android.view.View
import com.clikgate.messages.internal.host.OverlayRequest
import com.clikgate.messages.internal.image.ImageDecoder
import com.clikgate.messages.internal.image.ImageMemory
import com.clikgate.messages.internal.layout.LayoutEngine
import com.clikgate.messages.internal.layout.MessageFormat
import com.clikgate.messages.internal.runtime.MessagePipeline
import com.clikgate.messages.internal.runtime.MessagesRuntime
import com.clikgate.messages.internal.safety.MessageRef
import com.clikgate.messages.internal.safety.MessageSession
import com.clikgate.messages.internal.safety.Refused
import com.clikgate.messages.internal.safety.Safety
import com.clikgate.messages.internal.safety.SkipReason
import com.clikgate.messages.internal.safety.SkipReporter
import com.clikgate.messages.testkit.Layouts
import com.clikgate.messages.testkit.MessageTest
import com.clikgate.messages.testkit.Rig
import com.clikgate.messages.testkit.TestComponents
import com.clikgate.messages.testkit.TestStyles
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import java.io.File
import java.util.concurrent.CopyOnWriteArrayList

/** What is reported as `inapp_render_skipped`, how often, and with which code. */
@RunWith(RobolectricTestRunner::class)
internal class ReportRulesTest : MessageTest() {
    private val reports = CopyOnWriteArrayList<Pair<String, SkipReason>>()

    private fun reporting() = Safety.setReporter(SkipReporter { ref, reason -> reports.add(ref.key to reason) })

    @Test
    fun theCodesAreTheOnesEveryPlatformReports() {
        val codes = SkipReason.values().map { it.code }
        assertEquals(
            listOf(
                "schema_version_unsupported", "unknown_block", "block_not_drawn", "unknown_field", "unknown_style", "unknown_icon",
                "unknown_action", "invalid_layout", "limit_exceeded", "image_size", "text_too_long", "too_many_lines",
                "frame_too_tall", "box_out_of_bounds", "text_missing", "action_unsafe",
                "action_unavailable", "action_failed", "asset_missing", "asset_corrupt", "asset_store_full",
                "image_decode_failed", "image_too_large", "image_format_unsupported", "memory_low", "out_of_memory",
                "prepare_timeout", "layout_timeout", "layout_failed", "render_failed", "render_timeout",
                "host_unavailable", "previous_crash", "circuit_open", "internal_error", "signature_invalid",
            ),
            codes,
        )
        // What the events endpoint accepts as a reason
        for (code in codes) assertTrue(code, Regex("^[a-z0-9_]{1,40}$").matches(code))
    }

    @Test
    fun aMessageThatOnlyHasToWaitIsReportedOnceAndStaysShowable() {
        reporting()
        val ref = MessageRef("iam_a", 3)
        Safety.note(ref, SkipReason.ASSET_STORE_FULL)
        Safety.note(ref, SkipReason.ASSET_STORE_FULL)
        Safety.note(MessageRef("iam_a", 3), SkipReason.ASSET_STORE_FULL)
        assertEquals(listOf("iam_a:3" to SkipReason.ASSET_STORE_FULL), reports)
        assertTrue("waiting isn't failing", Safety.mayShow(ref))
        assertFalse(Safety.tripped)
        // Another reason, another version: each once
        Safety.note(ref, SkipReason.HOST_UNAVAILABLE)
        Safety.note(MessageRef("iam_a", 4), SkipReason.ASSET_STORE_FULL)
        assertEquals(3, reports.size)
    }

    @Test
    fun aMessageWhoseImageWasGoneFromTheStoreIsTriedAgainLater() {
        reporting()
        var now = 1_800_000_000_000L
        Safety.clock = { now }
        val ref = MessageRef("iam_img", 1)
        // The phone cleared its cache, or a new manifest took the file: the image is fetched again
        Safety.refuse(ref, SkipReason.ASSET_MISSING)
        assertFalse(Safety.mayShow(ref))
        now += Safety.MEMORY_PAUSE_MS + 1
        assertTrue("by then its image is back", Safety.mayShow(ref))
        assertEquals(listOf("iam_img:1" to SkipReason.ASSET_MISSING), reports)
        // What is wrong with the message itself stays wrong for the launch
        Safety.refuse(ref, SkipReason.INVALID_LAYOUT)
        now += Safety.MEMORY_PAUSE_MS * 10
        assertFalse(Safety.mayShow(ref))
    }

    @Test
    fun aRefusedDraftBeingPreviewedMayBePutRightUnderTheSameVersion() {
        reporting()
        // A draft keeps its version while its author works on it: what was wrong a moment ago may be right now
        val draft = MessageRef("iam_draft", 4, preview = true)
        Safety.refuse(draft, SkipReason.INVALID_LAYOUT)
        assertTrue("the next manifest may bring it right", Safety.mayShow(draft))
        assertEquals(listOf("iam_draft:4" to SkipReason.INVALID_LAYOUT), reports)
        // The same message, published, stays away for the launch
        val published = MessageRef("iam_live", 4)
        Safety.refuse(published, SkipReason.INVALID_LAYOUT)
        assertFalse(Safety.mayShow(published))
        // And a draft that breaks the renderer (not a refusal) is kept away like any other
        Safety.onFailure(draft, SkipReason.RENDER_FAILED, expected = false)
        assertFalse(Safety.mayShow(draft))
    }

    @Test
    fun aLaunchSendsAtMostFortyReports() {
        reporting()
        for (i in 0 until 60) Safety.refuse(MessageRef("iam_$i", 1), SkipReason.INVALID_LAYOUT)
        for (i in 0 until 60) Safety.note(MessageRef("iam_n$i", 1), SkipReason.ASSET_STORE_FULL)
        assertEquals(Safety.MAX_REPORTS, reports.size)
        assertEquals(40, Safety.MAX_REPORTS)
        // The messages past the limit are still kept off the screen: only the report is dropped
        assertFalse(Safety.mayShow(MessageRef("iam_59", 1)))
    }

    @Test
    fun reportsMadeBeforeAnyoneListensAreKeptAndSentOnce() {
        Safety.note(MessageRef("iam_early", 1), SkipReason.ASSET_STORE_FULL)
        Safety.refuse(MessageRef("iam_early", 1), SkipReason.UNKNOWN_FIELD)
        reporting()
        assertEquals(listOf("iam_early:1" to SkipReason.ASSET_STORE_FULL, "iam_early:1" to SkipReason.UNKNOWN_FIELD), reports)
    }

    @Test
    fun onceTheBreakerIsOpenAMessageThatWouldHaveShownSaysSoOnce() {
        reporting()
        val components = TestComponents.all()
        val pipeline = MessagePipeline(LayoutEngine(components, TestStyles), ImageMemory(256L * 1024 * 1024, false), null)
        repeat(Safety.BREAKER_FAILURES) { Safety.onFailure(null, SkipReason.RENDER_FAILED, expected = false) }
        assertTrue(Safety.tripped)
        var prepared = 0
        repeat(2) {
            val session = MessageSession(MessageRef("iam_later", 1))
            pipeline.prepare(session, Rig.input(Layouts.card())) { prepared++ }
            assertFalse(session.alive)
        }
        settle()
        assertEquals(0, prepared)
        assertEquals(listOf("iam_later:1" to SkipReason.CIRCUIT_OPEN), reports)
    }

    /** A screen whose window has no content frame to put a pop-up in. */
    class BareActivity : Activity() {
        @Suppress("UNCHECKED_CAST")
        override fun <T : View?> findViewById(id: Int): T =
            (if (id == android.R.id.content) null else super.findViewById<View?>(id)) as T
    }

    @Test
    fun aScreenThatCannotHoldAPopUpIsReportedAndNothingBreaks() {
        startModule()
        reporting()
        val host = MessagesRuntime.overlay
        Robolectric.buildActivity(BareActivity::class.java).setup()
        idle()
        val request = OverlayRequest(MessageRef("iam_pop", 1), MessageFormat.DIALOG) { w ->
            Rig.input(Layouts.card(), MessageFormat.DIALOG, env = Rig.env(widthPx = w))
        }
        assertFalse(host.show(request))
        assertFalse(host.show(request))
        assertFalse(host.showing)
        assertEquals(listOf("iam_pop:1" to SkipReason.HOST_UNAVAILABLE), reports)
        // It may still be shown on a screen that can hold it
        assertTrue(Safety.mayShow(MessageRef("iam_pop", 1)))
    }

    @Test
    fun aFileThatIsNotAMessageImageIsRefusedByKind() {
        fun reason(file: File): SkipReason = try {
            ImageDecoder.bounds(file)
            fail("accepted ${file.name}")
            SkipReason.INTERNAL_ERROR
        } catch (e: Refused) {
            e.reason
        }
        // Not an image at all
        val text = File(app.cacheDir, "not-an-image").apply { writeText("<html>hello</html>") }
        assertEquals(SkipReason.IMAGE_DECODE_FAILED, reason(text))
        // An image, but not a PNG, JPEG or WebP (a 1x1 GIF)
        val gif = File(app.cacheDir, "one-pixel.gif").apply {
            writeBytes(
                intArrayOf(
                    0x47, 0x49, 0x46, 0x38, 0x39, 0x61, 0x01, 0x00, 0x01, 0x00, 0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0xFF, 0xFF,
                    0xFF, 0x21, 0xF9, 0x04, 0x01, 0x00, 0x00, 0x00, 0x00, 0x2C, 0x00, 0x00, 0x00, 0x00, 0x01, 0x00, 0x01, 0x00,
                    0x00, 0x02, 0x02, 0x44, 0x01, 0x00, 0x3B,
                ).map { it.toByte() }.toByteArray(),
            )
        }
        assertEquals(SkipReason.IMAGE_FORMAT_UNSUPPORTED, reason(gif))
        // A PNG is fine, whatever its size on screen
        val png = Rig.image(app, 64, 32)
        assertEquals(listOf(64, 32), ImageDecoder.bounds(png.file).toList())
    }
}
