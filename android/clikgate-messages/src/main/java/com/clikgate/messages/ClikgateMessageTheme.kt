package com.clikgate.messages

import android.annotation.TargetApi
import android.content.Context
import android.graphics.Typeface
import android.os.Build
import com.clikgate.messages.internal.safety.SmallFiles
import java.io.File
import java.io.InputStream
import org.xmlpull.v1.XmlPullParser

/**
 * Your app's look, used by every "Match my app" message: its colours (light and dark), corner radius, appearance
 * and font. Every message, whatever its design mode, is drawn with your app's font, each weight with exactly that
 * weight's file (no made-up bold).
 *
 * ```kotlin
 * ClikgateMessages.setTheme(
 *     ClikgateMessageTheme(
 *         colors = mapOf(ClikgateMessageTheme.PRIMARY to 0xFF0B5FFF.toInt(), ClikgateMessageTheme.TEXT to 0xFF111111.toInt()),
 *         darkColors = mapOf(ClikgateMessageTheme.SURFACE to 0xFF121212.toInt()),
 *         cornerRadius = 16f,
 *         font = R.font.inter,           // a font family (res/font/inter.xml) or one font file
 *         fontName = "Inter",
 *     ),
 * )
 * ```
 *
 * @param colors colours by token ([PRIMARY], [SECONDARY], [SURFACE], [TEXT], [ACCENT], [ON_PRIMARY], [MUTED]),
 *   as ARGB. Tokens you leave out keep a neutral default.
 * @param darkColors the same tokens in dark mode. Your primary, secondary and accent colours are used in dark mode
 *   too unless you give them here. When your primary is used that way, the text on it (on primary) goes with it,
 *   unless you give a dark primary or a dark on primary here.
 * @param cornerRadius in dp, 0 to 64.
 * @param appearance [LIGHT], [DARK] or [SYSTEM] (follows the phone's dark theme).
 * @param font a font family resource (`res/font/inter.xml`: its `<font>` entries give each weight's file), or a single
 *   font file resource. 0: the phone's own font.
 * @param fontWeights weight (100 to 900) to the font resource of exactly that weight, to confirm or correct what
 *   the SDK reads from [font].
 * @param fontName the font's name as Clikgate shows it (for example `Inter`). Defaults to the resource's name.
 */
public class ClikgateMessageTheme @JvmOverloads constructor(
    public val colors: Map<String, Int> = emptyMap(),
    public val darkColors: Map<String, Int> = emptyMap(),
    public val cornerRadius: Float = 12f,
    public val appearance: String = SYSTEM,
    public val font: Int = 0,
    public val fontWeights: Map<Int, Int> = emptyMap(),
    public val fontName: String? = null,
) {
    internal val corner: Float get() = if (cornerRadius.isNaN()) 12f else cornerRadius.coerceIn(0f, 64f)

    internal val mode: Int get() = when (appearance) {
        LIGHT -> 0
        DARK -> 1
        else -> 2
    }

    /** Each weight's typeface, from exactly its file; null for the phone's own font. Off the main thread. */
    internal fun faces(context: Context): Map<Int, Typeface>? {
        val out = java.util.TreeMap<Int, Typeface>()
        if (font != 0) {
            try {
                val parser = context.resources.getXml(font)
                try {
                    while (parser.next() != XmlPullParser.END_DOCUMENT) {
                        if (parser.eventType != XmlPullParser.START_TAG || parser.name != "font") continue
                        var weight = 400
                        var file = 0
                        var italic = false
                        for (i in 0 until parser.attributeCount) {
                            when (parser.getAttributeName(i)) {
                                "fontWeight" -> weight = parser.getAttributeIntValue(i, 400)
                                "font" -> file = parser.getAttributeResourceValue(i, 0)
                                "fontStyle" -> italic = parser.getAttributeIntValue(i, 0) == 1
                            }
                        }
                        if (file != 0 && !italic && weight in 100..900) load(context, file)?.let { out[weight] = it }
                    }
                } finally {
                    // The parser holds a block of the app's resources until it is closed
                    parser.close()
                }
            } catch (_: Throwable) {
                // Not a family: one font file, of its own weight
                load(context, font)?.let { tf -> out[if (Build.VERSION.SDK_INT >= 28) tf.weight else if (tf.isBold) 700 else 400] = tf }
            }
        }
        for ((weight, res) in fontWeights) if (weight in 100..900 && weight % 100 == 0) load(context, res)?.let { out[weight] = it }
        return out.ifEmpty { null }
    }

    /** The typeface of one font file resource, read by the platform itself. Null when it isn't a font. */
    private fun load(context: Context, res: Int): Typeface? = load(context, res, Build.VERSION.SDK_INT)

    internal fun load(context: Context, res: Int, sdk: Int): Typeface? = try {
        if (sdk >= 26) Api26.font(context, res) else copied(File(context.cacheDir, ".clikgate_font_$res")) { context.resources.openRawResource(res) }
    } catch (_: Throwable) {
        null
    }

    /**
     * Before Android 8 the platform reads a font from a file only: what [open] gives is copied out to [copy] for
     * the moment it is read (a little at a time: a font can be several megabytes), and the copy is removed again.
     * Null when it isn't a font; throws when it can't be copied.
     */
    internal fun copied(copy: File, open: () -> InputStream): Typeface? = try {
        open().use { SmallFiles.copy(it, copy) }
        Typeface.createFromFile(copy).takeIf { it !== Typeface.DEFAULT }
    } finally {
        copy.delete()
    }

    @TargetApi(26)
    private object Api26 {
        fun font(context: Context, res: Int): Typeface = context.resources.getFont(res)
    }

    internal fun name(context: Context): String? = fontName ?: if (font == 0) null else try {
        context.resources.getResourceEntryName(font)
    } catch (_: Throwable) {
        null
    }

    public companion object {
        public const val PRIMARY: String = "primary"
        public const val SECONDARY: String = "secondary"
        public const val SURFACE: String = "surface"
        public const val TEXT: String = "text"
        public const val ACCENT: String = "accent"
        /** Text and icons on the primary colour. */
        public const val ON_PRIMARY: String = "on_primary"
        /** Secondary text, dividers and the empty part of progress bars. */
        public const val MUTED: String = "muted"
        public const val LIGHT: String = "light"
        public const val DARK: String = "dark"
        public const val SYSTEM: String = "system"
    }
}
