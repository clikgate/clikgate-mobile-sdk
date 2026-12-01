package com.clikgate.reactnative.messages

import android.view.ViewGroup
import com.clikgate.messages.ClikgatePlaceView
import com.facebook.react.bridge.Arguments
import com.facebook.react.bridge.WritableMap
import com.facebook.react.uimanager.PixelUtil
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
 * prepares it, draws it and guards every call into it. This view does two things only. React Native lays its
 * views out without measuring what is inside them, so it measures and lays out the place for the width it has;
 * and it tells JavaScript the height the place needs, once each time that changes, so that JavaScript gives it
 * the room. Main thread only.
 */
internal class RNClikgatePlaceView(private val reactContext: ThemedReactContext) : ViewGroup(reactContext) {
  private var place: ClikgatePlaceView? = null
  private var key: String? = null

  /** The height last told to JavaScript, in pixels. */
  private var told = 0
  private var scheduled = false

  private val pass = Runnable {
    scheduled = false
    try {
      measure(MeasureSpec.makeMeasureSpec(width, MeasureSpec.EXACTLY), MeasureSpec.makeMeasureSpec(height, MeasureSpec.EXACTLY))
      layout(left, top, right, bottom)
    } catch (t: Throwable) {
      // A pass that fails leaves the place as it was
    }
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

  private fun create(): ClikgatePlaceView? {
    if (key == null) return null
    // The screen this view is in, when there is one: the add-on follows screens, not React Native's own context
    val native = ClikgatePlaceView(reactContext.currentActivity ?: reactContext)
    place = native
    addView(native, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))
    PlaceRegistry.add(this)
    return native
  }

  /** The place with this view's name is what [PlaceRegistry] looks for. */
  fun shows(placeKey: String): Boolean = key == placeKey && place != null

  /** The JavaScript around this place failed: what it shows is taken down. */
  fun takeDown(reason: String) {
    val native = place ?: return
    EngageHooks.takeDown(native, reason)
  }

  /** React Native is done with this view. */
  fun drop() {
    PlaceRegistry.remove(this)
    removeCallbacks(pass)
    scheduled = false
    val native = place ?: return
    place = null
    try {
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
      // The place takes the width it is given and says how high it is now (it moves there in a short animation)
      native.measure(MeasureSpec.makeMeasureSpec(width, MeasureSpec.EXACTLY), MeasureSpec.makeMeasureSpec(0, MeasureSpec.UNSPECIFIED))
      native.layout(0, 0, width, native.measuredHeight)
      val resting = EngageHooks.restingHeight(native)
      tell(resting, EngageHooks.isMoving(native, resting))
    } catch (t: Throwable) {
      tell(0, false)
    }
  }

  override fun onAttachedToWindow() {
    super.onAttachedToWindow()
    // Back on screen: the place asks for its message again, and says what it needs
    requestLayout()
  }

  override fun onDetachedFromWindow() {
    super.onDetachedFromWindow()
    // Off screen the place holds nothing: JavaScript closes the room at once
    tell(0, false)
  }

  /** Tells JavaScript the height the place needs, once per change. */
  // The call that takes the view's tag is the one every supported React Native version has (the
  // one without it came later, and deprecated this one)
  @Suppress("DEPRECATION")
  private fun tell(heightPx: Int, animated: Boolean) {
    if (heightPx == told) return
    told = heightPx
    try {
      val dispatcher = UIManagerHelper.getEventDispatcherForReactTag(reactContext, id) ?: return
      val height = PixelUtil.toDIPFromPixel(heightPx.toFloat()).toDouble()
      dispatcher.dispatchEvent(PlaceHeightEvent(UIManagerHelper.getSurfaceId(this), id, height, animated))
    } catch (t: Throwable) {
      // JavaScript is gone or going: there is nobody to tell
    }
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
