package com.clikgate.messages.internal.runtime

import android.graphics.Bitmap
import android.graphics.Canvas
import android.view.View
import android.view.ViewGroup
import com.clikgate.messages.ClikgatePlaceView
import com.clikgate.messages.internal.carousel.CarouselView
import com.clikgate.messages.internal.host.OverlayFrameView
import com.clikgate.messages.internal.layout.BlockKind
import com.clikgate.messages.internal.layout.FramePlan
import com.clikgate.messages.internal.layout.MountContext
import com.clikgate.messages.internal.safety.Guard
import com.clikgate.messages.internal.safety.GuardSite
import com.clikgate.messages.internal.story.StoryFrameView
import com.clikgate.messages.internal.view.MessageSurfaceView

/**
 * What a phone paired with the dashboard can report back about a message it is showing ("Preview on my phone"): a
 * picture of the message alone, and three checks of how it came out on this phone.
 */
internal class MessagePicture(
    /**
     * Only the message: its own views on a clear background. Never the screen around or under it. Whoever takes
     * the picture recycles it when done.
     */
    @JvmField val bitmap: Bitmap,
    /** The message has the room it was designed for: its place holds all of it; a pop-up needs no scrolling. */
    @JvmField val fits: Boolean,
    /** No text was shortened to fit, and no text reaches outside the message. */
    @JvmField val textNotCutOff: Boolean,
    /** Every picture of the message is on the phone and drawn, and no carousel slide was left out for its picture. */
    @JvmField val imagesLoaded: Boolean,
    /** The message was drawn in its dark colours. */
    @JvmField val dark: Boolean,
    /** What the message's text sizes were multiplied by (the phone's text size, as far as the organisation allows). */
    @JvmField val textScale: Float,
)

/**
 * Takes [MessagePicture]s. Only on a phone that is paired with the dashboard as a preview phone, in a test build
 * or in the app from the store: on any other phone there is never a picture. Nothing here touches the network or
 * the disk; what is done with a picture is up to whoever asked for it.
 */
internal object MessagePictures {
    /** A picture is scaled down to at most this many pixels, and at most [MAX_SIDE] on a side. */
    const val MAX_PIXELS = 4_000_000
    const val MAX_SIDE = 4096

    /** Main thread, while a picture is drawn: texts that hold a value the app filled in are covered. */
    @JvmField
    var veiled = false

    /** The person previewing chose to see the values of this phone in its own pictures. Off unless they did. */
    @Volatile
    @JvmField
    var showLocalValues = false

    /**
     * Draws the message [view] shows and checks it. [view] is what [DisplayListener.onShown] or
     * [DisplayListener.onRedrawn] handed over for the showing: a place's content, or a pop-up's frame.
     *
     * Null when there is no picture to take now: the phone isn't paired with the dashboard, the message has gone
     * or is on its way out, it is shown out of its place, its place is still opening (ask again a moment later),
     * or there is no memory for a picture.
     *
     * Main thread. The message is drawn in software here, which can take longer than a frame on a slow phone; that
     * time is not held against the message.
     */
    fun take(view: View): MessagePicture? = Guard.main(GuardSite.CALLBACK, null, null) {
        Guard.untimed()
        taken(view)
    }

    private fun taken(view: View): MessagePicture? {
        // Never on a phone that isn't a preview phone, whatever asks
        val gate = MessagesRuntime.gate
        if (!gate.isActive || !gate.isPaired) return null
        if (!view.isAttachedToWindow || !view.isLaidOut) return null
        val frame = view as? OverlayFrameView
        if (frame != null && frame.isLeaving) return null
        // A message shown out of its place (in a sheet) isn't in the room it was designed for: its picture and its
        // checks are taken where it belongs
        if (frame != null && frame.outOfPlace) return null
        val place = view.parent as? ClikgatePlaceView
        // A story: the part that is up, alone
        val story = view as? StoryFrameView
        if (story != null) return story.part?.let { part(story, it) }
        // A place that is still opening is lower than its message for a moment: that isn't the message not fitting
        if (frame == null && place?.settled != true) return null
        val frames = ArrayList<FramePlan>()
        val contexts = ArrayList<MountContext?>()
        collect(view, frames, contexts)
        if (frames.isEmpty() || !alive(contexts)) return null
        val box = frame?.messageBounds()
        val w = box?.width() ?: view.width
        val h = box?.height() ?: view.height
        if (w <= 0 || h <= 0) return null
        val scale = minOf(1f, MAX_SIDE.toFloat() / maxOf(w, h), Math.sqrt(MAX_PIXELS.toDouble() / (w.toLong() * h)).toFloat())
        val bitmap = try {
            Bitmap.createBitmap(maxOf(1, (w * scale).toInt()), maxOf(1, (h * scale).toInt()), Bitmap.Config.ARGB_8888)
        } catch (_: Throwable) {
            // No memory to spare for a picture: the message stays as it is
            return null
        }
        try {
            // What the app itself filled in stays on this phone: covered, unless the person previewing asked to see it
            veiled = !showLocalValues
            val canvas = Canvas(bitmap)
            canvas.scale(scale, scale)
            if (frame != null && box != null) {
                // The frame's own views only, without the dimmed layer that covers the app's screen
                canvas.translate(-box.left.toFloat(), -box.top.toFloat())
                frame.drawMessage(canvas)
            } else {
                view.draw(canvas)
            }
        } catch (t: Throwable) {
            bitmap.recycle()
            throw t
        } finally {
            veiled = false
        }
        // A message that ended while it was drawn (one of its views failed) has no picture
        if (!alive(contexts)) {
            bitmap.recycle()
            return null
        }
        var text = true
        var images = true
        for ((i, plan) in frames.withIndex()) {
            if (plan.slidesWaiting) images = false
            val pictures = contexts[i]?.bitmaps
            for (p in plan.blocks) {
                // The layout never shortens text (its box grows instead), so what cuts it is a box that reaches
                // outside the message
                if (p.text != null && (p.text.truncated || outside(p.left, p.top, p.right, p.bottom, plan))) text = false
                if (p.block.kind == BlockKind.IMAGE && pictures?.get(p.block.id)?.isRecycled != false) images = false
                if (p.style.backgroundImage != null && pictures?.get(p.block.id + MessagePipeline.BACKGROUND)?.isRecycled != false) images = false
            }
        }
        val first = contexts.firstOrNull { it != null }
        return MessagePicture(
            bitmap, fits(view, place), text, images,
            first?.env?.dark == true, first?.env?.textScale(frames[0].mode)?.toFloat() ?: 1f,
        )
    }

    /** The part [surface] that [story] shows: drawn alone, with its checks. */
    private fun part(story: StoryFrameView, surface: MessageSurfaceView): MessagePicture? {
        if (!surface.isLaidOut || surface.width <= 0 || surface.height <= 0 || surface.ctx?.session?.alive == false) return null
        val plan = surface.frame
        val w = surface.width
        val h = surface.height
        val scale = minOf(1f, MAX_SIDE.toFloat() / maxOf(w, h), Math.sqrt(MAX_PIXELS.toDouble() / (w.toLong() * h)).toFloat())
        val bitmap = try {
            Bitmap.createBitmap(maxOf(1, (w * scale).toInt()), maxOf(1, (h * scale).toInt()), Bitmap.Config.ARGB_8888)
        } catch (_: Throwable) {
            return null
        }
        try {
            veiled = !showLocalValues
            val canvas = Canvas(bitmap)
            canvas.scale(scale, scale)
            surface.draw(canvas)
        } catch (t: Throwable) {
            bitmap.recycle()
            throw t
        } finally {
            veiled = false
        }
        var text = true
        var images = true
        val pictures = surface.ctx?.bitmaps
        for (p in plan.blocks) {
            if (p.text != null && (p.text.truncated || outside(p.left, p.top, p.right, p.bottom, plan))) text = false
            if (p.block.kind == BlockKind.IMAGE && pictures?.get(p.block.id)?.isRecycled != false) images = false
            if (p.style.backgroundImage != null && pictures?.get(p.block.id + MessagePipeline.BACKGROUND)?.isRecycled != false) images = false
        }
        val env = surface.ctx?.env
        return MessagePicture(bitmap, story.fits, text, images, env?.dark == true, env?.textScale(plan.mode)?.toFloat() ?: 1f)
    }

    /** True while a message of [contexts] is still up (a rotating place goes on while one of its messages is). */
    private fun alive(contexts: List<MountContext?>): Boolean = contexts.any { it == null || it.session.alive }

    /** A box of [plan] that reaches outside its frame by more than the rounding of a pixel. */
    private fun outside(left: Int, top: Int, right: Int, bottom: Int, plan: FramePlan): Boolean =
        left < -1 || top < -1 || right > plan.widthPx + 1 || bottom > plan.heightPx + 1

    /** The planned frames [view] shows (every slide of a carousel, built or not) and what each was built with. */
    private fun collect(view: View, frames: ArrayList<FramePlan>, contexts: ArrayList<MountContext?>) {
        when (view) {
            is MessageSurfaceView -> {
                frames.add(view.frame)
                contexts.add(view.ctx)
            }
            is CarouselView -> for (i in 0 until view.count) {
                val slide = view.slideAt(i) ?: continue
                frames.add(slide.frame)
                contexts.add(slide.ctx)
            }
            is ViewGroup -> for (i in 0 until view.childCount) collect(view.getChildAt(i), frames, contexts)
        }
    }

    private fun fits(view: View, place: ClikgatePlaceView?): Boolean {
        if (view is OverlayFrameView) return view.fits
        // In a place: the place gives the message its whole width and height
        if (place == null) return false
        return view.width <= place.width - place.paddingLeft - place.paddingRight &&
            view.height <= place.height - place.paddingTop - place.paddingBottom
    }
}
