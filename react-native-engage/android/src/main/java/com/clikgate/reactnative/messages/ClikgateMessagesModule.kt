package com.clikgate.reactnative.messages

import com.clikgate.messages.ClikgateLocalVariable
import com.clikgate.messages.ClikgateMessages
import com.facebook.react.bridge.Arguments
import com.facebook.react.bridge.LifecycleEventListener
import com.facebook.react.bridge.Promise
import com.facebook.react.bridge.ReactApplicationContext
import com.facebook.react.bridge.ReadableArray
import com.facebook.react.bridge.ReadableMap
import com.facebook.react.bridge.ReadableType
import com.facebook.react.bridge.UiThreadUtil
import com.facebook.react.bridge.WritableMap
import java.util.concurrent.atomic.AtomicBoolean

/**
 * TurboModule `ClikgateMessages` over the Clikgate Engage add-on. It holds no logic of its own: it converts
 * arguments and answers, and passes a custom action's tap on to JavaScript as a `ClikgateMessagesAction` event.
 * Creating it does nothing; the add-on is first touched when JavaScript calls `configure`. No call here throws
 * or rejects: whatever goes wrong is an answer JavaScript can read.
 */
class ClikgateMessagesModule(reactContext: ReactApplicationContext) : NativeClikgateMessagesSpec(reactContext) {

  /** True once this run of the JavaScript has said whether messages may show over the app. */
  @Volatile
  private var overlaysSaid = false

  /** True once this run of the JavaScript has started in-app messages: only then is the add-on touched. */
  @Volatile
  private var started = false

  /**
   * Each time the app's screen comes to the front after that, the add-on is told of it. It needs that when
   * JavaScript started in-app messages with no screen up yet (the app was woken in the background), and takes
   * a screen it already knows of once.
   */
  private val screens = object : LifecycleEventListener {
    override fun onHostResume() {
      if (started) quietly { EngageHooks.attach(reactApplicationContext, reactApplicationContext.currentActivity) }
    }

    override fun onHostPause() = Unit

    override fun onHostDestroy() = Unit
  }

  override fun getName(): String = NAME

  override fun invalidate() {
    started = false
    quietly { reactApplicationContext.removeLifecycleEventListener(screens) }
    ActionHub.detach(this)
    ValuesHub.detach(this)
    // This run of the JavaScript is over, and its overlay host with it
    quietly { UiThreadUtil.runOnUiThread { quietly { EngageHooks.overlays(false) } } }
    super.invalidate()
  }

  /** What this build's native side is. Answered at once, on the JavaScript thread: nothing is touched. */
  override fun info(): WritableMap = Arguments.createMap().apply {
    putInt("bridge", BRIDGE)
    putString("version", VERSION)
    putString("platform", "android")
  }

  override fun configure(args: ReadableMap, promise: Promise) {
    val answer = Arguments.createMap()
    try {
      // The signing keys of the first call that brings any hold for the life of the process
      val held = SigningKeys.hold(strings(args, "signingKeys"))
      val keys = held.keys
      // Who wraps the add-on, before the keys are given
      if (isMap(args, "wrapper")) {
        args.getMap("wrapper")?.let { wrapper ->
          val name = string(wrapper, "name")
          val version = string(wrapper, "version")
          val requiresSdk = string(wrapper, "requiresSdk")
          if (name != null && version != null && requiresSdk != null) EngageHooks.wrapper(name, version, requiresSdk)
        }
      }
      // Until JavaScript's overlay host is in the app's tree, no message may show over the app
      if (!overlaysSaid) {
        overlaysSaid = true
        EngageHooks.overlays(false)
      }
      // From here on the add-on follows the app's screens, and the one in front counts as started: a React
      // Native app starts the add-on after its first screen came up. It needs that to know when the app is
      // in front, and to ask about a pairing link that opened the app, with or without an overlay host
      UiThreadUtil.runOnUiThread {
        quietly { EngageHooks.attach(reactApplicationContext, reactApplicationContext.currentActivity) }
      }
      // With no screen up yet, the next one that comes to the front is the one
      if (!started) {
        started = true
        reactApplicationContext.addLifecycleEventListener(screens)
      }
      // Custom actions first: the add-on knows them before it reads its first message
      ActionHub.attach(this)
      ActionHub.register(strings(args, "actions"))
      val paths = strings(args, "paths")
      if (paths.isNotEmpty()) ClikgateMessages.registerPaths(paths)
      // The app's own variables (names and descriptions) and whether JavaScript has a function for their
      // values: the add-on knows both before it reads its first message
      if (isList(args, "variables")) {
        ClikgateMessages.setLocalVariables(variables(args.getArray("variables"), if (isList(args, "descriptions")) args.getArray("descriptions") else null))
      }
      ValuesHub.listen(this, isBoolean(args, "values") && args.getBoolean("values"))
      val languages = if (isList(args, "languages")) strings(args, "languages") else null
      val language = string(args, "language")
      if (languages != null || language != null) ClikgateMessages.configure(languages, language)
      if (isMap(args, "theme")) args.getMap("theme")?.let { ThemeBridge.apply(reactApplicationContext, it) }
      string(args, "screen")?.let { ClikgateMessages.setScreen(it) }
      if (isBoolean(args, "debugLog")) ClikgateMessages.isDebugLogEnabled = args.getBoolean("debugLog")
      // How often the add-on asks whether anything changed, as the app gave it: Engage's checkInterval clamps it
      if (isNumber(args, "checkIntervalSeconds")) {
        quietly { ClikgateMessages.checkInterval = with(kotlin.time.Duration) { args.getDouble("checkIntervalSeconds").seconds } }
      }
      // The app's own switch, as JavaScript has it in this run of the app (the add-on remembers the last one it
      // was given; a React Native app says it again at each start)
      ClikgateMessages.setEnabled(!isBoolean(args, "enabled") || args.getBoolean("enabled"))
      ClikgateMessages.setSigningKeys(keys)
      answer.putBoolean("ok", keys.isNotEmpty())
      answer.putBoolean("keysKept", held.kept)
      if (keys.isEmpty()) answer.putString("reason", "no_signing_keys") else answer.putNull("reason")
    } catch (t: Throwable) {
      answer.putBoolean("ok", false)
      answer.putBoolean("keysKept", false)
      answer.putString("reason", "native_failed")
    }
    promise.resolve(answer)
  }

  override fun setTheme(theme: ReadableMap) = quietly { ThemeBridge.apply(reactApplicationContext, theme) }

  override fun setLanguage(code: String) = quietly { ClikgateMessages.setLanguage(code) }

  override fun setScreen(name: String) = quietly { ClikgateMessages.setScreen(name) }

  override fun setEnabled(enabled: Boolean) = quietly { ClikgateMessages.setEnabled(enabled) }

  /**
   * JavaScript's overlay host is in the app's tree: messages may show over the app. The add-on is told, and
   * is told again which screen is in front (it may have had none at the start). It then puts bottom sheets,
   * dialogs and full-screen messages over that screen with views of its own, and takes them away again;
   * nothing of React Native's is touched.
   */
  override fun attachOverlays() = quietly {
    overlaysSaid = true
    UiThreadUtil.runOnUiThread {
      quietly {
        EngageHooks.overlays(true)
        EngageHooks.attach(reactApplicationContext, reactApplicationContext.currentActivity)
      }
    }
  }

  /** JavaScript's last overlay host is gone, or in-app messages went off: no message may show over the app. */
  override fun detachOverlays() = quietly {
    overlaysSaid = true
    UiThreadUtil.runOnUiThread { quietly { EngageHooks.overlays(false) } }
  }

  override fun registerActions(keys: ReadableArray) = quietly {
    ActionHub.attach(this)
    ActionHub.register(strings(keys))
  }

  override fun registerPaths(paths: ReadableArray) = quietly { ClikgateMessages.registerPaths(strings(paths)) }

  override fun actionFailed(key: String) = quietly { EngageHooks.actionFailed(key) }

  override fun placeFailed(placeKey: String, reason: String) = quietly {
    UiThreadUtil.runOnUiThread { quietly { PlaceRegistry.takeDown(placeKey, reason) } }
  }

  /** The app's own variables: names and, at the same positions, descriptions. Never a value. */
  override fun setLocalVariables(names: ReadableArray, descriptions: ReadableArray) = quietly {
    ClikgateMessages.setLocalVariables(variables(names, descriptions))
  }

  /** Whether this run of the JavaScript has a function that gives the app's values. */
  override fun setValuesSource(present: Boolean) = quietly { ValuesHub.listen(this, present) }

  /**
   * JavaScript's answer to a question for values, taken at once on the JavaScript thread (it waits behind no
   * other module's call). True when the question was still open; late, twice or unasked, it is dropped.
   */
  override fun answerValues(ask: Double, values: ReadableMap): Boolean = try {
    ask >= 1.0 && ask <= Int.MAX_VALUE && ValuesHub.answer(ask.toInt(), values)
  } catch (t: Throwable) {
    false
  }

  override fun pair(text: String, promise: Promise) {
    val answered = AtomicBoolean(false)
    val answer = { paired: Boolean -> if (answered.compareAndSet(false, true)) promise.resolve(paired) }
    try {
      ClikgateMessages.pair(text) { paired -> answer(paired) }
    } catch (t: Throwable) {
      answer(false)
    }
  }

  /** Ends this phone's time as a preview phone. The add-on answers nothing, and does it at once. */
  override fun unpair() = quietly { ClikgateMessages.unpair() }

  override fun checkSetup(promise: Promise) {
    val answered = AtomicBoolean(false)
    try {
      ClikgateMessages.checkSetup { steps ->
        if (answered.compareAndSet(false, true)) {
          val list = Arguments.createArray()
          for (step in steps) {
            list.pushMap(Arguments.createMap().apply {
              putString("name", step.name)
              putBoolean("passed", step.passed)
            })
          }
          promise.resolve(Arguments.createMap().apply { putArray("steps", list) })
        }
      }
    } catch (t: Throwable) {
      if (answered.compareAndSet(false, true)) {
        promise.resolve(Arguments.createMap().apply { putArray("steps", Arguments.createArray()) })
      }
    }
  }

  /** A tool for Test mode: JavaScript calls it only while the app's Clikgate SDK key is a test key. */
  override fun clearCache() = quietly { ClikgateMessages.clearCache() }

  override fun setDebugLog(enabled: Boolean) = quietly { ClikgateMessages.isDebugLogEnabled = enabled }

  // JavaScript listens with NativeEventEmitter; nothing is counted here
  override fun addListener(eventName: String) = Unit

  override fun removeListeners(count: Double) = Unit

  /**
   * Sends a custom action's tap to JavaScript. False when there is no JavaScript to send it to. Never waits for
   * an answer: the handler runs later, on the JavaScript thread, in its own time.
   */
  internal fun emitAction(key: String, values: Map<String, String>): Boolean {
    val context = reactApplicationContext
    if (!context.hasActiveReactInstance()) return false
    val given = Arguments.createMap()
    for ((name, value) in values) given.putString(name, value)
    val event = Arguments.createMap()
    event.putString("key", key)
    event.putMap("values", given)
    context.emitDeviceEvent(EVENT_ACTION, event)
    return true
  }

  /**
   * Sends the add-on's question for the app's values to JavaScript: its number and the names. False when there
   * is no JavaScript to send it to. Any thread; the answer comes back through [answerValues].
   */
  internal fun emitValues(ask: Int, needed: List<String>): Boolean {
    val context = reactApplicationContext
    if (!context.hasActiveReactInstance()) return false
    val names = Arguments.createArray()
    for (name in needed) names.pushString(name)
    val event = Arguments.createMap()
    event.putInt("ask", ask)
    event.putArray("needed", names)
    context.emitDeviceEvent(EVENT_VALUES, event)
    return true
  }

  private inline fun quietly(run: () -> Unit) {
    try {
      run()
    } catch (t: Throwable) {
      // Nothing the add-on or this bridge does may reach the app as an exception
    }
  }

  private fun isList(args: ReadableMap, key: String): Boolean = args.hasKey(key) && args.getType(key) == ReadableType.Array

  private fun isBoolean(args: ReadableMap, key: String): Boolean = args.hasKey(key) && args.getType(key) == ReadableType.Boolean

  private fun isNumber(args: ReadableMap, key: String): Boolean = args.hasKey(key) && args.getType(key) == ReadableType.Number

  private fun isMap(args: ReadableMap, key: String): Boolean = args.hasKey(key) && args.getType(key) == ReadableType.Map

  private fun string(args: ReadableMap, key: String): String? =
    if (args.hasKey(key) && args.getType(key) == ReadableType.String) args.getString(key)?.takeIf { it.isNotEmpty() } else null

  private fun strings(args: ReadableMap, key: String): List<String> = if (isList(args, key)) strings(args.getArray(key)) else emptyList()

  /** Variables from their names and, at the same positions, their descriptions (empty or missing: none). */
  private fun variables(names: ReadableArray?, descriptions: ReadableArray?): List<ClikgateLocalVariable> {
    val out = ArrayList<ClikgateLocalVariable>()
    if (names == null) return out
    for (i in 0 until names.size()) {
      if (names.getType(i) != ReadableType.String) continue
      val name: String? = names.getString(i)
      if (name == null) continue
      val about: String? =
        if (descriptions != null && i < descriptions.size() && descriptions.getType(i) == ReadableType.String) descriptions.getString(i) else null
      out.add(ClikgateLocalVariable(name, about?.takeIf { it.isNotEmpty() }))
    }
    return out
  }

  private fun strings(array: ReadableArray?): List<String> {
    val out = ArrayList<String>()
    if (array == null) return out
    for (i in 0 until array.size()) {
      if (array.getType(i) != ReadableType.String) continue
      // (Some React Native versions say this can be null, others that it can't)
      val text: String? = array.getString(i)
      if (text != null) out.add(text)
    }
    return out
  }

  companion object {
    const val NAME = "ClikgateMessages"

    /** How this native code and the package's JavaScript talk to each other (src/version.ts names the same number). */
    const val BRIDGE = 1

    /** The version of @clikgate/react-native-engage this native code was built from (package.json). */
    const val VERSION = "3.0.0"

    const val EVENT_ACTION = "ClikgateMessagesAction"

    const val EVENT_VALUES = "ClikgateMessagesValues"
  }
}
