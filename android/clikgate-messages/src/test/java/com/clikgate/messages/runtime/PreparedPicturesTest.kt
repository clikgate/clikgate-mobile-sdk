package com.clikgate.messages.runtime

import android.graphics.Bitmap
import android.os.Looper
import com.clikgate.messages.internal.blocks.BlockView
import com.clikgate.messages.internal.blocks.Blocks
import com.clikgate.messages.internal.blocks.Shadows
import com.clikgate.messages.internal.image.ImageMemory
import com.clikgate.messages.internal.layout.BlockComponent
import com.clikgate.messages.internal.layout.BlockComponents
import com.clikgate.messages.internal.layout.BlockKind
import com.clikgate.messages.internal.layout.FramePlan
import com.clikgate.messages.internal.layout.LayoutEngine
import com.clikgate.messages.internal.layout.PlacedBlock
import com.clikgate.messages.internal.runtime.MessagePipeline
import com.clikgate.messages.internal.runtime.Prepared
import com.clikgate.messages.internal.safety.MessageRef
import com.clikgate.messages.internal.safety.MessageSession
import com.clikgate.messages.internal.theme.AppTheme
import com.clikgate.messages.internal.theme.Styles
import com.clikgate.messages.testkit.Layouts
import com.clikgate.messages.testkit.Layouts.container
import com.clikgate.messages.testkit.Layouts.heading
import com.clikgate.messages.testkit.Layouts.message
import com.clikgate.messages.testkit.Layouts.obj
import com.clikgate.messages.testkit.MessageTest
import com.clikgate.messages.testkit.Rig
import com.clikgate.messages.testkit.TestComponents
import com.clikgate.messages.testkit.TestStyles
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNotSame
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner

/**
 * What a block has made ahead for its view (the picture of a shadow, on phones whose canvas doesn't draw one): made
 * while the message is prepared, off the main thread, and counted and given back with the message's images.
 */
@RunWith(RobolectricTestRunner::class)
internal class PreparedPicturesTest : MessageTest() {
    private val sdk = BlockView.sdk

    @After
    fun restore() {
        BlockView.sdk = sdk
    }

    private fun prepared(pipeline: MessagePipeline, session: MessageSession, content: org.json.JSONObject = Layouts.card()): Prepared {
        var result: Prepared? = null
        pipeline.prepare(session, Rig.input(content)) { result = it }
        await(what = "the message to be prepared") { result != null }
        return result!!
    }

    @Test
    fun itIsMadeOffTheMainThreadCountedWithTheMessagesImagesAndGivenBackWithThem() {
        val components = TestComponents.all()
        val real = components.of(BlockKind.HEADING)!!
        var madeOn: Thread? = null
        components.register(BlockKind.HEADING, object : BlockComponent by real {
            override fun prepare(placed: PlacedBlock, frame: FramePlan): Pair<String, Bitmap>? {
                madeOn = Thread.currentThread()
                return "\$made" to Bitmap.createBitmap(64, 32, Bitmap.Config.ALPHA_8)
            }
        })
        val memory = ImageMemory(256L * 1024 * 1024, false)
        val session = MessageSession(MessageRef("iam_made", 1))
        val p = prepared(MessagePipeline(LayoutEngine(components, TestStyles), memory, null), session)
        assertNotNull(madeOn)
        assertNotSame("not on the main thread", Looper.getMainLooper().thread, madeOn)
        val picture = p.bitmaps["h\$made"]
        assertNotNull("handed to the views under the block's id", picture)
        assertEquals(1, memory.count)
        assertEquals("counted", ImageMemory.sizeOf(picture!!), memory.usedBytes)
        session.close()
        idle()
        assertEquals("given back when the message ends", 0, memory.count)
        assertEquals(0L, memory.usedBytes)
    }

    @Test
    fun aPictureThereIsNoRoomForIsLeftOutAndTheMessageIsStillShown() {
        val components = TestComponents.all()
        val real = components.of(BlockKind.HEADING)!!
        var made: Bitmap? = null
        components.register(BlockKind.HEADING, object : BlockComponent by real {
            override fun prepare(placed: PlacedBlock, frame: FramePlan): Pair<String, Bitmap>? =
                ("\$made" to Bitmap.createBitmap(2048, 2048, Bitmap.Config.ALPHA_8)).also { made = it.second }
        })
        // A phone with very little memory to spare for messages: 4 MB of pictures would not fit
        val memory = ImageMemory(12L * 1024 * 1024, true)
        assertTrue(memory.totalLimit < 4L * 1024 * 1024)
        val session = MessageSession(MessageRef("iam_tight", 1))
        val p = prepared(MessagePipeline(LayoutEngine(components, TestStyles), memory, null), session)
        assertTrue("the message is prepared all the same", session.alive)
        assertNull(p.bitmaps["h\$made"])
        assertEquals(0, memory.count)
        assertTrue("and the picture isn't kept", made!!.isRecycled)
        session.close()
    }

    @Test
    fun aBoxWithAShadowGetsItsShadowPictureOnlyWhereTheCanvasNeedsOne() {
        val components = BlockComponents()
        Blocks.registerInto(components)
        val theme = AppTheme()
        val memory = ImageMemory(256L * 1024 * 1024, false)
        val pipeline = MessagePipeline(LayoutEngine(components, Styles { theme }), memory, null)
        val shadow = obj("y" to 8, "blur" to 16, "color" to "#000000CC")
        val content = message(container("root", container("box", heading(), style = obj("background" to "#FFFFFF", "corner_radius" to 8, "shadow" to shadow))))
        // From Android 9 on the platform draws the shadow itself: nothing is made
        val modern = MessageSession(MessageRef("iam_modern", 1))
        assertTrue(prepared(pipeline, modern, content).bitmaps.isEmpty())
        modern.close()
        idle()
        // Android 8: a small picture of the shadow's shape, one byte a pixel
        BlockView.sdk = 26
        val old = MessageSession(MessageRef("iam_old", 1))
        val p = prepared(pipeline, old, content)
        val picture = p.bitmaps["box" + Shadows.KEY]
        assertNotNull(picture)
        assertEquals(Bitmap.Config.ALPHA_8, picture!!.config)
        assertTrue("small: ${picture.width} x ${picture.height}", picture.width * picture.height <= 65_536)
        assertEquals(ImageMemory.sizeOf(picture), memory.usedBytes)
        assertFalse(picture.isRecycled)
        old.close()
        idle()
        assertEquals(0L, memory.usedBytes)
    }
}
