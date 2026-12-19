package com.clikgate.messages.internal.runtime

import android.graphics.Bitmap
import com.clikgate.messages.internal.gate.ActivationGate
import com.clikgate.messages.internal.image.ImageMemory
import com.clikgate.messages.internal.image.MessageImages
import com.clikgate.messages.internal.layout.BlockKind
import com.clikgate.messages.internal.layout.FramePlan
import com.clikgate.messages.internal.layout.LayoutEngine
import com.clikgate.messages.internal.layout.MessagePlan
import com.clikgate.messages.internal.layout.RenderInput
import com.clikgate.messages.internal.safety.CrashSentinel
import com.clikgate.messages.internal.safety.Deadline
import com.clikgate.messages.internal.safety.Guard
import com.clikgate.messages.internal.safety.GuardSite
import com.clikgate.messages.internal.safety.MessageRef
import com.clikgate.messages.internal.safety.MessageSession
import com.clikgate.messages.internal.safety.MessageThreads
import com.clikgate.messages.internal.safety.Refused
import com.clikgate.messages.internal.safety.Releasable
import com.clikgate.messages.internal.safety.Safety
import com.clikgate.messages.internal.safety.SkipReason

/** A message ready to be built on the main thread: planned, its images decoded, nothing left to wait for. */
internal class Prepared(
    @JvmField val session: MessageSession,
    @JvmField val input: RenderInput,
    @JvmField val plan: MessagePlan,
    /** Decoded images by block id (and "<block id>$bg" for image fills), and what blocks had made ahead. */
    @JvmField val bitmaps: Map<String, Bitmap>,
)

/**
 * Everything that happens to a message before the main thread sees it, on a work thread and within a time limit:
 * the layout is read and checked, every action is checked, the frame is planned, every image is decoded at the
 * size it will be shown (within the memory limits), and the message is noted as "being drawn" for the crash
 * sentinel. Only then is the result handed to the main thread, which just builds views.
 *
 * If any step fails or runs out of time, the session ends with the reason and the main thread is never called.
 */
internal class MessagePipeline(
    private val engine: LayoutEngine,
    private val memory: ImageMemory,
    private val gate: ActivationGate?,
) {
    /**
     * Prepares [input] for [session]; [then] runs on the main thread, inside the guard, only while the session is
     * still alive. A plan with no frames means "nothing to show now" (a carousel whose slides are all hidden).
     */
    fun prepare(session: MessageSession, input: RenderInput, then: (Prepared) -> Unit) {
        if (!Safety.mayShow(session.ref)) {
            if (Safety.tripped) Safety.note(session.ref, SkipReason.CIRCUIT_OPEN)
            return session.close()
        }
        // Off, or paused by the organisation: nothing is prepared, whoever asked
        if (gate != null && !gate.mayShow) return session.close()
        // The one moment the app is asked for its own values: now, as the message is about to be drawn
        val local = input.local ?: return ready(session, input, then)
        Guard.runDo(GuardSite.CALLBACK, session) {
            LocalValues.fill(input, local, { session.close() }) { filled -> if (session.alive) ready(session, filled, then) }
        }
    }

    /**
     * Plans every one of [inputs] without decoding a picture, off the main thread, and runs [then] on the main
     * thread when all of them can be drawn as things are: read, their actions checked, their pictures on the
     * phone. If one can't, [session] ends with its reason and [then] never runs. For what is shown in several
     * steps (a story's parts), so that it only starts when all of it can be shown.
     */
    fun vet(session: MessageSession, inputs: List<RenderInput>, then: () -> Unit) {
        if (!Safety.mayShow(session.ref) || (gate != null && !gate.mayShow)) return session.close()
        MessageThreads.background(GuardSite.PLAN, session, PREPARE_TIMEOUT_MS, work@{
            if (gate?.notBlocked(session.ref) == false) throw Refused(SkipReason.PREVIOUS_CRASH)
            for (input in inputs) engine.plan(input, Deadline(Deadline.PLAN_MS))
            inputs
        }) { then() }
    }

    private fun ready(session: MessageSession, input: RenderInput, then: (Prepared) -> Unit) {
        MessageThreads.background(GuardSite.PLAN, session, PREPARE_TIMEOUT_MS, work@{
            if (gate?.notBlocked(session.ref) == false) throw Refused(SkipReason.PREVIOUS_CRASH)
            val plan = engine.plan(input, Deadline(Deadline.PLAN_MS))
            // A block whose tap may not be opened is shown without it, and said
            for (frame in plan.frames) for ((id, reason) in frame.untappable) Safety.note(session.ref, reason, TAP + id)
            val bitmaps = HashMap<String, Bitmap>()
            if (plan.frames.isEmpty()) return@work Prepared(session, input, plan, bitmaps)
            val images = MessageImages(session, memory)
            for (frame in plan.frames) {
                pictures(frame, input, images, bitmaps)
                // L88: the other states of the frame's block are ready before it is shown, each with its own pictures
                frame.states?.values?.forEach { other ->
                    if (other !== frame) other.pictures = HashMap<String, Bitmap>().also { pictures(other, input, images, it) }
                }
            }
            arm(session)
            Prepared(session, input, plan, bitmaps)
        }, then)
    }

    /** Decodes the pictures of [frame] at the size they are shown, and makes what its blocks need made ahead. */
    private fun pictures(frame: FramePlan, input: RenderInput, images: MessageImages, bitmaps: HashMap<String, Bitmap>) {
        for (placed in frame.blocks) {
            val block = placed.block
            val asset = block.assetId
            if (block.kind == BlockKind.IMAGE && asset != null) {
                val source = input.images[asset] ?: throw Refused(SkipReason.ASSET_MISSING)
                bitmaps[block.id] = images.load(
                    source.file, source.sha256, placed.widthPx, placed.heightPx, block.cover, Deadline(Deadline.DECODE_MS),
                )
            }
            val fill = placed.style.backgroundImage
            if (fill != null) {
                val source = input.images[fill] ?: throw Refused(SkipReason.ASSET_MISSING)
                bitmaps[block.id + BACKGROUND] = images.load(
                    source.file, source.sha256, placed.widthPx, placed.heightPx, true, Deadline(Deadline.DECODE_MS),
                )
            }
            // What else the block's view needs made ahead (the picture of a shadow on older phones)
            engine.components.of(block)?.prepare(placed, frame)?.let { (name, picture) ->
                images.adopt(block.id + name, picture)?.let { bitmaps[block.id + name] = it }
            }
        }
    }

    /**
     * Notes this showing of the message as "being drawn" until it has been on screen for a moment, or has left it.
     * Once for a showing, however often it is prepared.
     */
    private fun arm(session: MessageSession) {
        val sentinel: CrashSentinel = gate?.sentinel ?: return
        if (!session.noted.compareAndSet(false, true)) return
        if (!sentinel.arm(session.ref)) {
            session.noted.set(false)
            throw Refused(SkipReason.INTERNAL_ERROR)
        }
        session.hold(Releasable { rest(session) })
    }

    /**
     * Notes [session] again, off the main thread, and then runs [then] on it: for a showing that was made ahead
     * and set aside ([rest]), now that its views are about to be built.
     */
    fun wake(session: MessageSession, then: () -> Unit) {
        MessageThreads.background(GuardSite.PLAN, session, PREPARE_TIMEOUT_MS, { arm(session) }) { then() }
    }

    /**
     * The message's views are on screen. Once it has stayed there for [CrashSentinel.SETTLE_MS], the note that it
     * is "being drawn" is removed. Main thread.
     */
    fun shown(session: MessageSession) {
        MessageThreads.postMain({ rest(session) }, CrashSentinel.SETTLE_MS)
    }

    /**
     * Removes the note of this showing, off the main thread, if it still stands: a note that stayed would wrongly
     * blame the message next launch. Also for a showing that is ready and set aside, with nothing of it being drawn.
     */
    fun rest(session: MessageSession) {
        val sentinel: CrashSentinel = gate?.sentinel ?: return
        if (!session.noted.compareAndSet(true, false)) return
        val ref = session.ref
        MessageThreads.onWork({ MessageThreads.onState { sentinel.disarm(ref) } }) { sentinel.disarm(ref) }
    }

    companion object {
        /** The longest a message may take to prepare, images included. */
        const val PREPARE_TIMEOUT_MS = 6_000L
        const val BACKGROUND = "\$bg"
        /** Before a block's id, in the detail of a report about its tap. */
        const val TAP = "tap:"
    }
}
