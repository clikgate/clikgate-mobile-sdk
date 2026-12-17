package com.clikgate.messages.testkit

import android.app.Application
import android.content.Context
import android.graphics.Bitmap
import android.graphics.Color
import android.os.Looper
import android.view.View
import androidx.test.core.app.ApplicationProvider
import com.clikgate.ClikgateRequestContext
import com.clikgate.messages.internal.assets.AssetStore
import com.clikgate.messages.internal.gate.ActionPolicy
import com.clikgate.messages.internal.gate.CoreAccess
import com.clikgate.messages.internal.image.ImageMemory
import com.clikgate.messages.internal.layout.Align
import com.clikgate.messages.internal.layout.Block
import com.clikgate.messages.internal.layout.BlockComponent
import com.clikgate.messages.internal.layout.BlockComponents
import com.clikgate.messages.internal.layout.BlockKind
import com.clikgate.messages.internal.layout.DesignMode
import com.clikgate.messages.internal.layout.Direction
import com.clikgate.messages.internal.layout.ImageSource
import com.clikgate.messages.internal.layout.LayoutEngine
import com.clikgate.messages.internal.layout.MeasureContext
import com.clikgate.messages.internal.layout.Measured
import com.clikgate.messages.internal.layout.MessageFormat
import com.clikgate.messages.internal.layout.MountContext
import com.clikgate.messages.internal.layout.PlacedBlock
import com.clikgate.messages.internal.layout.RenderEnvironment
import com.clikgate.messages.internal.layout.RenderInput
import com.clikgate.messages.internal.layout.ResolvedStyle
import com.clikgate.messages.internal.layout.Space
import com.clikgate.messages.internal.layout.StyleResolver
import com.clikgate.messages.internal.layout.TextInfo
import com.clikgate.messages.internal.runtime.MessagesRuntime
import com.clikgate.messages.internal.runtime.PreviewRenderer
import com.clikgate.messages.internal.safety.Guard
import com.clikgate.messages.internal.safety.MainBudget
import com.clikgate.messages.internal.safety.MessageThreads
import com.clikgate.messages.internal.safety.MsgLog
import com.clikgate.messages.internal.safety.Safety
import com.clikgate.messages.internal.view.MessageImageView
import com.clikgate.messages.internal.view.MessageShapeView
import com.clikgate.messages.internal.view.MessageTextView
import com.clikgate.messages.internal.view.Mounter
import java.io.File
import java.io.FileOutputStream
import java.util.concurrent.atomic.AtomicInteger
import org.json.JSONArray
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.fail
import org.junit.Before
import org.robolectric.Shadows.shadowOf

/** The core SDK as the message module sees it, under the test's control. */
internal class FakeCore(
    @Volatile override var configured: Boolean = true,
    @Volatile var feature: Boolean = false,
    /** Null: the core says no call may be made (opted out, consent, a refused key). */
    @Volatile var sdkKey: String? = "cg_sdk_live_0123456789",
    /**
     * Where the module's calls go. A test that gives no backend of its own gets a closed port of this machine: its
     * calls fail at once, as with no network, and nothing ever leaves the machine.
     */
    @Volatile var apiBaseUrl: String = "http://127.0.0.1:1",
    /** What the Clikgate SDK's calls say its version is (`android/2.1.8`; a wrapper's own version when wrapped). */
    @Volatile var sdkVersion: String = "android/test",
    /** Under a Flutter or React Native package: the native SDK's version, which then travels separately. */
    @Volatile var nativeSdkVersion: String? = null,
) : CoreAccess {
    val contextCalls = AtomicInteger()
    val offReports = AtomicInteger()

    /** A Clikgate SDK so old that a call the add-on makes isn't in it: every call into it fails to link. */
    @Volatile var tooOldToAsk: Boolean = false

    /** What the app gave `identifyUser`: the business's own customer, which the message module never sends. */
    @Volatile var identityToken: String? = null
    @Volatile var customerUserId: String? = null

    override fun featureOn(): Boolean {
        if (tooOldToAsk) throw NoSuchMethodError("isFeatureEnabled")
        return feature
    }

    override fun context(callback: (ClikgateRequestContext?) -> Unit) {
        contextCalls.incrementAndGet()
        if (tooOldToAsk) throw NoSuchMethodError("requestContext")
        val key = sdkKey
        val ctx = if (key == null) null else ClikgateRequestContext(
            "11111111-2222-3333-4444-555555555555", key, "production", apiBaseUrl, identityToken, customerUserId, sdkVersion, nativeSdkVersion,
        )
        // Like the core: the answer comes on the main thread
        MessageThreads.onMain { callback(ctx) }
    }

    override fun reportOff() {
        offReports.incrementAndGet()
        feature = false
    }

    /** What the Clikgate SDK says of the link that brought the person last (its attribution metadata). */
    @Volatile var opened: com.clikgate.messages.internal.gate.OpenedLink? = null
    val linkLooks = AtomicInteger()

    /** A Clikgate SDK that has no call that says which link it was. */
    @Volatile var noLinkCall: Boolean = false

    override fun lastLink(): com.clikgate.messages.internal.gate.OpenedLink? {
        linkLooks.incrementAndGet()
        if (tooOldToAsk || noLinkCall) throw NoSuchMethodError("attributionMetadata")
        return opened
    }
}

/** Common setup: a module nobody has touched, and helpers to wait for work that crosses threads. */
internal abstract class MessageTest {
    protected val app: Application get() = ApplicationProvider.getApplicationContext()

    @Before
    fun cleanModule() {
        resetModule()
        warmUp()
        // The one check a sleeping module makes per launch is off unless a test is about it ([launchCheck])
        MessagesRuntime.gate.asleepCheck = null
    }

    /** The one small check per launch while nothing is published, as an app has it. */
    protected fun launchCheck() {
        MessagesRuntime.gate.asleepCheck = com.clikgate.messages.internal.manifest.Updates::asleepCheck
    }

    /**
     * The first views a test run builds pay for the test runner loading and rewriting every class they touch.
     * That is the runner's cost, not message code holding the main thread, so it is paid once, here, before any
     * test's time limits apply.
     */
    private fun warmUp() {
        if (warmed) return
        warmed = true
        MainBudget.enforce = false
        try {
            val components = TestComponents.all()
            val result = PreviewRenderer.render(
                app, Rig.input(Layouts.card()), LayoutEngine(components, TestStyles), Mounter(components),
                ImageMemory(64L * 1024 * 1024, false),
            )
            for ((_, surface) in result.frames) {
                surface.measure(View.MeasureSpec.UNSPECIFIED, View.MeasureSpec.UNSPECIFIED)
                surface.layout(0, 0, surface.measuredWidth, surface.measuredHeight)
            }
            result.session.close()
        } finally {
            resetModule()
        }
    }

    /**
     * A module nobody has touched, on a phone that never had it: its threads are stopped and its files deleted
     * (also between rounds of a test that starts it many times).
     */
    protected fun resetModule() {
        MessagesRuntime.resetForTests()
        Safety.resetForTests()
        MessageThreads.resetForTests()
        File(app.noBackupFilesDir, "clikgate_messages").deleteRecursively()
        File(app.cacheDir, "clikgate_messages").deleteRecursively()
        Guard.faults = null
        Guard.depth = 0
        MessageThreads.caught = { if (!expectEscapes) escaped.add(it) }
        MainBudget.reset()
        MainBudget.enforce = true
        MsgLog.debug = false
        TestHooks.reset()
    }

    /**
     * Waits until the module has nothing left to do: its threads are idle and the main thread has run what was
     * waiting. For flows whose outcome isn't known in advance (a message may or may not come up).
     */
    protected fun quiesce(timeoutMs: Long = 10_000) {
        val end = System.nanoTime() + timeoutMs * 1_000_000
        var calm = 0
        var looks = 0
        var last = System.nanoTime()
        var longest = 0L
        while (calm < 3) {
            idle()
            calm = if (MessageThreads.quietForTests()) calm + 1 else 0
            val now = System.nanoTime()
            longest = maxOf(longest, now - last)
            last = now
            looks++
            // What was busy, and whether it was this thread that stood still (a machine too busy to run the test)
            if (now > end) fail("the module never came to rest in $looks looks, the longest ${longest / 1_000_000} ms apart" + busy())
            Thread.sleep(1)
            advance(1)
        }
        idle()
    }

    /** What the module's threads are doing right now, for the message of a failure. */
    private fun busy(): String = Thread.getAllStackTraces().filterKeys { it.name.startsWith("clikgate-") }.entries.joinToString("") { (thread, frames) ->
        "\n  ${thread.name} (${thread.state}): " + frames.take(16).joinToString(" < ") { "${it.className.substringAfterLast('.')}.${it.methodName}:${it.lineNumber}" }
    }

    /**
     * What tasks on the main thread threw that nothing but the module's last net caught. The net keeps an app
     * alive; in a test it is a failure, unless the test is about the net ([expectEscapes]).
     */
    private val escaped = java.util.concurrent.CopyOnWriteArrayList<Throwable>()
    protected var expectEscapes = false

    @After
    fun nothingEscaped() {
        MessageThreads.caught = null
        if (escaped.isNotEmpty()) {
            val first = escaped[0]
            fail("a task on the main thread threw and only the last net caught it: $first\n" + first.stackTrace.take(12).joinToString("\n"))
        }
    }

    @After
    fun stopModule() {
        MessagesRuntime.gate.asleepCheck = com.clikgate.messages.internal.manifest.Updates::asleepCheck
        Guard.faults = null
        animations(true)
        MessagesRuntime.resetForTests()
        MessageThreads.resetForTests()
        TestHooks.reset()
    }

    /**
     * The module as an app would have it: the core says [feature] (a message is published or not), the test
     * components and styles are plugged in, and the module is attached.
     */
    protected fun startModule(feature: Boolean = true, sdkKey: String? = "cg_sdk_live_0123456789"): FakeCore {
        val core = FakeCore(feature = feature, sdkKey = sdkKey)
        MessagesRuntime.core = core
        TestComponents.registerAll(MessagesRuntime.components)
        MessagesRuntime.styles = TestStyles
        // An app set up for messages was given its organisation's public keys: without them the module stays off
        MessagesRuntime.signingKeys = TestKeys.PUBLIC
        MessagesRuntime.attach(app)
        if (feature && sdkKey != null) await(what = "the module to wake") { MessagesRuntime.active }
        return core
    }

    /** Turns the phone's animations on or off ("Remove animations"). */
    protected fun animations(on: Boolean) {
        android.animation.ValueAnimator::class.java.getMethod("setDurationScale", Float::class.javaPrimitiveType)
            .invoke(null, if (on) 1f else 0f)
    }

    private companion object {
        @Volatile var warmed = false
    }

    /** Runs what is waiting on the main thread. */
    protected fun idle() = shadowOf(Looper.getMainLooper()).idle()

    /** Lets [ms] of the main thread's time pass (its clock only moves when a test moves it). */
    protected fun advance(ms: Long) = shadowOf(Looper.getMainLooper()).idleFor(java.time.Duration.ofMillis(ms))

    /** Lets the main thread and the module's threads work until [done] holds. Fails after [timeoutMs]. */
    protected fun await(timeoutMs: Long = 10_000, what: String = "condition", done: () -> Boolean) {
        val end = System.nanoTime() + timeoutMs * 1_000_000
        while (true) {
            idle()
            if (done()) return
            if (System.nanoTime() > end) fail("timed out waiting for $what")
            Thread.sleep(2)
            // The main thread's clock keeps pace with the real one while waiting
            advance(2)
        }
    }

    /** Gives background work a moment and runs the main thread, for asserting that something did NOT happen. */
    protected fun settle(ms: Long = 150) {
        val end = System.nanoTime() + ms * 1_000_000
        while (System.nanoTime() < end) {
            idle()
            Thread.sleep(2)
            advance(2)
        }
        idle()
    }
}

// ------------------------------------------------------------------------------------------------ styles

/**
 * A style resolver for tests with the design-frame defaults of "Custom design" (so boxes can be worked out by
 * hand). "Match my app" gets a root padding of 16 and a spacing of 8.
 */
internal object TestStyles : StyleResolver {
    override fun resolve(block: Block, mode: DesignMode, root: Boolean, env: RenderEnvironment): ResolvedStyle {
        val raw = block.style
        val s = ResolvedStyle()
        when (block.kind) {
            BlockKind.HEADING -> { s.fontSize = 22.0; s.fontWeight = 700; s.lineHeight = 1.25; s.color = INK }
            BlockKind.TEXT -> { s.fontSize = 15.0; s.fontWeight = 400; s.lineHeight = 1.4; s.color = INK }
            BlockKind.BADGE -> {
                s.fontSize = 12.0; s.fontWeight = 600; s.lineHeight = 1.25; s.color = INK
                s.background = 0xFFF0F0F0.toInt(); s.pill = true
                s.padTop = 4.0; s.padRight = 8.0; s.padBottom = 4.0; s.padLeft = 8.0
            }
            BlockKind.BUTTON -> {
                s.fontSize = 15.0; s.fontWeight = 600; s.lineHeight = 1.25; s.minHeight = 44.0; s.cornerRadius = 12f
                s.padTop = 12.0; s.padRight = 20.0; s.padBottom = 12.0; s.padLeft = 20.0
                s.background = INK; s.color = Color.WHITE
            }
            BlockKind.COUNTDOWN -> { s.fontSize = 28.0; s.fontWeight = 700; s.lineHeight = 1.2; s.color = INK }
            BlockKind.DIVIDER -> s.background = 0xFFE0E0E0.toInt()
            else -> Unit
        }
        if (mode == DesignMode.MATCH_APP && block.kind == BlockKind.CONTAINER) {
            s.spacing = 8.0
            if (root) { s.padTop = 16.0; s.padRight = 16.0; s.padBottom = 16.0; s.padLeft = 16.0; s.background = Color.WHITE }
        }
        raw.padding?.let { s.padTop = it[0]; s.padRight = it[1]; s.padBottom = it[2]; s.padLeft = it[3] }
        if (!raw.spacing.isNaN()) s.spacing = raw.spacing
        if (!raw.fontSize.isNaN()) s.fontSize = raw.fontSize
        if (raw.fontWeight != 0) s.fontWeight = raw.fontWeight
        if (!raw.lineHeight.isNaN()) s.lineHeight = raw.lineHeight
        if (!raw.letterSpacing.isNaN()) s.letterSpacing = raw.letterSpacing
        if (!raw.cornerRadius.isNaN()) s.cornerRadius = raw.cornerRadius
        if (!raw.opacity.isNaN()) s.opacity = raw.opacity
        if (!raw.width.isNaN()) s.width = raw.width
        if (!raw.height.isNaN()) s.height = raw.height
        s.align = raw.align
        s.textAlign = raw.textAlign
        s.position = raw.position
        raw.color?.let { if (it.token == null) s.color = it.argb }
        raw.background?.let { fill ->
            fill.color?.let { if (it.token == null) s.background = it.argb }
            s.gradientStops = fill.gradientStops
            s.gradientAngle = fill.gradientAngle
            s.backgroundImage = fill.imageAssetId
        }
        raw.shadow?.let { shadow ->
            s.shadowX = shadow.x
            s.shadowY = shadow.y
            s.shadowBlur = shadow.blur
            s.shadowSpread = shadow.spread
            s.shadowColor = shadow.color?.argb ?: 0x40000000
        }
        if (block.kind == BlockKind.ICON) s.iconSize = doubleArrayOf(16.0, 24.0, 32.0)[if (raw.size in 0..2) raw.size else 1]
        return s
    }

    val INK = 0xFF1A1A1A.toInt()
}

// ------------------------------------------------------------------------------------------------ components

/** What tests can make the test components do. */
internal object TestHooks {
    /** A component's createView sleeps this long (to test the time limits on the main thread). */
    @Volatile var slowCreateMs = 0L
    /** Measuring a block sleeps this long (to test the time limit off the main thread). */
    @Volatile var slowMeasureMs = 0L
    /** A leaf block measures as this (NaN, a huge number), to test the engine's own checks. */
    @Volatile var forcedHeight: Double? = null
    val created = AtomicInteger()
    val measuredOnMain = AtomicInteger()

    fun reset() {
        slowCreateMs = 0
        slowMeasureMs = 0
        forcedHeight = null
        created.set(0)
        measuredOnMain.set(0)
    }
}

/** The time the current thread itself has run, in nanoseconds (not the time that passed while it waited). */
internal fun runningNanos(): Long = ThreadTime.nanos()

/**
 * Holds the current thread the way slow code would: it runs (it doesn't sleep) until it has used [ms] of its own
 * running time, however long that takes on a busy machine.
 */
internal fun spin(ms: Long) {
    if (ms <= 0) return
    val end = runningNanos() + ms * 1_000_000
    while (runningNanos() < end) Unit
}

/** Simple components that follow the design-frame sizing rules with a fixed-width "font" (half an em per letter). */
internal object TestComponents {
    private fun pause(ms: Long) = spin(ms)

    private fun own(style: ResolvedStyle, space: Space): Double =
        if (!space.fixedWidth.isNaN()) space.fixedWidth else if (style.width.isNaN()) space.maxWidth else minOf(style.width, space.maxWidth)

    private fun lines(text: String, width: Double, size: Double): List<String> {
        if (text.isBlank()) return emptyList()
        val per = maxOf(1, (width / (size * 0.5)).toInt())
        val out = ArrayList<String>()
        var line = ""
        for (word in text.split(' ')) {
            var w = word
            while (w.length > per) {
                if (line.isNotEmpty()) { out.add(line); line = "" }
                out.add(w.substring(0, per)); w = w.substring(per)
            }
            val next = if (line.isEmpty()) w else "$line $w"
            if (next.length <= per) line = next else { out.add(line); line = w }
        }
        if (line.isNotEmpty()) out.add(line)
        return out
    }

    private fun measured(w: Double, h: Double, payload: Any? = null, text: TextInfo? = null): Measured {
        if (Looper.myLooper() === Looper.getMainLooper()) TestHooks.measuredOnMain.incrementAndGet()
        pause(TestHooks.slowMeasureMs)
        return Measured(w, TestHooks.forcedHeight ?: h, payload, text)
    }

    val text = object : BlockComponent {
        override fun measure(block: Block, style: ResolvedStyle, space: Space, ctx: MeasureContext): Measured {
            val width = own(style, space)
            val size = style.fontSize * ctx.textScale
            val broken = lines(ctx.texts[block.textId] ?: "", maxOf(0.0, width - style.padLeft - style.padRight), size)
            val h = maxOf(broken.size * size * style.lineHeight + style.padTop + style.padBottom, if (space.fixedHeight.isNaN()) 0.0 else space.fixedHeight)
            return measured(width, h, broken, TextInfo(broken.size, broken.maxOfOrNull { it.length * size * 0.5 } ?: 0.0, size, style.fontWeight, false))
        }

        override fun createView(context: Context, placed: PlacedBlock, ctx: MountContext): View {
            pause(TestHooks.slowCreateMs)
            TestHooks.created.incrementAndGet()
            return MessageTextView(context).also {
                it.session = ctx.session
                it.text = ctx.texts[placed.block.textId]
                it.setTextColor(placed.style.color)
            }
        }
    }

    val label = object : BlockComponent {
        override fun measure(block: Block, style: ResolvedStyle, space: Space, ctx: MeasureContext): Measured {
            val size = style.fontSize * ctx.textScale
            val words = ctx.texts[block.textId] ?: ""
            val natural = words.length * size * 0.5 + style.padLeft + style.padRight
            val given = if (!space.fixedWidth.isNaN()) space.fixedWidth else if (!style.width.isNaN()) minOf(style.width, space.maxWidth) else Double.NaN
            val width = if (!given.isNaN()) given else minOf(space.maxWidth, natural)
            val h = maxOf(size * style.lineHeight + style.padTop + style.padBottom, style.minHeight, if (space.fixedHeight.isNaN()) 0.0 else space.fixedHeight)
            return measured(width, h, null, TextInfo(1, natural, size, style.fontWeight, false))
        }

        override fun createView(context: Context, placed: PlacedBlock, ctx: MountContext): View {
            pause(TestHooks.slowCreateMs)
            TestHooks.created.incrementAndGet()
            val view = MessageTextView(context)
            view.session = ctx.session
            view.text = ctx.texts[placed.block.textId]
            view.setBackgroundColor(placed.style.background)
            ctx.frame.actions[placed.block.id]?.let { action -> view.setOnClickListener { ctx.onAction(action, placed) } }
            return view
        }
    }

    val image = object : BlockComponent {
        override fun measure(block: Block, style: ResolvedStyle, space: Space, ctx: MeasureContext): Measured {
            val width = own(style, space)
            val source = ctx.images[block.assetId]
            val aspect = if (!block.aspect.isNaN()) block.aspect else if (source != null && source.height > 0) (source.width / source.height).toDouble() else 16.0 / 9.0
            val h = if (!space.fixedHeight.isNaN()) space.fixedHeight else if (!style.height.isNaN()) style.height else width / aspect
            return measured(width, h)
        }

        override fun createView(context: Context, placed: PlacedBlock, ctx: MountContext): View {
            pause(TestHooks.slowCreateMs)
            TestHooks.created.incrementAndGet()
            return MessageImageView(context).also {
                it.session = ctx.session
                it.scaleType = android.widget.ImageView.ScaleType.CENTER_CROP
                it.setImageBitmap(ctx.bitmaps[placed.block.id])
            }
        }
    }

    private fun box(size: (Block, ResolvedStyle, Space) -> Pair<Double, Double>) = object : BlockComponent {
        override fun measure(block: Block, style: ResolvedStyle, space: Space, ctx: MeasureContext): Measured {
            val (w, h) = size(block, style, space)
            return measured(w, h)
        }

        override fun createView(context: Context, placed: PlacedBlock, ctx: MountContext): View {
            pause(TestHooks.slowCreateMs)
            TestHooks.created.incrementAndGet()
            return MessageShapeView(context).also {
                it.session = ctx.session
                it.setBackgroundColor(placed.style.background)
            }
        }
    }

    val icon = box { _, style, _ -> style.iconSize to style.iconSize }
    val divider = box { _, style, space ->
        if (space.parent == Direction.HORIZONTAL) (if (style.width.isNaN()) 1.0 else style.width) to 0.0
        else own(style, space) to (if (style.height.isNaN()) 1.0 else style.height)
    }
    val spacer = box { block, _, space ->
        val size = doubleArrayOf(8.0, 16.0, 24.0)[block.size]
        if (space.parent == Direction.HORIZONTAL) size to 0.0 else space.maxWidth to size
    }
    val progress = box { _, style, space -> own(style, space) to 8.0 }

    val countdown = object : BlockComponent {
        override fun visible(block: Block, ctx: MeasureContext): Boolean = !(block.hideAtEnd && block.toMs <= ctx.env.clockMs)

        override fun measure(block: Block, style: ResolvedStyle, space: Space, ctx: MeasureContext): Measured =
            measured(own(style, space), style.fontSize * ctx.textScale * style.lineHeight)

        override fun createView(context: Context, placed: PlacedBlock, ctx: MountContext): View =
            MessageTextView(context).also { it.session = ctx.session }
    }

    /** A container draws only its decoration. */
    val container = object : BlockComponent {
        override fun measure(block: Block, style: ResolvedStyle, space: Space, ctx: MeasureContext): Measured = Measured(0.0, 0.0)

        override fun createView(context: Context, placed: PlacedBlock, ctx: MountContext): View? {
            if (placed.style.background == 0) return null
            TestHooks.created.incrementAndGet()
            return MessageShapeView(context).also {
                it.session = ctx.session
                it.setBackgroundColor(placed.style.background)
            }
        }
    }

    fun registerAll(into: BlockComponents) {
        into.register(BlockKind.CONTAINER, container)
        into.register(BlockKind.HEADING, text)
        into.register(BlockKind.TEXT, text)
        into.register(BlockKind.BADGE, label)
        into.register(BlockKind.BUTTON, label)
        into.register(BlockKind.IMAGE, image)
        into.register(BlockKind.ICON, icon)
        into.register(BlockKind.DIVIDER, divider)
        into.register(BlockKind.SPACER, spacer)
        into.register(BlockKind.COUNTDOWN, countdown)
        into.register(BlockKind.PROGRESS_BAR, progress)
    }

    fun all(): BlockComponents = BlockComponents().also(::registerAll)
}

// ------------------------------------------------------------------------------------------------ layouts

/** Builders for layout descriptions. */
internal object Layouts {
    const val ASSET = "ias_01ARZ3NDEKTSV4RRFFQ69G5FAV"
    const val ASSET_2 = "ias_01ARZ3NDEKTSV4RRFFQ69G5FAW"
    const val MESSAGE_ID = "iam_01ARZ3NDEKTSV4RRFFQ69G5FAV"

    fun obj(vararg pairs: Pair<String, Any?>): JSONObject = JSONObject().also { o -> for ((k, v) in pairs) o.put(k, v ?: JSONObject.NULL) }
    fun arr(vararg items: Any?): JSONArray = JSONArray().also { a -> for (i in items) a.put(i) }

    fun block(type: String, id: String, vararg pairs: Pair<String, Any?>): JSONObject = obj("id" to id, "type" to type, *pairs)
    fun container(id: String, vararg children: JSONObject, direction: String? = null, style: JSONObject? = null): JSONObject =
        block("container", id, "children" to arr(*children)).also {
            if (direction != null) it.put("direction", direction)
            if (style != null) it.put("style", style)
        }

    fun heading(id: String = "h", text: String = "heading") = block("heading", id, "text" to text)
    fun text(id: String = "b", text: String = "body") = block("text", id, "text" to text)
    fun button(id: String = "btn", text: String = "button", action: JSONObject = obj("type" to "close")) =
        block("button", id, "text" to text, "action" to action)
    fun image(id: String = "img", asset: String = ASSET) = block("image", id, "asset_id" to asset, "alt" to "alt")

    fun message(root: JSONObject, mode: String = "custom", vararg extra: Pair<String, Any?>): JSONObject =
        obj("schema_version" to 1, "design_mode" to mode, "root" to root, *extra)

    /** A card: heading, text and one button. */
    fun card(mode: String = "custom", action: JSONObject = obj("type" to "close")): JSONObject =
        message(container("root", heading(), text(), button(action = action)), mode)

    fun slide(id: String, vararg children: JSONObject, mode: String = "custom"): JSONObject =
        obj("id" to id, "design_mode" to mode, "root" to container("r_$id", *children))

    fun carousel(count: Int, vararg settings: Pair<String, Any?>): JSONObject = obj(
        "schema_version" to 1,
        "slides" to JSONArray().also { a -> for (i in 0 until count) a.put(slide("s$i", heading("h$i"), text("t$i"))) },
        "carousel" to obj(*settings),
    )

    val TEXTS: Map<String, String> = HashMap<String, String>().also { m ->
        m["heading"] = "Fund your wallet"
        m["body"] = "Add money in a minute."
        m["button"] = "Fund now"
        m["alt"] = "A wallet"
    }
}

/** Everything a test needs to plan and draw messages. */
internal object Rig {
    fun env(widthPx: Int = 720, density: Float = 2f, rtl: Boolean = false, dark: Boolean = false, clock: Long = 1_700_000_000_000L,
            goals: Set<String> = emptySet(), textScale: Float = 1f): RenderEnvironment =
        RenderEnvironment(widthPx, density, RenderEnvironment.decimal(textScale), RenderEnvironment.decimal(textScale), rtl, dark, clock, goals)

    fun input(
        content: JSONObject,
        format: MessageFormat = MessageFormat.INLINE_CARD,
        texts: Map<String, String> = Layouts.TEXTS,
        images: Map<String, ImageSource> = emptyMap(),
        policy: ActionPolicy = ActionPolicy(),
        env: RenderEnvironment = env(),
    ): RenderInput = RenderInput(format, content, texts, images, policy, env)

    /** A PNG file of [w] x [h] pixels in the test's cache folder, as an image the asset gate has verified. */
    fun image(context: Context, w: Int, h: Int, name: String = "img", unitsW: Float = w / 2f, unitsH: Float = h / 2f): ImageSource {
        val bitmap = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
        bitmap.eraseColor(0xFF336699.toInt())
        val file = File(context.cacheDir, "$name-$w-$h.png")
        FileOutputStream(file).use { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }
        bitmap.recycle()
        val sha = file.inputStream().use { AssetStore.hash(it, null)!! }
        return ImageSource(file, sha, unitsW, unitsH)
    }
}

// ------------------------------------------------------------------------------------------------ the message source

/** Decides what places show, under the test's control. */
internal class FakeSource : com.clikgate.messages.internal.runtime.MessageSource {
    @Volatile var answer: (String, Int) -> com.clikgate.messages.internal.runtime.PlaceContent? = { _, _ -> null }
    val calls = AtomicInteger()

    override fun forPlace(placeKey: String, availableWidthPx: Int): com.clikgate.messages.internal.runtime.PlaceContent? {
        calls.incrementAndGet()
        return answer(placeKey, availableWidthPx)
    }

    /** Every place shows this one message. */
    fun show(
        content: JSONObject,
        id: String = Layouts.MESSAGE_ID,
        version: Int = 1,
        format: MessageFormat = MessageFormat.INLINE_CARD,
        images: Map<String, ImageSource> = emptyMap(),
        density: Float = 2f,
        texts: Map<String, String> = Layouts.TEXTS,
        look: String = "",
        dark: Boolean = false,
    ) {
        answer = { place, width ->
            com.clikgate.messages.internal.runtime.PlaceContent(
                listOf(
                    com.clikgate.messages.internal.runtime.RenderRequest(
                        com.clikgate.messages.internal.safety.MessageRef(id, version, placeKey = place),
                        Rig.input(content, format, texts, images, env = Rig.env(widthPx = width, density = density, dark = dark)),
                        look,
                    ),
                ),
            )
        }
    }
}
