package com.clikgate.messages.internal.runtime

import android.content.Context
import android.graphics.Bitmap
import com.clikgate.messages.internal.image.ImageMemory
import com.clikgate.messages.internal.image.MessageImages
import com.clikgate.messages.internal.layout.BlockKind
import com.clikgate.messages.internal.layout.FramePlan
import com.clikgate.messages.internal.layout.LayoutEngine
import com.clikgate.messages.internal.layout.MessagePlan
import com.clikgate.messages.internal.layout.MountContext
import com.clikgate.messages.internal.layout.RenderInput
import com.clikgate.messages.internal.safety.Deadline
import com.clikgate.messages.internal.safety.Guard
import com.clikgate.messages.internal.safety.GuardSite
import com.clikgate.messages.internal.safety.MainBudget
import com.clikgate.messages.internal.safety.MessageRef
import com.clikgate.messages.internal.safety.MessageSession
import com.clikgate.messages.internal.safety.Refused
import com.clikgate.messages.internal.safety.SkipReason
import com.clikgate.messages.internal.view.MessageSurfaceView
import com.clikgate.messages.internal.view.Mounter

/** What [PreviewRenderer.render] made: the planned message and one built frame per slide, or why it was skipped. */
internal class PreviewResult(
    @JvmField val plan: MessagePlan?,
    @JvmField val frames: List<Pair<FramePlan, MessageSurfaceView>>,
    /** The reason the SDK would report in `inapp_render_skipped`; null when the message was drawn. */
    @JvmField val skipped: SkipReason?,
    @JvmField val session: MessageSession,
)

/**
 * Draws a message in one call, on the calling thread, with exactly the code a phone runs: the same parser, action
 * check, layout engine, image decoding, components and views. There is no screen, window, timer or network in it,
 * so it runs wherever views can be built without a phone: the golden screenshot tests that run in the release
 * pipeline (so every platform draws the same layout the same way), and the tests of the components.
 */
internal object PreviewRenderer {
    fun render(
        context: Context,
        input: RenderInput,
        engine: LayoutEngine,
        mounter: Mounter,
        memory: ImageMemory,
        actions: ActionPerformer? = null,
    ): PreviewResult {
        // Nothing waits for a frame here: a slow first call must not end the message. Only for this call: the
        // limit is back for whatever the process draws next
        val enforced = MainBudget.enforce
        MainBudget.enforce = false
        try {
            return draw(context, input, engine, mounter, memory, actions)
        } finally {
            MainBudget.enforce = enforced
        }
    }

    private fun draw(
        context: Context,
        input: RenderInput,
        engine: LayoutEngine,
        mounter: Mounter,
        memory: ImageMemory,
        actions: ActionPerformer?,
    ): PreviewResult {
        val session = MessageSession(MessageRef(PREVIEW_ID, 1, preview = true))
        val plan = Guard.run(GuardSite.PLAN, session, null) { engine.plan(input, Deadline(PLAN_MS)) }
        if (plan == null) return PreviewResult(null, emptyList(), session.failure ?: SkipReason.INTERNAL_ERROR, session)
        val bitmaps = HashMap<String, Bitmap>()
        val decoded = Guard.runDo(GuardSite.DECODE, session) {
            val images = MessageImages(session, memory)
            for (frame in plan.frames) {
                for (placed in frame.blocks) {
                    val block = placed.block
                    val asset = block.assetId
                    if (block.kind == BlockKind.IMAGE && asset != null) {
                        val source = input.images[asset] ?: throw Refused(SkipReason.ASSET_MISSING)
                        bitmaps[block.id] = images.load(source.file, source.sha256, placed.widthPx, placed.heightPx, block.cover, null)
                    }
                    val fill = placed.style.backgroundImage
                    if (fill != null) {
                        val source = input.images[fill] ?: throw Refused(SkipReason.ASSET_MISSING)
                        bitmaps[block.id + MessagePipeline.BACKGROUND] =
                            images.load(source.file, source.sha256, placed.widthPx, placed.heightPx, true, null)
                    }
                    engine.components.of(block.kind)?.prepare(placed, frame)?.let { (name, picture) ->
                        images.adopt(block.id + name, picture)?.let { bitmaps[block.id + name] = it }
                    }
                }
            }
        }
        if (!decoded) return PreviewResult(plan, emptyList(), session.failure ?: SkipReason.IMAGE_DECODE_FAILED, session)
        val frames = ArrayList<Pair<FramePlan, MessageSurfaceView>>()
        for (frame in plan.frames) {
            val ctx = MountContext(session, frame, input.env, input.texts, bitmaps) { action, block ->
                actions?.perform(action, ActionSource(session, frame, block, context))
            }
            val surface = mounter.mountNow(context, frame, ctx)
                ?: return PreviewResult(plan, emptyList(), session.failure ?: SkipReason.RENDER_FAILED, session)
            frames.add(frame to surface)
        }
        return PreviewResult(plan, frames, null, session)
    }

    private const val PREVIEW_ID = "iam_00000000000000000000000000"
    private const val PLAN_MS = 60_000L
}
