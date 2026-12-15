package com.clikgate.messages.blocks

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.graphics.Paint
import android.graphics.PorterDuff
import android.graphics.PorterDuffColorFilter
import android.os.Bundle
import android.view.HapticFeedbackConstants
import android.view.KeyEvent
import android.view.View
import android.view.accessibility.AccessibilityNodeInfo
import com.clikgate.messages.internal.blocks.BlockView
import com.clikgate.messages.internal.host.Motion
import com.clikgate.messages.internal.layout.BlockKind
import com.clikgate.messages.internal.layout.FramePlan
import com.clikgate.messages.internal.layout.MountContext
import com.clikgate.messages.internal.layout.PlacedBlock
import com.clikgate.messages.internal.layout.TextRules
import com.clikgate.messages.internal.manifest.Messages
import com.clikgate.messages.internal.runtime.MessagesRuntime
import com.clikgate.messages.internal.safety.Guard
import com.clikgate.messages.internal.safety.GuardSite
import com.clikgate.messages.internal.safety.MessageSession
import com.clikgate.messages.internal.safety.MessageThreads
import com.clikgate.messages.internal.safety.Releasable
import com.clikgate.messages.internal.view.MessageSurfaceView
import org.json.JSONArray
import org.json.JSONObject
import java.lang.ref.WeakReference
import java.util.WeakHashMap

/**
 * A message's block while it is on screen: what a tap or a key does to it (L95, L98), what a screen reader hears
 * (L99), and the change from one of its states to the next, which swaps the views of the block's own boxes for
 * those of the next state's plan. Nothing is measured or laid out here: every state was planned before the message
 * was shown (L88). Main thread.
 */
internal class Stage(@JvmField val live: Live, @JvmField val session: MessageSession) : Releasable, View.OnLayoutChangeListener {
    @JvmField var surface: MessageSurfaceView? = null
    private var ctx: MountContext? = null

    /** The frame whose views were last put right ([fix]). */
    private var fixed: FramePlan? = null

    /** A reveal is being animated: nothing takes a tap, and the buttons that waited still wait (L96). */
    @JvmField var busy = false

    /** The "code copied" event of this showing has been sent. */
    private var copied = false

    /** A story's time is held for the question. */
    private var held = false
    private var uncopy: Runnable? = null

    override fun release() {
        surface = null
        ctx = null
        live.shown--
        // L95: closed before the final Submit, the next showing starts again. (Not at once: a message drawn again
        // for a turned screen carries on.) A reveal stays revealed, except in a preview, which is tried again
        val preview = session.ref.preview
        MessageThreads.postMain({
            if (live.shown <= 0 && (preview || live.state != Piece.REVEALED)) {
                live.state = null
                live.chosen.fill(0)
                live.typed.fill(null)
                live.skipped.fill(false)
            }
        }, FORGET_MS)
    }

    override fun onLayoutChange(v: View, l: Int, t: Int, r: Int, b: Int, l0: Int, t0: Int, r0: Int, b0: Int) {
        Guard.mainDo(GuardSite.VIEW_LAYOUT, session) {
            val parent = v.parent as? MessageSurfaceView
            if (parent != null && (parent !== surface || parent.frame !== fixed)) fix(parent)
        }
    }

    /** The boxes of [frame] from the block [id] to the last one inside it. */
    private fun inside(frame: FramePlan, id: String): List<PlacedBlock> {
        val out = ArrayList<PlacedBlock>()
        var depth = -1
        for (b in frame.blocks) {
            if (depth >= 0 && b.depth <= depth) break
            if (depth < 0 && b.block.id == id) depth = b.depth
            if (depth >= 0) out.add(b)
        }
        return out
    }

    /** Puts the views of the frame on show right: who answers for whom, what a screen reader is told, what waits. */
    fun fix(surface: MessageSurfaceView) {
        this.surface = surface
        val ctx = surface.ctx ?: return
        this.ctx = ctx
        val frame = surface.frame
        fixed = frame
        // A cover, an option and a code are one thing to tap and to read, with everything inside them (L86, L99)
        val owners = HashMap<String, String>()
        surface.owners(frame)?.let { owners.putAll(it) }
        var top: PlacedBlock? = null
        for (b in frame.blocks) {
            if (top != null && b.depth <= top.depth) top = null
            val p = b.block.extra as? Piece
            if (top == null && p != null && (p.tap || p.of == null && (p.type == Piece.CODE || b.payload == Piece.CLOSED))) top = b
            if (top != null) owners[b.block.id] = top.block.id
            // L99: a question is named by its words, with its step and what it asks for
            if (p != null && p.type == Piece.QUESTION && b.payload is Int) {
                val at = b.payload as Int
                val ask = p.asks[at]
                val words = surface.context.getString(R.string.clikgate_blocks_words).split('|')
                val said = StringBuilder()
                if (p.asks.size > 1) said.append(words[0].replaceFirst("#", (at + 1).toString()).replace("#", p.asks.size.toString())).append(", ")
                said.append(ctx.texts[ask.textId].orEmpty())
                if (ask.required) said.append(", ").append(words[1])
                if (ask.kind == 1 && ask.most < ask.options.size) said.append(", ").append(words[2].replace("#", ask.most.toString()))
                surface.viewOf(b.block.id + "\$text")?.contentDescription = said
            }
        }
        surface.owner = owners
        for (i in 0 until surface.childCount) {
            val child = surface.getChildAt(i)
            val id = child.tag as? String ?: continue
            owners[id]?.let { if (it != id) child.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO }
        }
        refresh(false)
    }

    /** L94, L95: draws what is chosen, and dims what can't be used now ([fade]: over 200 ms, L96). */
    fun refresh(fade: Boolean) {
        val surface = surface ?: return
        val dimmed = surface.frame.dimmed
        for (i in 0 until surface.childCount) {
            val child = surface.getChildAt(i)
            val placed = (child.layoutParams as MessageSurfaceView.Box).block
            val id = child.tag as? String ?: continue
            val p = placed.block.extra as? Piece
            var dim = id in dimmed || busy && placed.block.kind == BlockKind.BUTTON
            var stop = child.isClickable
            val ask = p?.ask
            if (p != null && ask != null) {
                val bits = live.chosen[p.at]
                val on = bits shr p.n and 1 == 1
                when (p.type) {
                    "button" -> if (p.n == -1) dim = !live.has(ask, p.at)
                    "option" -> {
                        // L95: with the most chosen, the others wait; L98: a single choice is one stop
                        dim = ask.kind == 1 && !on && Integer.bitCount(bits) >= ask.most
                        if (ask.kind == 0) stop = if (bits == 0) p.n == 0 else on
                        val tint = p.chosen!!.color
                        surface.viewOf("$id\$label")?.let { label ->
                            if (on && tint != placed.style.color) {
                                label.setLayerType(View.LAYER_TYPE_HARDWARE, Paint().also { it.colorFilter = PorterDuffColorFilter(tint, PorterDuff.Mode.SRC_IN) })
                            } else if (label.layerType != View.LAYER_TYPE_NONE) {
                                label.setLayerType(View.LAYER_TYPE_NONE, null)
                            }
                        }
                    }
                    "star", "face" -> stop = p.n + 1 == maxOf(bits, 1)
                }
            }
            if (child.isClickable) {
                child.isEnabled = !dim
                child.isFocusable = stop && !dim
            }
            val alpha = placed.opacity * if (dim) DIMMED else 1f
            if (fade && child.alpha != alpha) child.animate().alpha(alpha).setDuration(FADE_MS) else child.alpha = alpha
            child.invalidate()
        }
    }

    /** L95: a story's part waits from the first touch of its question. */
    fun hold() {
        if (held) return
        held = true
        ctx?.onHold?.invoke(true)
    }

    fun tap(view: View, placed: PlacedBlock, piece: Piece) {
        if (busy || !session.alive) return
        val ask = piece.ask
        if (ask == null) {
            if (piece.type == Piece.CODE) copy(view, placed, piece) else reveal(view, placed, piece)
            return
        }
        hold()
        val i = piece.at
        val bits = live.chosen[i]
        when (piece.type) {
            "option" -> {
                val bit = 1 shl piece.n
                if (ask.kind == 0) {
                    live.chosen[i] = bit
                } else if (bits and bit != 0 || Integer.bitCount(bits) < ask.most) {
                    live.chosen[i] = bits xor bit
                }
            }
            "button" -> {
                move(piece, ask)
                return
            }
            else -> live.chosen[i] = piece.n + 1
        }
        refresh(false)
    }

    /** L95: Next, Skip and Submit. */
    private fun move(piece: Piece, ask: Ask) {
        val i = piece.at
        val skip = piece.n == -2
        if (skip) {
            live.chosen[i] = 0
            live.typed[i] = null
        } else if (!live.has(ask, i)) {
            return
        }
        live.skipped[i] = skip
        val block = piece.of ?: return
        val asks = (block.extra as Piece).asks
        val surface = surface ?: return
        val last = i == asks.size - 1
        val next = if (last) Piece.THANKS else "question_" + (i + 2)
        val frame = surface.frame.states?.get(next) ?: return
        if (last) {
            // One event a question, in order, and only now: nothing leaves the phone before the final Submit
            val answers = ArrayList<JSONObject>()
            for ((k, a) in asks.withIndex()) {
                val f = JSONObject().put("question_id", a.id)
                val chosen = live.chosen[k]
                when {
                    live.skipped[k] || !live.has(a, k) -> f.put("skipped", true)
                    a.kind == 2 -> f.put("rating", chosen)
                    a.kind == 3 -> f.put("text", live.typed[k]!!.trim())
                    else -> f.put("option_ids", JSONArray().also { ids -> a.options.forEachIndexed { n, o -> if (chosen shr n and 1 == 1) ids.put(o.id) } })
                }
                answers.add(f)
            }
            val ref = session.ref
            MessageThreads.onState {
                for (f in answers) Messages.events.add("inapp_question_answered", ref, f)
                // Asked once: by the grant that brought the message, else by the message. A preview leaves no trace
                if (!ref.preview) {
                    Messages.ledger.saw(AddOn.ANSWERED_KEY + ref.counted)
                    Messages.saveLedger()
                }
            }
        }
        live.state = next
        val views = swap(surface, frame, block.id) ?: return
        // L97: the block's content fades from one step to the next
        Show(this, surface, views.first, views.second, inside(frame, block.id)[0], Show.STEP, false).start()
        if (last) ctx?.onHold?.invoke(false)
        // L98: to the new question's words, or to the thank-you
        views.second.firstOrNull { it.importantForAccessibility != View.IMPORTANT_FOR_ACCESSIBILITY_NO }
            ?.performAccessibilityAction(AccessibilityNodeInfo.ACTION_ACCESSIBILITY_FOCUS, null)
    }

    /**
     * L88: the views of the block [id] and of everything inside it leave, and those of [next] (the same frame in
     * another state) take their place among the frame's views. Gives both, or null when the message ended.
     */
    private fun swap(surface: MessageSurfaceView, next: FramePlan, id: String): Pair<List<View>, List<View>>? {
        val ctx = ctx ?: return null
        val gone = inside(surface.frame, id).mapTo(HashSet()) { it.block.id }
        val old = ArrayList<View>()
        var at = surface.childCount
        for (i in surface.childCount - 1 downTo 0) {
            val child = surface.getChildAt(i)
            if (child.tag !in gone) continue
            old.add(0, child)
            surface.removeViewAt(i)
            at = i
        }
        val bitmaps = HashMap(ctx.bitmaps)
        next.pictures?.let { bitmaps.putAll(it) }
        val now = MountContext(session, next, ctx.env, ctx.texts, bitmaps, ctx.onAction)
        now.onCountdownEnd = ctx.onCountdownEnd
        now.onHold = ctx.onHold
        surface.frame = next
        surface.ctx = now
        this.ctx = now
        fixed = next
        val new = ArrayList<View>()
        for (b in inside(next, id)) {
            val before = surface.childCount
            if (!MessagesRuntime.mounter.add(surface.context, surface, b, now, at)) return null
            if (surface.childCount > before) new.add(surface.getChildAt(at++))
        }
        fix(surface)
        return Pair(old, new)
    }

    /** L95, L96: the cover was tapped. */
    private fun reveal(view: View, placed: PlacedBlock, piece: Piece) {
        val surface = surface ?: return
        val next = surface.frame.states?.get(Piece.REVEALED) ?: return
        live.state = Piece.REVEALED
        val ref = session.ref
        // Stored at the tap, and told once: a message revealed before opens revealed, with no second event
        MessageThreads.onState {
            val key = AddOn.REVEALED_KEY + ref.messageId
            if (ref.preview || !Messages.ledger.seen(key)) {
                if (!ref.preview) {
                    Messages.ledger.saw(key)
                    Messages.saveLedger()
                }
                Messages.events.add("inapp_reveal", ref, null)
            }
        }
        busy = true
        val views = swap(surface, next, placed.block.id) ?: return
        for (v in views.second) v.visibility = View.INVISIBLE
        // L97: with animations removed, one fade
        val moving = Motion.animationsOn(surface.context)
        val show = Show(this, surface, views.first, views.second, placed, if (moving) piece.animation else Show.FADE, moving && piece.confetti)
        if (piece.haptic) {
            MessageThreads.postMain({
                Guard.mainDo(GuardSite.TIMER, session) {
                    if (session.alive) view.rootView.performHapticFeedback(if (android.os.Build.VERSION.SDK_INT >= 23) HapticFeedbackConstants.CONTEXT_CLICK else HapticFeedbackConstants.VIRTUAL_KEY)
                }
            }, show.appears)
        }
        show.start()
    }

    /** L96: the reveal's animation has ended: the reward is there, and what waited can be used. */
    fun revealed(new: List<View>) {
        val ctx = ctx ?: return
        for (v in new) v.visibility = View.VISIBLE
        busy = false
        refresh(true)
        // L98, L99: the reward is announced once, and focus goes to it
        val said = ArrayList<String>()
        for (v in new) (v as? BlockView)?.placed?.block?.textId?.let { id -> ctx.texts[id]?.let { said.add(it) } }
        surface?.announceForAccessibility(said.joinToString(", "))
        new.firstOrNull { it.importantForAccessibility != View.IMPORTANT_FOR_ACCESSIBILITY_NO }
            ?.performAccessibilityAction(AccessibilityNodeInfo.ACTION_ACCESSIBILITY_FOCUS, null)
    }

    /** L95: the code was tapped: its words are copied, and its control says so for two seconds. */
    private fun copy(view: View, placed: PlacedBlock, piece: Piece) {
        val ctx = ctx ?: return
        val surface = surface ?: return
        val words = StringBuilder()
        for (c in TextRules.clean(ctx.texts[placed.block.textId].orEmpty())) if (!TextRules.isDirectionMark(c.code)) words.append(c)
        (view.context.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager)?.setPrimaryClip(ClipData.newPlainText("", words))
        if (!copied) {
            copied = true
            val ref = session.ref
            val fields = JSONObject().put("block_id", placed.block.id)
            MessageThreads.onState { Messages.events.add("inapp_code_copied", ref, fields) }
        }
        val id = placed.block.id + "\$copy"
        val word = inside(surface.frame, id).firstOrNull() ?: return
        val other = (word.block.extra as Piece).other
        label(surface, word, other)
        surface.announceForAccessibility(ctx.texts[piece.copiedId])
        uncopy?.let { MessageThreads.cancelMain(it) }
        val back = Runnable { Guard.mainDo(GuardSite.TIMER, session) { this.surface?.let { if (it.frame === fixed && session.alive) label(it, word, word.payload) } } }
        uncopy = back
        MessageThreads.postMain(back, COPIED_MS)
    }

    /** Draws the copy control [word] with [payload] as its word. */
    private fun label(surface: MessageSurfaceView, word: PlacedBlock, payload: Any?) {
        val ctx = ctx ?: return
        val at = (0 until surface.childCount).firstOrNull { surface.getChildAt(it).tag == word.block.id } ?: return
        surface.removeViewAt(at)
        val shown = PlacedBlock(
            word.block, word.style, word.x, word.y, word.w, word.h, word.z, word.depth, word.opacity, payload, word.text,
            word.left, word.top, word.right, word.bottom,
        )
        surface.addBlock(BlockView(surface.context, shown, ctx).also { it.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO }, shown, at)
    }

    /** L98: a key on a part of a question. */
    fun key(view: View, piece: Piece, code: Int, event: KeyEvent): Boolean {
        val ask = piece.ask ?: return false
        if (event.action != KeyEvent.ACTION_DOWN || busy || piece.type == "button") return false
        val surface = surface ?: return false
        hold()
        val i = piece.at
        val q = piece.of!!.id
        if (code == KeyEvent.KEYCODE_ENTER || code == KeyEvent.KEYCODE_NUMPAD_ENTER) {
            // Enter does what Submit or Next does, when it doesn't wait
            surface.viewOf("$q\$submit")?.let { if (it.isEnabled) it.performClick() }
            return true
        }
        val rtl = ctx?.env?.rtl == true
        val across = when (code) {
            KeyEvent.KEYCODE_DPAD_LEFT -> if (rtl) 1 else -1
            KeyEvent.KEYCODE_DPAD_RIGHT -> if (rtl) -1 else 1
            else -> 0
        }
        val bits = live.chosen[i]
        if (piece.type == "option") {
            if (code == KeyEvent.KEYCODE_SPACE) {
                view.performClick()
                return true
            }
            val step = if (code == KeyEvent.KEYCODE_DPAD_UP) -1 else if (code == KeyEvent.KEYCODE_DPAD_DOWN) 1 else across
            if (ask.kind != 0 || step == 0) return false
            // A radio group: the arrows move the choice
            val n = (piece.n + step).coerceIn(0, ask.options.size - 1)
            if (n == piece.n) return false
            live.chosen[i] = 1 shl n
            refresh(false)
            surface.viewOf("$q\$o\$${ask.options[n].id}")?.requestFocus()
            return true
        }
        // A rating: a slider from 1 to 5
        val value = when {
            across != 0 -> bits + across
            code == KeyEvent.KEYCODE_MOVE_HOME -> 1
            code == KeyEvent.KEYCODE_MOVE_END -> 5
            code in KeyEvent.KEYCODE_1..KeyEvent.KEYCODE_5 -> code - KeyEvent.KEYCODE_0
            else -> return false
        }
        rate(i, q, value)
        return true
    }

    fun rate(i: Int, question: String, value: Int) {
        val v = value.coerceIn(1, 5)
        live.chosen[i] = v
        refresh(false)
        surface?.viewOf("$question\$r\$$v")?.requestFocus()
    }

    /** L99: what a screen reader is told about an option or a rating. */
    private class Said(private val stage: Stage, private val piece: Piece, private val name: String?) : View.AccessibilityDelegate() {
        override fun onInitializeAccessibilityNodeInfo(host: View, info: AccessibilityNodeInfo) {
            super.onInitializeAccessibilityNodeInfo(host, info)
            Guard.mainDo(GuardSite.VIEW_ACCESSIBILITY, stage.session) {
                val ask = piece.ask!!
                val bits = stage.live.chosen[piece.at]
                if (piece.type == "option") {
                    info.className = if (ask.kind == 0) "android.widget.RadioButton" else "android.widget.CheckBox"
                    info.isCheckable = true
                    info.isChecked = bits shr piece.n and 1 == 1
                } else {
                    info.className = "android.widget.SeekBar"
                    info.rangeInfo = AccessibilityNodeInfo.RangeInfo.obtain(AccessibilityNodeInfo.RangeInfo.RANGE_TYPE_INT, 1f, 5f, bits.toFloat())
                    val context = host.context
                    val value = when {
                        bits == 0 -> null
                        ask.faces -> context.getString(R.string.clikgate_blocks_words).split('|').getOrNull(bits + 3)
                        else -> context.getString(com.clikgate.messages.R.string.clikgate_msg_goal_progress, bits.toString(), "5")
                    }
                    info.contentDescription = if (value == null) name else "$name, $value"
                    info.addAction(AccessibilityNodeInfo.ACTION_SCROLL_FORWARD)
                    info.addAction(AccessibilityNodeInfo.ACTION_SCROLL_BACKWARD)
                }
            }
        }

        override fun performAccessibilityAction(host: View, action: Int, args: Bundle?): Boolean = Guard.main(GuardSite.VIEW_ACCESSIBILITY, stage.session, false) { step(action) } || super.performAccessibilityAction(host, action, args)

        private fun step(action: Int): Boolean {
            val by = if (action == AccessibilityNodeInfo.ACTION_SCROLL_FORWARD) 1 else if (action == AccessibilityNodeInfo.ACTION_SCROLL_BACKWARD) -1 else 0
            if (by == 0 || piece.type != "rating" || stage.busy) return false
            stage.hold()
            stage.rate(piece.at, piece.of!!.id, stage.live.chosen[piece.at] + by)
            return true
        }
    }

    companion object {
        /** L94: what waits is drawn at this share of its opacity. */
        const val DIMMED = 0.4f

        /** L96, L97: the buttons that waited, and a question's steps. */
        const val FADE_MS = 200L

        /** L95: how long a code's control reads "Copied". */
        const val COPIED_MS = 2000L
        private const val FORGET_MS = 1500L

        private val stages = WeakHashMap<FramePlan, WeakReference<Stage>>()

        /** The stage of the message [ctx] draws: one for a showing, whichever state its frame is in. */
        private fun of(ctx: MountContext): Stage {
            val frame = ctx.frame
            stages[frame]?.get()?.let { if (it.session === ctx.session) return it }
            val live = AddOn.byFrame[frame] ?: Live()
            val stage = Stage(live, ctx.session)
            val ref = WeakReference(stage)
            for (f in frame.states?.values ?: listOf(frame)) stages[f] = ref
            live.shown++
            ctx.session.hold(stage)
            return stage
        }

        /** The view of one of the add-on's boxes. */
        fun view(context: Context, placed: PlacedBlock, ctx: MountContext, piece: Piece): View? {
            val stage = of(ctx)
            val type = piece.type
            val block = placed.block
            val id = block.id
            if (type == "field") return AnswerField(context, placed, ctx, stage, piece)
            val v = BlockView(context, placed, ctx)
            var read = false
            if (type == "mark" || type == "star" || type == "face" || type == "option") {
                val unit = ctx.frame.pxPerUnit.toFloat()
                v.painter = { canvas, _ -> Marks.draw(canvas, v, placed, piece, stage.live, unit) }
            }
            val top = piece.of == null
            if (top && type != Piece.CODE) v.addOnLayoutChangeListener(stage)
            val cover = top && placed.payload == Piece.CLOSED
            val ask = piece.ask
            if (piece.tap || (cover || type == Piece.CODE) && ctx.frame.hitAreas.any { it.id == id }) {
                v.setOnClickListener { stage.tap(v, placed, piece) }
                // L86, L97: dims while a finger is on it, with what it holds
                v.onPress = { down -> stage.surface?.pressed(id, down) }
                v.setOnKeyListener { _, code, event -> Guard.main(GuardSite.VIEW_STATE, ctx.session, false) { stage.key(v, piece, code, event) } }
                v.isFocusable = true
                read = ask == null || type == "option" || type == "button"
                v.contentDescription = when {
                    // L99: the cover by its label, else by what it says
                    cover -> ctx.texts[block.labelId]?.trim()?.ifEmpty { null }
                        ?: stage.inside(ctx.frame, id).mapNotNull { ctx.texts[it.block.textId]?.trim()?.ifEmpty { null } }.joinToString(", ")
                    type == Piece.CODE -> ctx.texts[block.textId].orEmpty() + ", " + ctx.texts[piece.copyId].orEmpty()
                    type == "option" && ask != null -> {
                        val option = ask.options[piece.n]
                        ctx.texts[option.textId].orEmpty() + (ctx.texts[option.altId]?.let { ", $it" } ?: "") + ", " +
                            context.getString(com.clikgate.messages.R.string.clikgate_msg_goal_progress, (piece.n + 1).toString(), ask.options.size.toString())
                    }
                    else -> ctx.texts[block.textId]
                }
            }
            if (ask != null && (type == "option" || type == "rating")) {
                read = true
                v.setAccessibilityDelegate(Said(stage, piece, ctx.texts[ask.textId]))
            }
            v.importantForAccessibility = if (read) View.IMPORTANT_FOR_ACCESSIBILITY_YES else View.IMPORTANT_FOR_ACCESSIBILITY_NO
            return v
        }
    }
}
