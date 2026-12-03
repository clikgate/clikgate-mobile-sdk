package com.clikgate.messages.image

import android.graphics.Bitmap
import android.graphics.Canvas
import android.view.View
import com.clikgate.messages.internal.image.ImageDecoder
import com.clikgate.messages.internal.image.ImageMemory
import com.clikgate.messages.internal.image.MessageImages
import com.clikgate.messages.internal.safety.FaultHook
import com.clikgate.messages.internal.safety.Guard
import com.clikgate.messages.internal.safety.GuardSite
import com.clikgate.messages.internal.safety.MessageRef
import com.clikgate.messages.internal.safety.MessageSession
import com.clikgate.messages.internal.safety.Refused
import com.clikgate.messages.internal.safety.Safety
import com.clikgate.messages.internal.safety.SkipReason
import com.clikgate.messages.internal.view.MessageImageView
import com.clikgate.messages.testkit.MessageTest
import com.clikgate.messages.testkit.Rig
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import java.io.File

@RunWith(RobolectricTestRunner::class)
internal class ImageTest : MessageTest() {
    private val mb = ImageMemory.MB

    private fun session(id: String = "iam_a") = MessageSession(MessageRef(id, 1))

    @Test
    fun anImageIsDecodedAtTheSizeItIsShownNeverAtFullSize() {
        // A 3x image, 1080 x 720, shown in a 360 x 240 pixel box
        val source = Rig.image(app, 1080, 720)
        val memory = ImageMemory(256 * mb, lowMemoryPhone = false)
        val s = session()
        val bitmap = MessageImages(s, memory).load(source.file, source.sha256, 360, 240, true, null)
        assertEquals(360, bitmap.width)
        assertEquals(240, bitmap.height)
        assertEquals(360L * 240 * 4, memory.usedBytes)
        assertTrue("a ninth of the full image's memory", memory.usedBytes * 8 < 1080L * 720 * 4)
        assertEquals(Bitmap.DENSITY_NONE, bitmap.density)
    }

    @Test
    fun theSizeFollowsTheFitAndIsNeverLargerThanTheFile() {
        // cover fills the box (the larger scale), contain fits inside it (the smaller)
        assertEquals(listOf(300, 200), ImageDecoder.targetSize(1200, 800, 300, 100, true, 1).toList())
        assertEquals(listOf(150, 100), ImageDecoder.targetSize(1200, 800, 300, 100, false, 1).toList())
        // A small file in a large box isn't blown up
        assertEquals(listOf(100, 50), ImageDecoder.targetSize(100, 50, 1000, 1000, true, 1).toList())
        assertEquals(listOf(150, 100), ImageDecoder.targetSize(1200, 800, 300, 100, true, 2).toList())
        assertEquals(listOf(1, 1), ImageDecoder.targetSize(1, 1, 1, 1, true, 4).toList())

        val source = Rig.image(app, 200, 100)
        val s = session()
        val bitmap = MessageImages(s, ImageMemory(256 * mb, false)).load(source.file, source.sha256, 2000, 2000, true, null)
        assertEquals(200, bitmap.width)
        assertEquals(100, bitmap.height)
    }

    @Test
    fun aVeryLargeImageNeverSitsInMemoryAtFullSize() {
        // The largest image a message may have: 4000 x 2000 (8 megapixels) would be 32 MB decoded; the box is
        // 800 x 400
        val source = Rig.image(app, 4000, 2000)
        val memory = ImageMemory(64 * mb, lowMemoryPhone = true)
        val before = Runtime.getRuntime().let { it.totalMemory() - it.freeMemory() }
        val bitmap = MessageImages(session(), memory).load(source.file, source.sha256, 800, 400, true, null)
        assertTrue(bitmap.width <= 800 && bitmap.height <= 400)
        assertTrue(memory.usedBytes <= 800L * 400 * 4)
        assertTrue(memory.usedBytes <= memory.messageLimit)
        val after = Runtime.getRuntime().let { it.totalMemory() - it.freeMemory() }
        assertTrue("decoding never needed the full image", after - before < 20 * mb)
    }

    @Test
    fun anImageOverFourThousandPixelsASideOrEightMegapixelsIsNeverDecoded() {
        fun refusal(w: Int, h: Int, name: String): SkipReason? = try {
            val source = Rig.image(app, w, h, name = name)
            MessageImages(session(), ImageMemory(256 * mb, false)).load(source.file, source.sha256, 100, 100, true, null)
            null
        } catch (e: Refused) {
            e.reason
        }
        assertEquals("one more row than 8 megapixels", SkipReason.IMAGE_TOO_LARGE, refusal(4000, 2001, "area"))
        assertEquals("a side over 4,096", SkipReason.IMAGE_TOO_LARGE, refusal(4097, 16, "wide"))
        assertEquals(SkipReason.IMAGE_TOO_LARGE, refusal(16, 4097, "tall"))
        assertEquals("the widest allowed", null, refusal(4096, 16, "edge"))
        assertTrue(ImageDecoder.tooLarge(4097, 1))
        assertTrue(ImageDecoder.tooLarge(3000, 3000))
        assertFalse(ImageDecoder.tooLarge(4096, 1953))
        assertFalse(ImageDecoder.tooLarge(2828, 2828))
    }

    @Test
    fun aMessageThatWouldTakeTooMuchMemoryGetsSmallerImagesOrIsNotShown() {
        // A phone with little memory: 4.8 MB for all messages' images
        val memory = ImageMemory(48 * mb, lowMemoryPhone = true)
        assertEquals(48 * mb / 10, memory.totalLimit)
        assertTrue(memory.messageLimit <= memory.totalLimit)
        // A phone with plenty takes the same image at its full shown size
        val roomy = ImageMemory(512 * mb, lowMemoryPhone = false)
        val source = Rig.image(app, 2000, 2000)
        assertEquals(1500, MessageImages(session("iam_roomy"), roomy).load(source.file, source.sha256, 1500, 1500, true, null).width)

        val s = session()
        val images = MessageImages(s, memory)
        // For 1500 x 1500 the decoder would hold the whole file (16 MB) to give 9 MB: with one more step of pixels
        // skipped it holds, and gives, 1000 x 1000 (4 MB)
        val first = images.load(source.file, source.sha256, 1500, 1500, true, null)
        assertEquals(1000, first.width)
        // Beside it there is room for 1 MB: the next one comes in at a third of the size it is drawn at
        val other = Rig.image(app, 2000, 1999, name = "other")
        val second = images.load(other.file, other.sha256, 1500, 1500, true, null)
        assertEquals(500, second.width)
        assertTrue(memory.usedBytes <= memory.totalLimit)
        // And when even a quarter of the size doesn't fit, the message isn't shown
        val third = Rig.image(app, 2000, 1998, name = "third")
        try {
            images.load(third.file, third.sha256, 2000, 2000, true, null)
            fail("should not fit")
        } catch (e: Refused) {
            assertEquals(SkipReason.MEMORY_LOW, e.reason)
        }
        assertTrue(memory.usedBytes <= memory.totalLimit)
        assertTrue("never more than the limit, even for a moment", memory.usedBytes <= 48 * mb / 10)
    }

    @Test
    fun theSameImageAtTheSameSizeIsHeldOnceAndFreedWhenItsLastUserIsDone() {
        val source = Rig.image(app, 400, 400)
        val memory = ImageMemory(256 * mb, false)
        val a = session("iam_a")
        val b = session("iam_b")
        val first = MessageImages(a, memory).load(source.file, source.sha256, 200, 200, true, null)
        val second = MessageImages(b, memory).load(source.file, source.sha256, 200, 200, true, null)
        assertSame(first, second)
        assertEquals(1, memory.count)
        assertEquals(200L * 200 * 4, memory.usedBytes)
        a.close()
        idle()
        assertEquals("still in use by the other message", 1, memory.count)
        assertFalse(first.isRecycled)
        b.close()
        idle()
        assertEquals(0, memory.count)
        assertEquals(0L, memory.usedBytes)
        await(what = "the bitmap to be recycled") { first.isRecycled }
    }

    @Test
    fun whenMemoryIsTightNewImagesComeInAtHalfSize() {
        val source = Rig.image(app, 800, 800)
        val memory = ImageMemory(256 * mb, false)
        memory.tightUntil = System.currentTimeMillis() + 60_000
        val bitmap = MessageImages(session(), memory).load(source.file, source.sha256, 400, 400, true, null)
        assertEquals(200, bitmap.width)
    }

    @Test
    fun whatTheDecoderHoldsWhileItWorksIsWhatIsCounted() {
        // The decoder skips pixels in whole steps only while both halved sides still cover the picture, and scales
        // the rest after it has decoded all of it. A 2828 x 2828 file drawn 1440 wide isn't sampled at all: the
        // decoder holds 32 MB to give 8 MB. One step more, and it holds what it gives
        assertEquals(1, ImageDecoder.sample(2828, 2828, 1440, 1440))
        assertEquals(2828L * 2828 * 4, ImageDecoder.working(2828, 2828, 1))
        assertEquals(1414L * 1414 * 4, ImageDecoder.working(2828, 2828, 2))
        assertEquals(4, ImageDecoder.sample(1600, 1600, 400, 400))
        assertEquals(400L * 400 * 4, ImageDecoder.working(1600, 1600, 4))

        // 1500 x 1500 drawn 800 wide: half its sides (750) is under 800, so the decoder holds all of it (9 MB)
        val source = Rig.image(app, 1500, 1500)
        // A phone with room for that: decoded, and scaled to the size it is drawn at
        val roomy = ImageMemory(256 * mb, lowMemoryPhone = false)
        assertEquals(800, MessageImages(session(), roomy).load(source.file, source.sha256, 800, 800, true, null).width)
        // A phone with 8 MB a message: the 9 MB don't fit, though the picture they give (2.5 MB) would. One more
        // step is skipped: it comes in at 750 x 750 and is drawn a little larger. Nothing fails
        val tight = ImageMemory(256 * mb, lowMemoryPhone = true)
        assertEquals(8 * mb, tight.messageLimit)
        val s = session("iam_b")
        val small = MessageImages(s, tight).load(source.file, source.sha256, 800, 800, true, null)
        assertEquals(750, small.width)
        assertEquals(750, small.height)
        assertTrue(s.alive)
        assertTrue("what is held is no more than what was counted: ${tight.usedBytes}", tight.usedBytes <= 750L * 750 * 4)
    }

    @Test
    fun anImageIsNeverDecodedUnderAQuarterOfTheSizeItIsDrawnAt() {
        // The largest image a message may have, drawn at its full size, on a phone with 4.8 MB a message: the
        // decoder holds 2 MB for a quarter of the size, and it comes in at that
        val source = Rig.image(app, 4000, 2000)
        val roomier = ImageMemory(48 * mb, lowMemoryPhone = true)
        assertEquals(1000, MessageImages(session("iam_b"), roomier).load(source.file, source.sha256, 4000, 2000, true, null).width)
        // With 4 MB of the message's memory taken, the 2 MB don't fit. An eighth of the size would (0.5 MB), and
        // isn't used: the message isn't shown
        val memory = ImageMemory(48 * mb, lowMemoryPhone = true)
        val images = MessageImages(session(), memory)
        assertNotNull(images.adopt("taken", Bitmap.createBitmap(1000, 1000, Bitmap.Config.ARGB_8888)))
        try {
            images.load(source.file, source.sha256, 4000, 2000, true, null)
            fail("should not fit")
        } catch (e: Refused) {
            assertEquals(SkipReason.MEMORY_LOW, e.reason)
        }
        assertEquals(1000L * 1000 * 4, memory.usedBytes)
    }

    @Test
    fun runningOutOfMemoryWhileDecodingGivesEverythingBackInsteadOfCrashing() {
        val source = Rig.image(app, 800, 800)
        val memory = ImageMemory(256 * mb, false)
        // Another message is on the screen with its picture
        val shown = session("iam_shown")
        MessageImages(shown, memory).load(source.file, source.sha256, 400, 400, true, null)
        assertEquals(1, memory.count)
        // A decode that is within every limit runs out of memory all the same: the app's memory is used up
        var tries = 0
        Guard.faults = FaultHook { site ->
            if (site == GuardSite.DECODE) {
                tries++
                throw OutOfMemoryError()
            }
        }
        val s = session()
        val other = Rig.image(app, 800, 799, name = "other")
        try {
            MessageImages(s, memory).load(other.file, other.sha256, 400, 400, true, null)
            fail("should not decode")
        } catch (e: Refused) {
            // Nothing escapes: the message isn't shown
            assertEquals(SkipReason.MEMORY_LOW, e.reason)
        }
        Guard.faults = null
        // Nothing more is asked of a memory that is used up: it isn't tried again smaller
        assertEquals(1, tries)
        // Every message comes down, the one on the screen too, and what they held is given back
        assertFalse(s.alive)
        assertFalse(shown.alive)
        assertEquals(SkipReason.MEMORY_LOW, shown.failure)
        idle()
        assertEquals(0, memory.count)
        assertEquals(0L, memory.usedBytes)
        assertFalse("it wasn't the module that broke", Safety.tripped)
    }

    @Test
    fun aFileThatIsNotAnImageIsRefused() {
        val file = File(app.cacheDir, "broken.bin").also { it.writeBytes(ByteArray(5000) { 7 }) }
        val s = session()
        val result = Guard.run(GuardSite.DECODE, s, null) {
            MessageImages(s, ImageMemory(256 * mb, false)).load(file, "a".repeat(64), 100, 100, true, null)
        }
        assertEquals(null, result)
        assertTrue(s.failed)
    }

    @Test
    fun underMemoryPressureEverythingIsGivenBack() {
        val source = Rig.image(app, 400, 400)
        val memory = ImageMemory(256 * mb, false)
        val bitmap = MessageImages(session(), memory).load(source.file, source.sha256, 200, 200, true, null)
        memory.dropAll()
        assertEquals(0L, memory.usedBytes)
        await { bitmap.isRecycled }
        // A later release of something already dropped is harmless
        memory.release(source.sha256 + ":200x200")
        assertEquals(0L, memory.usedBytes)
    }

    @Test
    fun anImageViewNeverDrawsARecycledBitmapOrIntoADeadSession() {
        val bitmap = Bitmap.createBitmap(50, 50, Bitmap.Config.ARGB_8888)
        val s = session()
        val view = MessageImageView(app)
        view.session = s
        view.setImageBitmap(bitmap)
        view.measure(View.MeasureSpec.makeMeasureSpec(50, View.MeasureSpec.EXACTLY), View.MeasureSpec.makeMeasureSpec(50, View.MeasureSpec.EXACTLY))
        view.layout(0, 0, 50, 50)
        val canvas = Canvas(Bitmap.createBitmap(50, 50, Bitmap.Config.ARGB_8888))
        view.draw(canvas)
        bitmap.recycle()
        // Drawing a recycled bitmap would throw inside the platform: the view doesn't try
        view.draw(canvas)
        assertTrue(s.alive)
        s.close()
        idle()
        view.draw(canvas)
    }
}
