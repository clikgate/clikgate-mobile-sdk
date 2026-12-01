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
 * (0 to 64), `appearance` (`light`, `dark` or `system`), `fontFamily`, and the names of the font's files to look
 * for in the app's assets: `fontFiles` (the ones the app named) or `fontLookup` (the names the family's files
 * usually have). Every key may be missing; a value of the wrong type or form is left out, and nothing here
 * throws.
 */
internal object ThemeBridge {
  /** The folder of the app's assets where a React Native app keeps its fonts. */
  private const val FONTS = "fonts"

  /** The font files in that folder, by their names as names are compared. Read once: an app's assets don't change. */
  @Volatile
  private var fontsThere: Map<String, String>? = null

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
    val family = string(args, "fontFamily")
    // The font, in this order: the files the app named; a font resource of the family's name; the files in the
    // app's assets that are named after the family. A React Native app usually keeps its fonts as such files
    val named = fontFiles(context, map(args, "fontFiles"))
    val resource = if (family == null || named.isNotEmpty()) 0 else fontResource(context, family)
    val files = if (named.isNotEmpty() || resource != 0) named else fontFiles(context, map(args, "fontLookup"))
    EngageHooks.fontFiles(files, if (files.isEmpty()) null else family)
    ClikgateMessages.setTheme(theme(args, family, resource))
  }

  private fun theme(args: ReadableMap, family: String?, font: Int): ClikgateMessageTheme = ClikgateMessageTheme(
    colors = colors(args, "colors"),
    darkColors = colors(args, "darkColors"),
    cornerRadius = radius(args),
    appearance = appearance(args),
    font = font,
    // Left empty: JavaScript names weights, not font resources. The add-on reads each weight's file from the
    // font family resource itself (its <font> entries), or takes the files of [apply].
    fontWeights = emptyMap(),
    fontName = family,
  )

  /**
   * The app's font files for the names JavaScript gives: for each weight (100 to 900) the names to look for, in
   * order, each as names are compared. The first one that is a file in the app's fonts folder is that weight's
   * file, as a path inside the app's assets. Empty when nothing was asked for or nothing is there.
   */
  private fun fontFiles(context: Context, wanted: ReadableMap?): Map<Int, String> {
    if (wanted == null) return emptyMap()
    return try {
      val there = fontsThere ?: index(context.assets.list(FONTS) ?: emptyArray()).also { fontsThere = it }
      pick(there) { weight -> names(wanted, weight.toString()) }
    } catch (t: Throwable) {
      emptyMap()
    }
  }

  /**
   * The font files among [files] (`.ttf` and `.otf`), by their names as names are compared: without the
   * ending, in lower case, letters and digits only. Of two files with the same such name, the first in the
   * alphabet counts.
   */
  internal fun index(files: Array<String>): Map<String, String> {
    val out = HashMap<String, String>()
    for (file in files.sortedArray()) {
      val dot = file.lastIndexOf('.')
      if (dot <= 0) continue
      val ending = file.substring(dot + 1).lowercase(Locale.ROOT)
      if (ending != "ttf" && ending != "otf") continue
      val key = buildString {
        for (c in file.substring(0, dot).lowercase(Locale.ROOT)) if (c in 'a'..'z' || c in '0'..'9') append(c)
      }
      if (key.isNotEmpty() && !out.containsKey(key)) out[key] = file
    }
    return out
  }

  /** For each weight from 100 to 900, the first of the names [wanted] gives for it that is a file in [there]. */
  internal fun pick(there: Map<String, String>, wanted: (Int) -> List<String>): Map<Int, String> {
    val out = LinkedHashMap<Int, String>()
    for (weight in 100..900 step 100) {
      for (name in wanted(weight)) {
        val file = there[name] ?: continue
        out[weight] = "$FONTS/$file"
        break
      }
    }
    return out
  }

  /** The names under [key], as text; at most twenty. */
  private fun names(wanted: ReadableMap, key: String): List<String> {
    if (!has(wanted, key, ReadableType.Array)) return emptyList()
    val list = wanted.getArray(key) ?: return emptyList()
    val out = ArrayList<String>()
    for (i in 0 until minOf(list.size(), 20)) {
      if (list.getType(i) != ReadableType.String) continue
      // (Some React Native versions say this can be null, others that it can't)
      val name: String? = list.getString(i)
      if (name != null) out.add(name)
    }
    return out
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
