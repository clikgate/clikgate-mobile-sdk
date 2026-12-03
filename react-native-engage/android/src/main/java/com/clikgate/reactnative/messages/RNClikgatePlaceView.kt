package com.clikgate.reactnative.messages

import android.graphics.Rect
import android.view.View
import android.view.ViewGroup
import android.view.ViewParent
import android.view.ViewTreeObserver
import android.widget.HorizontalScrollView
import android.widget.ScrollView
import com.clikgate.messages.ClikgatePlaceView
import com.facebook.react.bridge.Arguments
import com.facebook.react.bridge.WritableMap
import com.facebook.react.uimanager.PixelUtil
import com.facebook.react.uimanager.ReactOverflowView
import com.facebook.react.uimanager.ThemedReactContext
import com.facebook.react.uimanager.UIManagerHelper
import com.facebook.react.uimanager.events.Event
import java.lang.ref.WeakReference

/** The room a place asks for: its height in layout units, and whether the native place is moving to it. */
internal class PlaceHeightEvent(surfaceId: Int, viewTag: Int, private val height: Double, private val animated: Boolean) :
  Event<PlaceHeightEvent>(surfaceId, viewTag) {

  override fun getEventName(): String = NAME

  override fun getEventData(): WritableMap = Arguments.createMap().apply {
    putDouble("height", height)
    putBoolean("animated", animated)
  }

  companion object {
    const val NAME = "topPlaceHeight"
  }
}

/**
 * The native view behind `ClikgatePlace`: it hosts the add-on's own place view, which asks for the message,
 * prepares it, draws it and guards every call into it. This view does three things only. React Native lays its
 * views out without measuring what is inside them, so it measures and lays out the place for the width it has.
 * It passes on to JavaScript the height the place says it needs, so that JavaScript gives it the room. And it
 * carries, as its clip, what React Native lets of it be seen, so that a view of a message is counted only when
 * the person can see the message. Main thread only.
 */
internal class RNClikgatePlaceView(private val reactContext: ThemedReactContext) : ViewGroup(reactContext) {
  private var place: ClikgatePlaceView? = null
  private var key: String? = null
  private var screen: String? = null

  /** The height the place asked for last, in pixels, and whether it was moving there. */
  private var wanted = 0
  private var wantedMoving = false

  /** The height JavaScript was told last, in pixels. */
  private var told = 0
  private var scheduled = false

  /** This view's clip as it was set last (see [fitClip]); [clipped] false: none. */
  private val clip = Rect()
  private var clipped = false
  private val seen = PlaceClip()
  private val here = IntArray(2)
  private val there = IntArray(2)

  private val pass = Runnable {
    scheduled = false
    try {
      measure(MeasureSpec.makeMeasureSpec(width, MeasureSpec.EXACTLY), MeasureSpec.makeMeasureSpec(height, MeasureSpec.EXACTLY))
      layout(left, top, right, bottom)
    } catch (t: Throwable) {
      // A pass that fails leaves the place as it was
    }
  }

  /** The place says the height it is going to, in pixels, and whether it is on its way there. */
  private val heard: (Int, Boolean) -> Unit = { heightPx, moving ->
    wanted = heightPx
    wantedMoving = moving
    tell()
  }

  /** Before every frame of the screen. It never holds a frame back. */
  private val beforeDraw = ViewTreeObserver.OnPreDrawListener {
    try {
      fitClip()
    } catch (t: Throwable) {
      // The clip stays as it was
    }
    true
  }

  init {
    // A message at rest may paint its shadow past the place's edges, as in a native screen; while the place is
    // empty or moving, the JavaScript container around this view cuts it at its own edge
    clipChildren = false
  }

  /** The place's name. Null or a name that isn't one shows nothing (the add-on checks it). */
  fun setPlaceKey(value: String?) {
    key = value?.takeIf { it.isNotEmpty() }
    try {
      val native = place ?: create() ?: return
      native.placeKey = key
    } catch (t: Throwable) {
      // The place stays empty
    }
  }

  /**
   * The screen the place sits on, when the app named one for it: the add-on then counts a view of what the
   * place shows only while the app is on that screen. Null: whichever screen is in front.
   */
  fun setScreenName(value: String?) {
    screen = value?.takeIf { it.isNotEmpty() }
    try {
      place?.let { EngageHooks.screen(it, screen) }
    } catch (t: Throwable) {
      // The place counts as on the screen in front
    }
  }

  private fun create(): ClikgatePlaceView? {
    if (key == null) return null
    // The screen this view is in, when there is one: the add-on follows screens, not React Native's own context
    val native = ClikgatePlaceView(reactContext.currentActivity ?: reactContext)
    place = native
    // React Native makes this view again whenever it pleases: the showing goes on, a view is counted once
    EngageHooks.keepShowing(native)
    EngageHooks.screen(native, screen)
    EngageHooks.onHeight(native, heard)
    addView(native, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))
    PlaceRegistry.add(this)
    return native
  }

  /** The place with this view's name is what [PlaceRegistry] looks for. */
  fun shows(placeKey: String): Boolean = key == placeKey && place != null

  /** The JavaScript around this place failed: what it shows is taken down and reported. */
  fun takeDown(reason: String) {
    val native = place ?: return
    EngageHooks.failPlace(native, reason)
  }

  /** React Native is done with this view. */
  fun drop() {
    PlaceRegistry.remove(this)
    removeCallbacks(pass)
    scheduled = false
    val native = place ?: return
    place = null
    try {
      EngageHooks.onHeight(native, null)
      removeView(native)
    } catch (t: Throwable) {
      // Nothing to do
    }
  }

  // React Native lays out the views it manages itself and never runs a layout pass for what they hold: a
  // request from inside (the place got a message, or is moving) is answered with a pass of this view's own.
  override fun requestLayout() {
    super.requestLayout()
    // The platform calls this while the view is still being constructed
    @Suppress("SENSELESS_COMPARISON")
    if (pass == null || scheduled) return
    scheduled = true
    post(pass)
  }

  override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
    setMeasuredDimension(MeasureSpec.getSize(widthMeasureSpec), MeasureSpec.getSize(heightMeasureSpec))
  }

  override fun onLayout(changed: Boolean, left: Int, top: Int, right: Int, bottom: Int) {
    val native = place ?: return
    try {
      val width = right - left
      // The place takes the width it is given and is as high as it is now (it moves in a short animation)
      native.measure(MeasureSpec.makeMeasureSpec(width, MeasureSpec.EXACTLY), MeasureSpec.makeMeasureSpec(0, MeasureSpec.UNSPECIFIED))
      native.layout(0, 0, width, native.measuredHeight)
      // A height JavaScript couldn't be told earlier is told now
      tell()
    } catch (t: Throwable) {
      // The place stays as it was
    }
  }

  override fun onAttachedToWindow() {
    super.onAttachedToWindow()
    try {
      viewTreeObserver.addOnPreDrawListener(beforeDraw)
      // Back on screen: asked again, a place that holds a message says its height again
      place?.let { EngageHooks.onHeight(it, heard) }
    } catch (t: Throwable) {
      // Without them the clip and the room are only as good as the last layout
    }
    // The place asks for its message again, and is laid out for it
    requestLayout()
  }

  override fun onDetachedFromWindow() {
    try {
      viewTreeObserver.removeOnPreDrawListener(beforeDraw)
    } catch (t: Throwable) {
      // Nothing to do
    }
    super.onDetachedFromWindow()
    // Off screen the place holds nothing: JavaScript closes the room at once
    wanted = 0
    wantedMoving = false
    tell()
  }

  /**
   * Tells JavaScript the height the place needs, once per change. A height that couldn't be sent (JavaScript
   * isn't there yet, or is going) isn't taken as told: the next layout tries again.
   */
  // The call that takes the view's tag is the one every supported React Native version has (the
  // one without it came later, and deprecated this one)
  @Suppress("DEPRECATION")
  private fun tell() {
    val heightPx = wanted
    if (heightPx == told) return
    try {
      val dispatcher = UIManagerHelper.getEventDispatcherForReactTag(reactContext, id) ?: return
      val height = PixelUtil.toDIPFromPixel(heightPx.toFloat()).toDouble()
      dispatcher.dispatchEvent(PlaceHeightEvent(UIManagerHelper.getSurfaceId(this), id, height, wantedMoving))
      told = heightPx
    } catch (t: Throwable) {
      // JavaScript is gone or going: there is nobody to tell
    }
  }

  /**
   * React Native cuts what a view shows in ways the platform's own "how much of this view can be seen" doesn't
   * see: a parent with `overflow: hidden` clips while it draws, and a scroll view inside a React Native view
   * isn't asked at all. The add-on counts a view of a message with that platform check. So this view carries,
   * as its own clip, what React Native lets of it be seen: the room JavaScript gave it (a message is laid out
   * at its own height before JavaScript has made room for it, and while the room moves), cut by every parent
   * that clips. What is drawn doesn't change, because those parents cut the same pixels; what is counted does.
   * With nothing cutting it there is no clip, and a message at rest keeps its shadow. The arithmetic, with its
   * two rules that keep a message whole, is [PlaceClip]'s.
   */
  private fun fitClip() {
    val native = place
    seen.start()
    if (native != null) {
      seen.room(width, height, native.width, native.height)
      // How much larger the window draws this view than its own measure says: its scale and that of every
      // view above it. A view that is turned (a flip, a rotating transition) has no upright rectangle in this
      // view's measure: the parents then cut nothing here, for as long as it lasts
      var scaleX = this.scaleX
      var scaleY = this.scaleY
      var upright = upright(this)
      var above: ViewParent? = parent
      while (above is View) {
        val view: View = above
        scaleX *= view.scaleX
        scaleY *= view.scaleY
        if (!upright(view)) upright = false
        above = view.parent
      }
      if (upright) {
        getLocationInWindow(here)
        var innerX = this.scaleX
        var innerY = this.scaleY
        above = parent
        while (above is View) {
          val view: View = above
          if (clips(view)) {
            view.getLocationInWindow(there)
            seen.ancestor(there[0] - here[0], there[1] - here[1], view.width, view.height, scaleX, scaleY, innerX, innerY)
          }
          innerX *= view.scaleX
          innerY *= view.scaleY
          above = view.parent
        }
      }
    }
    seen.end()
    if (!seen.cut) {
      if (clipped) {
        clipped = false
        clipBounds = null
      }
      return
    }
    if (clipped && clip.left == seen.left && clip.top == seen.top && clip.right == seen.right && clip.bottom == seen.bottom) return
    clip.set(seen.left, seen.top, seen.right, seen.bottom)
    clipped = true
    clipBounds = clip
  }

  /** False for a view that is turned about any axis. */
  private fun upright(view: View): Boolean = view.rotation == 0f && view.rotationX == 0f && view.rotationY == 0f

  /** True when [view] cuts what its children show: a React Native view or scroll view that hides its overflow. */
  private fun clips(view: View): Boolean {
    if (view is ReactOverflowView) {
      val overflow = view.overflow
      return overflow == "hidden" || overflow == "scroll"
    }
    return view is ScrollView || view is HorizontalScrollView
  }
}

/** The places on screen, by name, so that one can be told its JavaScript failed. Main thread only. */
internal object PlaceRegistry {
  private val views = ArrayList<WeakReference<RNClikgatePlaceView>>()

  fun add(view: RNClikgatePlaceView) {
    remove(view)
    views.add(WeakReference(view))
  }

  fun remove(view: RNClikgatePlaceView) {
    val each = views.iterator()
    while (each.hasNext()) each.next().get().let { if (it == null || it === view) each.remove() }
  }

  fun takeDown(placeKey: String, reason: String) {
    for (ref in ArrayList(views)) {
      val view = ref.get() ?: continue
      if (view.shows(placeKey)) view.takeDown(reason)
    }
  }
}
