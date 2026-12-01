package com.clikgate.reactnative.messages

import android.content.Context
import com.clikgate.messages.ClikgateMessageTheme
import com.clikgate.messages.ClikgateMessages
import com.facebook.react.bridge.ReadableMap
import com.facebook.react.bridge.ReadableType
import java.util.Locale

/**
 * The app's theme from JavaScript, handed to the Clikgate Engage add-on as its [ClikgateMessageTheme].
 *
 * JavaScript sends a plain map: `colors` and `darkColors` (token to `#RRGGBB` or `#RRGGBBAA`), `cornerRadius`
 * (0 to 64), `appearance` (`light`, `dark` or `system`), `fontFamily` and `fontWeights`. Every key may be
 * missing; a value of the wrong type or form is left out, and nothing here throws.
 */
internal object ThemeBridge {
  /** The tokens JavaScript names, to the add-on's. */
  private val TOKENS = listOf(
    "primary" to ClikgateMessageTheme.PRIMARY,
    "secondary" to ClikgateMessageTheme.SECONDARY,
    "surface" to ClikgateMessageTheme.SURFACE,
    "text" to ClikgateMessageTheme.TEXT,
    "accent" to ClikgateMessageTheme.ACCENT,
    "onPrimary" to ClikgateMessageTheme.ON_PRIMARY,
    "muted" to ClikgateMessageTheme.MUTED,
  )

  fun apply(context: Context, args: ReadableMap) {
    ClikgateMessages.setTheme(theme(context, args))
  }

  fun theme(context: Context, args: ReadableMap): ClikgateMessageTheme {
    val family = string(args, "fontFamily")
    return ClikgateMessageTheme(
      colors = colors(args, "colors"),
      darkColors = colors(args, "darkColors"),
      cornerRadius = radius(args),
      appearance = appearance(args),
      font = if (family == null) 0 else fontResource(context, family),
      // Left empty: JavaScript names weights, not font resources. The add-on reads each weight's file from the
      // font family resource itself (its <font> entries).
      fontWeights = emptyMap(),
      fontName = family,
    )
  }

  /** The colours given under [key], by the add-on's token; a token whose text isn't a colour is left out. */
  private fun colors(args: ReadableMap, key: String): Map<String, Int> {
    val given = map(args, key) ?: return emptyMap()
    val out = LinkedHashMap<String, Int>()
    for ((name, token) in TOKENS) {
      val color = string(given, name)?.let { argb(it) } ?: continue
      out[token] = color
    }
    return out
  }

  /** `#RRGGBB` or `#RRGGBBAA` (alpha last; opaque when absent) as ARGB; null for anything else. */
  fun argb(text: String): Int? {
    if ((text.length != 7 && text.length != 9) || text[0] != '#') return null
    var packed = 0L
    for (i in 1 until text.length) {
      val c = text[i]
      val digit = when (c) {
        in '0'..'9' -> c - '0'
        in 'A'..'F' -> c - 'A' + 10
        in 'a'..'f' -> c - 'a' + 10
        else -> return null
      }
      packed = (packed shl 4) or digit.toLong()
    }
    val rgb = if (text.length == 7) packed else packed shr 8
    val alpha = if (text.length == 7) 0xFFL else packed and 0xFFL
    return ((alpha shl 24) or rgb).toInt()
  }

  /** 0 to 64; 12 (the add-on's own default) when none was given. */
  private fun radius(args: ReadableMap): Float {
    if (!has(args, "cornerRadius", ReadableType.Number)) return 12f
    val value = args.getDouble("cornerRadius")
    if (value.isNaN() || value.isInfinite()) return 12f
    return value.coerceIn(0.0, 64.0).toFloat()
  }

  private fun appearance(args: ReadableMap): String = when (string(args, "appearance")) {
    "light" -> ClikgateMessageTheme.LIGHT
    "dark" -> ClikgateMessageTheme.DARK
    else -> ClikgateMessageTheme.SYSTEM
  }

  /**
   * The app's font resource named after [family] (`Inter Display` is `res/font/inter_display`): a font family
   * or one font file. 0 when the app has none of that name; the phone's own font is then used.
   */
  @Suppress("DiscouragedApi")
  private fun fontResource(context: Context, family: String): Int {
    val name = buildString {
      for (c in family.lowercase(Locale.ROOT)) append(if (c in 'a'..'z' || c in '0'..'9') c else '_')
    }
    return try {
      context.resources.getIdentifier(name, "font", context.packageName)
    } catch (t: Throwable) {
      0
    }
  }

  private fun has(args: ReadableMap, key: String, type: ReadableType): Boolean =
    args.hasKey(key) && args.getType(key) == type

  private fun string(args: ReadableMap, key: String): String? =
    if (has(args, key, ReadableType.String)) args.getString(key)?.takeIf { it.isNotEmpty() } else null

  private fun map(args: ReadableMap, key: String): ReadableMap? =
    if (has(args, key, ReadableType.Map)) args.getMap(key) else null
}
