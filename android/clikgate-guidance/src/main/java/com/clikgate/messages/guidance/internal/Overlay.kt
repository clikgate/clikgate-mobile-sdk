package com.clikgate.messages.guidance.internal

import android.app.Activity
import android.content.Context
import android.content.res.Configuration
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Path
import android.graphics.Rect
import android.graphics.RectF
import android.graphics.drawable.GradientDrawable
import android.os.Build
import android.text.TextUtils
import android.util.TypedValue
import android.view.Gravity
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.view.ViewTreeObserver
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.TextView
import com.clikgate.messages.guidance.R
import com.clikgate.messages.internal.actions.ActionLauncher
import com.clikgate.messages.internal.actions.TapListener
import com.clikgate.messages.internal.gate.SafeAction
import com.clikgate.messages.internal.layout.FramePlan
import com.clikgate.messages.internal.layout.MessageFormat
import com.clikgate.messages.internal.layout.MountContext
import com.clikgate.messages.internal.layout.PlacedBlock
import com.clikgate.messages.internal.layout.RenderEnvironment
import com.clikgate.messages.internal.layout.RenderInput
import com.clikgate.messages.internal.manifest.Languages
import com.clikgate.messages.internal.manifest.Messages
import com.clikgate.messages.internal.runtime.ActionSource
import com.clikgate.messages.internal.runtime.MessagesRuntime
import com.clikgate.messages.internal.safety.MessageRef
import com.clikgate.messages.internal.safety.MessageSession
import com.clikgate.messages.internal.safety.MessageThreads
import org.json.JSONObject

/**
 * One guidance message on screen: a tooltip, a spotlight or a tour of coach marks. Its content is drawn by Clikgate
 * Engage's own renderer (the same layout rules, theme, light and dark, text size and screen reader as an in-app
 * message); around it the add-on draws the bubble, the arrow to the element, the dimmed screen of a spotlight and the
 * tour's controls. The system back button always closes it, a spotlight and a tour always have a close control,
 * nothing moves (no animation), and the screen reader is taken to its words first.
 */
internal class Overlay private constructor(@JvmField val activity: Activity, private val item: Item) {
    private val density = activity.resources.displayMetrics.density
    private val content = item.entry.content
    private val dismiss = content.optJSONObject("dismiss")
    private val tour = item.format == "coach_marks"
    private val spotlight = item.format == "spotlight"
    private var index = 0
    private var session: MessageSession? = null
    private var view: Screen? = null
    private var ended = false
    private var back: Any? = null
    /** The session whose content is on screen now (a step that is still being prepared isn't). */
    private var placed: MessageSession? = null
    private var viewed = false
    /** The app's own content while a spotlight is up: hidden from screen readers, as the dim hides it from taps. */
    private var hidden: View? = null
    private var hiddenWas = View.IMPORTANT_FOR_ACCESSIBILITY_AUTO
    private var watching: ViewTreeObserver? = null
    private val moved = ViewTreeObserver.OnGlobalLayoutListener { follow() }
    private val scrolled = ViewTreeObserver.OnScrollChangedListener { follow() }
    private val language: String
    private val words: JSONObject?

    init {
        val translations = item.message.optJSONObject("translations") ?: JSONObject()
        val chosen = Languages.choose(
            Languages.appLanguage(activity) ?: "en", translations.keys().asSequence().toList(),
            item.message.optString("default_language").takeIf { it.isNotEmpty() }, null, false, true,
        )?.first ?: ""
        language = chosen
        words = translations.optJSONObject(chosen)
    }

    /** The words of the chosen language, with the five placeholders filled from their signed fallbacks. */
    private fun texts(): Map<String, String> {
        val w = words ?: return emptyMap()
        val fallbacks = JSONObject()
        item.message.optJSONObject("placeholder_fallbacks")?.let { all ->
            for (name in all.keys()) (all.optJSONObject(name)?.opt(language) as? String)?.let { fallbacks.put(name, it) }
        }
        val out = HashMap<String, String>()
        for (key in w.keys()) (w.opt(key) as? String)?.let { out[key] = Languages.fill(it, emptyMap(), fallbacks) }
        return out
    }

    private fun dark(): Boolean = (activity.resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK) == Configuration.UI_MODE_NIGHT_YES

    private fun dp(v: Int): Int = (v * density + 0.5f).toInt()

    /** Prepares step [at] pointing at [anchor], and puts it up once it is drawn. False when it couldn't start. */
    private fun render(at: Int, anchor: Rect): Boolean {
        val step = item.steps.getOrNull(at) ?: return false
        val root = activity.window?.decorView ?: return false
        val width = minOf(root.width - dp(32), dp(320)).coerceAtLeast(dp(160))
        val images = Guide.images(item) ?: return false
        val env = RenderEnvironment(
            width, density, RenderEnvironment.textScale(activity, 1.3f), RenderEnvironment.matchTextScale(activity),
            Languages.rtl(language), dark(), System.currentTimeMillis(), emptySet(),
        )
        val input = RenderInput(MessageFormat.DIALOG, step.content, texts(), images, item.entry.policy, env)
        val s = MessageSession(item.ref)
        // Clikgate Engage ends a session it couldn't prepare (a refused layout, its time limit, its safety switch)
        // without calling back: the guide goes with it, and the message isn't tried again this session
        s.onHide = Runnable {
            if (session === s && !ended) {
                if (s.failed) Guide.failed(item)
                end(null)
            }
        }
        session = s
        index = at
        // And should it never answer at all, the guide doesn't wait for ever
        MessageThreads.postMain({ if (session === s && placed !== s && !ended) end(null) }, PREPARE_MS)
        MessagesRuntime.pipeline.prepare(s, input) { prepared ->
            val frame = prepared.plan.frames.firstOrNull()
            if (frame == null || ended) {
                end(null)
            } else {
                val ctx = MountContext(s, frame, env, input.texts, prepared.bitmaps) { action, block -> tapped(action, block, frame, step) }
                MessagesRuntime.mounter.mount(activity, frame, ctx) { surface -> put(surface, frame, step, anchor) }
            }
        }
        return true
    }

    /** The step's content is drawn: up it goes, around [anchor]. Main thread. */
    private fun put(surface: View, frame: FramePlan, step: Step, anchor: Rect) {
        if (ended || activity.isFinishing) return end(null)
        val decor = activity.window?.decorView as? ViewGroup ?: return end(null)
        val old = view
        val screen = Screen(activity, anchor, step, frame.background.takeIf { Color.alpha(it) > 0 } ?: if (dark()) 0xFF2B2B2B.toInt() else Color.WHITE)
        // The close control has a row of its own above the content, so it never covers the message's words
        if (spotlight || tour || dismiss?.optBoolean("close_button", true) != false) screen.addClose { end("close_button") }
        screen.bubble.addView(surface, LinearLayout.LayoutParams(frame.widthPx, frame.heightPx))
        if (tour) screen.bubble.addView(controls(screen.ink))
        old?.let { decor.removeView(it) }
        decor.addView(screen, ViewGroup.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        view = screen
        placed = session
        listenBack(true)
        watch(decor)
        if (spotlight && hidden == null) {
            activity.findViewById<View>(android.R.id.content)?.let { c ->
                hidden = c
                hiddenWas = c.importantForAccessibility
                c.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
            }
        }
        // The screen reader goes to the words first
        screen.post {
            try {
                screen.requestFocus()
                screen.bubble.sendAccessibilityEvent(AccessibilityEvent.TYPE_VIEW_FOCUSED)
                screen.bubble.performAccessibilityAction(AccessibilityNodeInfo.ACTION_ACCESSIBILITY_FOCUS, null)
            } catch (_: Throwable) {
            }
        }
        val shown = session
        val ref = item.ref
        if (tour) MessageThreads.onState { Messages.events.add("inapp_slide_view", ref, JSONObject().put("slide_id", step.id)) }
        if (index == 0 && !viewed) {
            // A view, once for the whole guide: on screen for a second (a person reached, counted as an in-app
            // message is). Going back to the first step of a tour isn't another one
            MessageThreads.postMain({
                if (!ended && session === shown && !viewed) {
                    viewed = true
                    MessageThreads.onState {
                        Messages.events.add("inapp_view", ref, JSONObject().put("language", language))
                        if (!item.preview) {
                            Messages.ledger.view(ref.counted, System.currentTimeMillis())
                            Messages.ledger.markShown(ref.counted)
                            Messages.ledger.overlays++
                            Messages.saveLedger()
                        }
                    }
                }
            }, 1_000L)
        }
        val auto = content.optInt("auto_dismiss_seconds", 0)
        if (item.format == "tooltip" && auto in 3..30) MessageThreads.postMain({ if (session === shown) end("auto") }, auto * 1000L)
    }

    /**
     * "1 of 3" and Skip on one row, Back and Next (or Done) on the next: each label on one line, cut with "…" when it
     * doesn't fit, at the text size the content has, so large text and longer words still leave every control there.
     */
    private fun controls(ink: Int): View {
        val c = content.optJSONObject("controls") ?: JSONObject()
        val box = LinearLayout(activity)
        box.orientation = LinearLayout.VERTICAL
        box.setPadding(dp(8), 0, dp(8), dp(4))
        fun row(): LinearLayout = LinearLayout(activity).also {
            it.orientation = LinearLayout.HORIZONTAL
            it.gravity = Gravity.CENTER_VERTICAL
            box.addView(it, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        }
        fun share(): LinearLayout.LayoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)
        val count = item.steps.size
        fun label(key: String, fallback: Int): String = (words?.opt(c.optString(key)) as? String)?.takeIf { it.isNotEmpty() } ?: activity.getString(fallback)
        val first = row()
        if (c.optBoolean("counter", true)) {
            first.addView(text(activity.getString(R.string.clikgate_guidance_step_of, index + 1, count), ink, null), share())
        } else {
            first.addView(View(activity), LinearLayout.LayoutParams(0, 1, 1f))
        }
        if (index < count - 1) first.addView(text(label("skip", R.string.clikgate_guidance_skip), ink) { end("skip") }, share())
        val second = row()
        if (index > 0) second.addView(text(label("back", R.string.clikgate_guidance_back), ink) { move(index - 1) }, share())
        else second.addView(View(activity), LinearLayout.LayoutParams(0, 1, 1f))
        if (index < count - 1) second.addView(text(label("next", R.string.clikgate_guidance_next), ink) { move(index + 1) }, share())
        else second.addView(text(label("done", R.string.clikgate_guidance_done), ink) { end("done") }, share())
        return box
    }

    private fun text(words: String, ink: Int, click: (() -> Unit)?): TextView {
        val t = TextView(activity)
        t.text = words
        t.setTextColor(ink)
        t.gravity = Gravity.CENTER
        t.minHeight = dp(48)
        t.setPadding(dp(12), 0, dp(12), 0)
        t.maxLines = 1
        t.ellipsize = TextUtils.TruncateAt.END
        // The same growth with the phone's text size as the content (Clikgate Engage's cap), not the phone's alone
        t.setTextSize(TypedValue.COMPLEX_UNIT_PX, 14f * density * RenderEnvironment.textScale(activity, 1.3f).toFloat())
        if (click != null) {
            t.minWidth = dp(48)
            t.isFocusable = true
            t.setOnClickListener {
                try {
                    click()
                } catch (_: Throwable) {
                    end(null)
                }
            }
        }
        return t
    }

    /** The tour goes to step [to]; an element that isn't on screen ends it there, and says so. */
    private fun move(to: Int) {
        val step = item.steps.getOrNull(to) ?: return end("done")
        val root = activity.window?.decorView ?: return end(null)
        val rect = Anchors.find(step.anchor, root)
        if (rect == null) {
            Guide.notFound(item, step)
            return end(null)
        }
        val old = session
        session = null
        old?.close()
        if (!render(to, rect)) end(null)
    }

    /** Keeps an eye on the screen's layout and scrolling while the guide is up, so it moves with its element. */
    private fun watch(decor: View) {
        if (watching != null) return
        try {
            val o = decor.viewTreeObserver
            o.addOnGlobalLayoutListener(moved)
            o.addOnScrollChangedListener(scrolled)
            watching = o
        } catch (_: Throwable) {
        }
    }

    private fun unwatch() {
        val o = watching ?: return
        watching = null
        try {
            if (o.isAlive) {
                o.removeOnGlobalLayoutListener(moved)
                o.removeOnScrollChangedListener(scrolled)
            }
        } catch (_: Throwable) {
        }
    }

    /**
     * The screen moved (a list loaded, a banner came, the screen turned, it scrolled): the guide follows its element.
     * When the element is gone, or the keyboard came up, the guide closes: it never points at where something was.
     */
    private fun follow() {
        if (ended) return
        val screen = view ?: return
        val root = activity.window?.decorView ?: return end(null)
        val rect = Anchors.find(screen.step.anchor, root)
        if (rect == null || Guide.keyboard(activity)) return end(null)
        screen.moveTo(rect)
    }

    private fun tapped(action: SafeAction, block: PlacedBlock?, frame: FramePlan, step: Step) {
        val s = session ?: return
        if (action.kind == SafeAction.Kind.CLOSE) return end("close_button")
        // Clikgate Engage carries the action out and reports the tap, as for any in-app message
        val launcher = ActionLauncher(Taps)
        val closes = try {
            launcher.perform(action, ActionSource(s, frame, block, activity, step.id))
        } catch (_: Throwable) {
            true
        }
        if (closes || action.kind != SafeAction.Kind.CUSTOM) end(null)
    }

    /** Takes it down; [reason] (one of [REASONS]) is reported as the person's dismissal; null: not theirs, not reported. */
    fun end(reason: String?) {
        if (ended) return
        ended = true
        listenBack(false)
        unwatch()
        hidden?.let { it.importantForAccessibility = hiddenWas }
        hidden = null
        session?.close()
        // It was up: it doesn't come back this session, however it went
        view?.let { v ->
            (v.parent as? ViewGroup)?.removeView(v)
            Guide.closed(item)
        }
        view = null
        if (Guide.showing === this) Guide.showing = null
        val fields = dismissal(reason, if (tour) item.steps.getOrNull(index)?.id else null)
        if (fields != null) {
            val ref = item.ref
            MessageThreads.onState { Messages.events.add("inapp_dismiss", ref, fields) }
        }
    }


    /** Android 13 and later: the back gesture closes it before anything else of the screen hears it. */
    private fun listenBack(on: Boolean) {
        if (Build.VERSION.SDK_INT < 33) return
        try {
            val d = activity.onBackInvokedDispatcher
            if (on && back == null) {
                val cb = android.window.OnBackInvokedCallback { end("back") }
                d.registerOnBackInvokedCallback(android.window.OnBackInvokedDispatcher.PRIORITY_OVERLAY, cb)
                back = cb
            } else if (!on) {
                (back as? android.window.OnBackInvokedCallback)?.let { d.unregisterOnBackInvokedCallback(it) }
                back = null
            }
        } catch (_: Throwable) {
        }
    }

    /** What covers the window while it is up: the bubble, its arrow, and for a spotlight the dimmed screen. */
    private inner class Screen(context: Context, private var anchor: Rect, val step: Step, private val fill: Int) : FrameLayout(context) {
        private val placement = step.placement
        val bubble = LinearLayout(context)
        private val paint = Paint(Paint.ANTI_ALIAS_FLAG)
        private val arrow = Path()
        private var close: TextView? = null
        private val outside = dismiss?.optBoolean("tap_outside", true) != false

        /** Text on the bubble: black or white, whichever reads better on its colour. */
        val ink: Int = ink(fill)

        init {
            setWillNotDraw(false)
            isFocusable = true
            isFocusableInTouchMode = true
            bubble.orientation = LinearLayout.VERTICAL
            bubble.background = GradientDrawable().also {
                it.setColor(fill)
                it.cornerRadius = dp(12).toFloat()
            }
            bubble.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_YES
            if (Build.VERSION.SDK_INT >= 21) bubble.elevation = dp(6).toFloat()
            addView(bubble, LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT))
            // The dim of a spotlight isn't something to read or tap
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
        }

        /** The close control, in a row of its own at the top of the bubble (at its end side). */
        fun addClose(onClose: () -> Unit) {
            val t = text("\u00D7", ink) { onClose() }
            t.setTextSize(TypedValue.COMPLEX_UNIT_SP, 22f)
            t.contentDescription = context.getString(R.string.clikgate_guidance_close)
            close = t
            val row = LinearLayout(context)
            row.gravity = Gravity.END
            row.addView(t, LinearLayout.LayoutParams(dp(48), dp(48)))
            bubble.addView(row, 0, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        }

        /** Points at [rect] from now on, when it isn't where the element was. */
        fun moveTo(rect: Rect) {
            if (rect == anchor) return
            anchor = Rect(rect)
            requestLayout()
            invalidate()
        }

        override fun onLayout(changed: Boolean, left: Int, top: Int, right: Int, bottom: Int) {
            try {
                place(right - left, bottom - top)
            } catch (_: Throwable) {
                post { end(null) }
            }
        }

        private fun place(w: Int, h: Int) {
            val bw = bubble.measuredWidth
            val bh = bubble.measuredHeight
            val gap = dp(10)
            val margin = dp(12)
            val roomBelow = h - anchor.bottom - gap - margin
            val roomAbove = anchor.top - gap - margin
            val side = placement == "start" || placement == "end"
            val rtl = layoutDirection == View.LAYOUT_DIRECTION_RTL
            val toRight = (placement == "end") != rtl
            var x: Int
            var y: Int
            arrow.reset()
            val a = dp(8).toFloat()
            if (side && (if (toRight) w - anchor.right else anchor.left) - gap - margin >= bw) {
                x = if (toRight) anchor.right + gap else anchor.left - gap - bw
                y = (anchor.centerY() - bh / 2).coerceIn(margin, maxOf(margin, h - bh - margin))
                val ax = if (toRight) x.toFloat() else (x + bw).toFloat()
                val dir = if (toRight) -a else a
                arrow.moveTo(ax, anchor.centerY() - a)
                arrow.lineTo(ax + dir, anchor.centerY().toFloat())
                arrow.lineTo(ax, anchor.centerY() + a)
            } else {
                val below = when (placement) {
                    "above" -> roomAbove < bh && roomBelow >= bh
                    "below" -> roomBelow >= bh || roomAbove < bh
                    else -> roomBelow >= bh || roomBelow >= roomAbove
                }
                x = (anchor.centerX() - bw / 2).coerceIn(margin, maxOf(margin, w - bw - margin))
                y = if (below) anchor.bottom + gap else anchor.top - gap - bh
                y = y.coerceIn(margin, maxOf(margin, h - bh - margin))
                val cx = anchor.centerX().toFloat().coerceIn(x + dp(16).toFloat(), (x + bw - dp(16)).toFloat())
                val edge = if (below) y.toFloat() else (y + bh).toFloat()
                val tip = if (below) edge - a else edge + a
                arrow.moveTo(cx - a, edge)
                arrow.lineTo(cx, tip)
                arrow.lineTo(cx + a, edge)
            }
            arrow.close()
            bubble.layout(x, y, x + bw, y + bh)
        }

        override fun onDraw(canvas: Canvas) {
            try {
                if (spotlight) {
                    // The rest of the screen at 60% dim; the element stays lit
                    val hole = Path()
                    hole.fillType = Path.FillType.EVEN_ODD
                    hole.addRect(0f, 0f, width.toFloat(), height.toFloat(), Path.Direction.CW)
                    val pad = dp(6).toFloat()
                    hole.addRoundRect(RectF(anchor.left - pad, anchor.top - pad, anchor.right + pad, anchor.bottom + pad), pad * 2, pad * 2, Path.Direction.CW)
                    paint.color = 0x99000000.toInt()
                    canvas.drawPath(hole, paint)
                }
                paint.color = fill
                canvas.drawPath(arrow, paint)
            } catch (_: Throwable) {
            }
        }

        override fun onTouchEvent(event: MotionEvent): Boolean {
            val x = event.x.toInt()
            val y = event.y.toInt()
            val down = event.actionMasked == MotionEvent.ACTION_DOWN
            // A touch on the bubble that none of its controls took does nothing
            if (bubble.left <= x && x < bubble.right && bubble.top <= y && y < bubble.bottom) return true
            // The element pointed at takes its own taps; the guide goes with the first
            if (anchor.contains(x, y)) {
                if (down) post { end("tap_outside") }
                return false
            }
            if (!spotlight) {
                // A tooltip lets the screen go on working: the touch goes through, and closes it when allowed
                if (down && outside) post { end("tap_outside") }
                return false
            }
            // A spotlight's dim takes every other touch, and a tap on it closes it only when allowed
            if (event.actionMasked == MotionEvent.ACTION_UP && outside) post { end("tap_outside") }
            return true
        }

        override fun dispatchKeyEvent(event: KeyEvent): Boolean {
            if (event.keyCode == KeyEvent.KEYCODE_BACK || event.keyCode == KeyEvent.KEYCODE_ESCAPE) {
                if (event.action == KeyEvent.ACTION_UP) end("back")
                return true
            }
            return super.dispatchKeyEvent(event)
        }
    }

    /**
     * What Clikgate Engage hears of a tap, as for an in-app message; whether a message may still be up is decided
     * here (its signed time was checked when it went up).
     */
    private object Taps : TapListener by Messages {
        override fun live(ref: MessageRef): Boolean = true
    }

    companion object {
        /** Puts [item] up, pointing at [anchor]; null when it couldn't start. Main thread. */
        fun show(activity: Activity, item: Item, anchor: Rect): Overlay? {
            val o = Overlay(activity, item)
            return if (o.render(0, anchor)) o else null
        }

        /** How the person closed a guide, as reported: the close button, a tap outside, back, Skip, Done, or its own time. */
        val REASONS = setOf("close_button", "tap_outside", "back", "skip", "done", "auto")

        /** What a dismissal reports: the person's [reason] and the tour's step; null when the closing wasn't theirs. */
        fun dismissal(reason: String?, step: String?): JSONObject? =
            if (reason !in REASONS) null else JSONObject().put("reason", reason).also { if (step != null) it.put("slide_id", step) }

        private const val DARK_INK = 0xFF000000.toInt()

        /** How long a step may take to be prepared before the guide gives up. */
        private const val PREPARE_MS = 10_000L

        /** Black or white on [fill], whichever has the higher contrast ratio (WCAG). */
        fun ink(fill: Int): Int {
            val l = luminance(fill)
            return if ((l + 0.05) / (luminance(DARK_INK) + 0.05) >= 1.05 / (l + 0.05)) DARK_INK else Color.WHITE
        }

        /** The relative luminance of [c] (WCAG). */
        fun luminance(c: Int): Double {
            fun ch(v: Int): Double {
                val s = v / 255.0
                return if (s <= 0.03928) s / 12.92 else Math.pow((s + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * ch(Color.red(c)) + 0.7152 * ch(Color.green(c)) + 0.0722 * ch(Color.blue(c))
        }
    }
}
