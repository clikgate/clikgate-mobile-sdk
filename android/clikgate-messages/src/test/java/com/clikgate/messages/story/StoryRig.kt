package com.clikgate.messages.story

import android.app.Activity
import android.os.SystemClock
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.widget.Button
import android.widget.FrameLayout
import com.clikgate.messages.internal.gate.ActionPolicy
import com.clikgate.messages.internal.layout.ImageSource
import com.clikgate.messages.internal.layout.MessageFormat
import com.clikgate.messages.internal.runtime.ActionPerformer
import com.clikgate.messages.internal.runtime.ActionSource
import com.clikgate.messages.internal.runtime.DisplayListener
import com.clikgate.messages.internal.runtime.MessagesRuntime
import com.clikgate.messages.internal.runtime.StoryChrome
import com.clikgate.messages.internal.runtime.StoryControls
import com.clikgate.messages.internal.runtime.StoryListener
import com.clikgate.messages.internal.runtime.StoryProgress
import com.clikgate.messages.internal.gate.SafeAction
import com.clikgate.messages.internal.safety.MessageRef
import com.clikgate.messages.internal.safety.Safety
import com.clikgate.messages.internal.safety.SkipReason
import com.clikgate.messages.internal.safety.SkipReporter
import com.clikgate.messages.internal.story.Story
import com.clikgate.messages.internal.story.StoryFrameView
import com.clikgate.messages.internal.story.StoryHost
import com.clikgate.messages.internal.story.StoryPart
import com.clikgate.messages.internal.story.StoryRequest
import com.clikgate.messages.testkit.Layouts
import com.clikgate.messages.testkit.Layouts.container
import com.clikgate.messages.testkit.Layouts.heading
import com.clikgate.messages.testkit.Layouts.message
import com.clikgate.messages.testkit.Layouts.obj
import com.clikgate.messages.testkit.Layouts.text
import com.clikgate.messages.testkit.MessageTest
import com.clikgate.messages.testkit.Rig
import java.util.concurrent.CopyOnWriteArrayList
import org.json.JSONObject
import org.junit.Assert.assertTrue
import org.robolectric.Robolectric
import org.robolectric.android.controller.ActivityController

/** What the story tests share: a screen, stories made of plain parts, touches, and everything the player says. */
internal abstract class StoryRig : MessageTest() {
    protected lateinit var controller: ActivityController<Activity>
    protected val events = CopyOnWriteArrayList<String>()
    protected val reports = CopyOnWriteArrayList<String>()
    protected val widths = CopyOnWriteArrayList<Int>()
    protected val taps = CopyOnWriteArrayList<String>()
    @Volatile protected var assist: Boolean? = null
    @Volatile protected var controls: StoryControls? = null
    @Volatile protected var progress = ""
    protected val plain: JSONObject = message(container("root", heading(), text(), style = obj("padding" to 16, "spacing" to 8, "background" to "#102030")))

    protected val host: StoryHost get() = MessagesRuntime.stories

    protected fun id(n: Int) = "iam_01ARZ3NDEKTSV4RRFFQ69G5FA" + "VWXYZ"[n]

    protected fun screen(): Activity {
        controller = Robolectric.buildActivity(Activity::class.java)
        val activity = controller.get()
        val root = FrameLayout(activity)
        root.addView(Button(activity).apply { isFocusableInTouchMode = true }, FrameLayout.LayoutParams(200, 100))
        activity.setContentView(root)
        controller.setup()
        idle()
        return activity
    }

    /** [plenty] false: a phone with little memory, as the tests' phone is unless told otherwise. */
    protected fun start(plenty: Boolean = true) {
        if (plenty) org.robolectric.Shadows.shadowOf(app.getSystemService(android.app.ActivityManager::class.java)).setMemoryClass(256)
        startModule()
        MessagesRuntime.display = object : DisplayListener {
            override fun onShown(ref: MessageRef, showId: Long, view: View) { events.add("shown:${ref.messageId.takeLast(1)}:$showId") }
            override fun onHidden(ref: MessageRef, showId: Long, reason: String) { events.add("hidden:${ref.messageId.takeLast(1)}:$showId:$reason") }
        }
        MessagesRuntime.storyListener = object : StoryListener {
            override fun onPart(ref: MessageRef, showId: Long, partId: String, index: Int, count: Int, first: Boolean) {
                events.add("part:${ref.messageId.takeLast(1)}:$partId:$index/$count:$first")
            }
            override fun onLeft(ref: MessageRef, showId: Long, partId: String?, index: Int, reason: String, watched: Boolean) {
                events.add("left:${ref.messageId.takeLast(1)}:$partId:$reason:$watched")
            }
        }
        MessagesRuntime.storyChrome = object : StoryChrome {
            override fun decorate(frame: StoryFrameView, story: Story, controls: StoryControls): StoryProgress {
                this@StoryRig.controls = controls
                return object : StoryProgress {
                    override fun onPart(index: Int, count: Int, durationMs: Long, elapsedMs: Long, running: Boolean) {
                        progress = "$index/$count:$durationMs:$running"
                    }
                    override fun onAssist(on: Boolean) { assist = on }
                }
            }
        }
        MessagesRuntime.actions = object : ActionPerformer {
            override fun perform(action: SafeAction, source: ActionSource): Boolean {
                taps.add("${source.partId}:${source.block?.block?.id}")
                return false
            }
        }
        Safety.setReporter(SkipReporter { ref, reason: SkipReason -> reports.add("${ref.messageId.takeLast(1)}:${reason.code}") })
    }

    protected fun part(
        id: String, seconds: Int = 0, content: JSONObject = plain, images: Map<String, ImageSource> = emptyMap(),
        policy: ActionPolicy = ActionPolicy(customKeys = setOf("open_kyc")),
    ) = StoryPart(id, seconds * 1000L) { width ->
        widths.add(width)
        Rig.input(content, MessageFormat.FULL_SCREEN, images = images, policy = policy, env = Rig.env(widthPx = width))
    }

    protected fun story(n: Int, parts: Int = 3, seen: Boolean = false) = Story(MessageRef(id(n), 1), List(parts) { part("p$it") }, seen)

    protected fun content(activity: Activity): ViewGroup = activity.findViewById(android.R.id.content)

    protected fun frame(activity: Activity): StoryFrameView? =
        content(activity).let { c -> (0 until c.childCount).map { c.getChildAt(it) }.filterIsInstance<StoryFrameView>().lastOrNull() }

    /** Opens [stories] at [at] and waits for the first part to be up. */
    protected fun open(activity: Activity, vararg stories: Story, at: Int = 0): StoryFrameView {
        assertTrue(host.show(StoryRequest(stories.toList(), at)))
        await(what = "the story to be up ($reports)") { host.part == 0 && frame(activity)?.part != null }
        idle()
        return frame(activity)!!
    }

    protected fun awaitPart(index: Int) = await(what = "part $index (at ${host.part}, $events, $reports)") { host.part == index && !loading() }

    protected fun loading() = host.pausedFor and com.clikgate.messages.internal.story.Pause.LOADING != 0

    protected fun event(view: View, action: Int, x: Float, y: Float, down: Long, at: Long = SystemClock.uptimeMillis()) {
        val event = MotionEvent.obtain(down, at, action, x, y, 0)
        view.dispatchTouchEvent(event)
        event.recycle()
    }

    /** A short tap at [x] of the frame's width, half way down. */
    protected fun tap(frame: StoryFrameView, x: Float) {
        val t = SystemClock.uptimeMillis()
        event(frame, MotionEvent.ACTION_DOWN, frame.width * x, frame.height / 2f, t, t)
        event(frame, MotionEvent.ACTION_UP, frame.width * x, frame.height / 2f, t, t + 60)
        idle()
    }

    /** A drag from ([x0], [y0]) to ([x1], [y1]) (shares of the frame) that takes [ms]. */
    protected fun drag(frame: StoryFrameView, x0: Float, y0: Float, x1: Float, y1: Float, ms: Long = 600) {
        val t = SystemClock.uptimeMillis()
        val w = frame.width
        val h = frame.height
        event(frame, MotionEvent.ACTION_DOWN, w * x0, h * y0, t, t)
        for (i in 1..4) event(frame, MotionEvent.ACTION_MOVE, w * (x0 + (x1 - x0) * i / 4), h * (y0 + (y1 - y0) * i / 4), t, t + ms * i / 5)
        event(frame, MotionEvent.ACTION_UP, w * x1, h * y1, t, t + ms)
        idle()
    }

    protected fun back(frame: StoryFrameView) {
        frame.dispatchKeyEvent(KeyEvent(KeyEvent.ACTION_DOWN, KeyEvent.KEYCODE_BACK))
        frame.dispatchKeyEvent(KeyEvent(KeyEvent.ACTION_UP, KeyEvent.KEYCODE_BACK))
        idle()
    }

    /** A picture of its own for each [n] (pictures that are the same share one decoded copy). */
    protected fun picture(name: String, n: Int = 0) = mapOf(Layouts.ASSET to Rig.image(app, 400 + 8 * n, 300, name))
    protected val withPicture: JSONObject = message(container("root", Layouts.image(), heading(), style = obj("padding" to 16, "background" to "#FFFFFF")))
}
