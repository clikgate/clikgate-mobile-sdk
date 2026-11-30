package com.clikgate.messages.preview

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Rect
import android.graphics.Typeface
import android.os.Build
import android.view.View
import com.clikgate.ClikgateInternalApi
import com.clikgate.messages.internal.blocks.Blocks
import com.clikgate.messages.internal.blocks.Chrome
import com.clikgate.messages.internal.blocks.Fonts
import com.clikgate.messages.internal.gate.ActionPolicy
import com.clikgate.messages.internal.gate.LinkTarget
import com.clikgate.messages.internal.host.OverlayFrameView
import com.clikgate.messages.internal.image.ImageMemory
import com.clikgate.messages.internal.layout.BlockComponents
import com.clikgate.messages.internal.layout.CarouselSettings
import com.clikgate.messages.internal.layout.FramePlan
import com.clikgate.messages.internal.layout.ImageSource
import com.clikgate.messages.internal.layout.IsoTime
import com.clikgate.messages.internal.layout.LayoutEngine
import com.clikgate.messages.internal.layout.MessageFormat
import com.clikgate.messages.internal.layout.RenderEnvironment
import com.clikgate.messages.internal.layout.RenderInput
import com.clikgate.messages.internal.manifest.Languages
import com.clikgate.messages.internal.manifest.Manifest
import com.clikgate.messages.internal.runtime.BoxReport
import com.clikgate.messages.internal.runtime.PreviewRenderer
import com.clikgate.messages.internal.runtime.PreviewResult
import com.clikgate.messages.internal.runtime.Prepared
import com.clikgate.messages.internal.runtime.ReportedBox
import com.clikgate.messages.internal.theme.AppTheme
import com.clikgate.messages.internal.theme.RenderExtras
import com.clikgate.messages.internal.theme.Styles
import com.clikgate.messages.internal.view.GuardedGroup
import com.clikgate.messages.internal.view.Mounter
import java.io.File
import java.io.FileOutputStream
import org.json.JSONArray
import org.json.JSONObject

/**
 * For Clikgate's preview service only (its Android harness): draws one render job with exactly the code a phone
 * runs (the parser, the action check, the layout engine, the decoder, the block components, the formats' views
 * and controls) and reads back what was drawn. Not for apps.
 */
@ClikgateInternalApi
public object ClikgatePreview {
    public const val PROTOCOL: Int = 2

    /** The job in [folder] (`job.json`, `files/`), laid out and built for its phone. Main thread. */
    @JvmStatic
    public fun scene(context: Context, folder: File): PreviewScene {
        val job = JSONObject(File(folder, "job.json").readText())
        val device = job.getJSONObject("device")
        val case = job.getJSONObject("case")
        val d = device.getDouble("density").toFloat()
        val format = MessageFormat.of(job.getString("format")) ?: MessageFormat.INLINE_CARD
        val layout = job.getJSONObject("layout")
        val values = HashMap<String, String>()
        job.optJSONObject("values")?.let { v -> for (k in v.keys()) values[k] = v.optString(k) }
        val texts = HashMap<String, String>()
        job.optJSONObject("texts")?.let { t -> for (k in t.keys()) texts[k] = Languages.fill(t.optString(k), values, null) }
        // An image's description isn't drawn: one the job doesn't give is empty, as on a phone
        altIds(layout, texts)
        val images = HashMap<String, ImageSource>()
        job.optJSONObject("images")?.let { all ->
            for (id in all.keys()) {
                val i = all.getJSONObject(id)
                images[id] = ImageSource(File(folder, "files/" + i.getString("name")), i.getString("sha256"), i.getDouble("width").toFloat(), i.getDouble("height").toFloat())
            }
        }
        val theme = AppTheme()
        job.optJSONObject("theme")?.let { t ->
            theme.set(argb(t.optJSONObject("colors")), argb(t.optJSONObject("dark_colors") ?: t.optJSONObject("colors_dark")))
            if (t.has("corner_radius") && !t.isNull("corner_radius")) theme.corner = t.getDouble("corner_radius").toFloat()
        }
        Fonts.faces = fonts(job.optJSONObject("font"), folder)
        val scale = case.getDouble("text_scale").toFloat()
        val safeTop = Math.round(device.optDouble("safe_top", 0.0).toFloat() * d)
        val safeBottom = Math.round(device.optDouble("safe_bottom", 0.0).toFloat() * d)
        val w = device.getInt("pixel_width")
        val h = device.getInt("pixel_height")
        val avail = Math.round(job.getDouble("available_width").toFloat() * d)
        val goals = HashSet(Manifest.strings(job.optJSONArray("progress_done")))
        val env = RenderEnvironment(
            avail, d, scale, scale, case.optString("direction") == "rtl", case.optString("appearance") == "dark",
            IsoTime.parse(job.optString("clock")) ?: 0L, RenderExtras.of(layout, goals),
            0,
        )
        val components = BlockComponents()
        Blocks.registerInto(components)
        val input = RenderInput(format, layout, texts, images, policy(layout), env)
        val result = PreviewRenderer.render(context, input, LayoutEngine(components, Styles { theme }), Mounter(components), ImageMemory(256L shl 20, false))
        return PreviewScene(context, format, input, result, w, h, safeTop, safeBottom, d)
    }

    private fun altIds(o: Any?, texts: HashMap<String, String>) {
        when (o) {
            is JSONObject -> {
                if (o.optString("type") == "image") (o.opt("alt") as? String)?.let { if (it !in texts) texts[it] = "" }
                for (k in o.keys()) altIds(o.opt(k), texts)
            }
            is JSONArray -> for (i in 0 until o.length()) altIds(o.opt(i), texts)
        }
    }

    private fun argb(o: JSONObject?): Map<String, Int> {
        val out = HashMap<String, Int>()
        if (o != null) for (k in o.keys()) {
            val s = o.optString(k)
            if (s.length == 7 || s.length == 9) {
                val v = java.lang.Long.parseLong(s.substring(1), 16)
                out[k] = if (s.length == 7) (0xFF000000L or v).toInt() else (((v and 0xFF) shl 24) or (v ushr 8)).toInt()
            }
        }
        return out
    }

    /** Each weight drawn with exactly its file (a variable file at its weight); null: the phone's own font. */
    private fun fonts(font: JSONObject?, folder: File): Map<Int, Typeface>? {
        if (font == null || font.optString("source") == "system") return null
        val files = font.optJSONArray("files") ?: return null
        val out = HashMap<Int, Typeface>()
        for (i in 0 until files.length()) {
            val f = files.getJSONObject(i)
            val weight = f.getInt("weight")
            val file = File(folder, "files/" + f.getString("name"))
            val tf = if (Build.VERSION.SDK_INT >= 26) {
                val b = Typeface.Builder(file).setWeight(weight).setItalic(false)
                f.optJSONObject("variation")?.let { v -> b.setFontVariationSettings(v.keys().asSequence().joinToString(",") { "'$it' ${v.getDouble(it)}" }) }
                b.build()
            } else {
                Typeface.createFromFile(file)
            }
            if (tf != null) out[weight] = tf
        }
        return out.ifEmpty { null }
    }

    /** Every action of the layout as this app would have it: its custom actions registered, its links active. */
    private fun policy(layout: JSONObject): ActionPolicy {
        val custom = HashSet<String>()
        val links = HashMap<String, LinkTarget>()
        fun walk(o: Any?) {
            when (o) {
                is JSONObject -> {
                    when (o.optString("type")) {
                        "custom" -> custom.add(o.optString("key"))
                        "clikgate_link" -> links[o.optString("link_id")] = LinkTarget("/", emptyMap(), null, true)
                    }
                    for (k in o.keys()) walk(o.opt(k))
                }
                is JSONArray -> for (i in 0 until o.length()) walk(o.opt(i))
            }
        }
        walk(layout)
        return ActionPolicy(null, null, null, custom, links) { true }
    }
}

/** One job, drawn: a root view per frame (the phone's size), and what each frame shows. */
@ClikgateInternalApi
public class PreviewScene internal constructor(
    private val context: Context,
    private val format: MessageFormat,
    private val input: RenderInput,
    private val result: PreviewResult,
    /** The phone's size in pixels. */
    public val widthPx: Int,
    public val heightPx: Int,
    private val safeTop: Int,
    private val safeBottom: Int,
    private val density: Float,
) {
    /** The code a phone would report in `inapp_render_skipped`, or null when the message was drawn. */
    public val skipped: String? get() = result.skipped?.code

    public val frames: Int get() = result.frames.size

    private val roots = HashMap<Int, Stage>()

    /** The picture of frame [index]: the message where its format puts it, with its controls. */
    public fun root(index: Int): View = roots.getOrPut(index) { stage(index) }

    private fun stage(index: Int): Stage {
        val stage = Stage(context)
        stage.session = result.session
        val (frame, surface) = result.frames[index]
        val x0 = (widthPx - input.env.availableWidthPx) / 2
        if (format.overlay) {
            stage.setBackgroundColor(if (input.env.dark) 0xFF121212.toInt() else 0xFFF2F2F2.toInt())
            val overlay = OverlayFrameView(context, format, result.plan!!.dismiss)
            overlay.session = result.session
            overlay.setInsets(0, safeTop, 0, safeBottom)
            val fill = frame.blocks.firstOrNull()?.style?.let { s -> if (s.gradientStops == null && s.backgroundImage == null) s.background else 0 } ?: 0
            overlay.setContent(surface, frame.widthPx, frame.heightPx, fill)
            Chrome.decorate(overlay, Prepared(result.session, input, result.plan!!, emptyMap()), {})
            stage.put(overlay, Rect(0, 0, widthPx, heightPx))
            return stage
        }
        if (format != MessageFormat.INLINE_CAROUSEL) {
            stage.put(surface, Rect(x0, safeTop, x0 + frame.widthPx, safeTop + frame.heightPx))
            return stage
        }
        // A carousel: the slide in place, the next one's edge beside it, the indicator under them
        val settings = result.plan!!.carousel ?: CarouselSettings(false, true, 5, true, "pill", false)
        val slideH = result.plan.heightPx
        val place = Stage(context)
        place.session = result.session
        place.put(surface, Rect(0, 0, frame.widthPx, slideH))
        val gap = Math.round(LayoutEngine.SLIDE_GAP_DP * density)
        val next = if (index + 1 < frames) index + 1 else if (settings.loop && frames > 1) 0 else -1
        if (settings.peek && next >= 0 && next != index) {
            val other = result.frames[next].second
            val left = frame.widthPx + gap
            place.put(other, Rect(left, 0, left + frame.widthPx, slideH))
            stage.peek = Rect(x0 + left, safeTop, x0 + input.env.availableWidthPx, safeTop + slideH)
        }
        stage.put(place, Rect(x0, safeTop, x0 + input.env.availableWidthPx, safeTop + slideH))
        Chrome.indicator(context, frames, settings) { }?.let { bar ->
            bar.onPage(index, frames)
            stage.put(bar.view, Rect(x0, safeTop + slideH, x0 + input.env.availableWidthPx, safeTop + slideH + bar.heightPx))
        }
        return stage
    }

    /** Draws frame [index] to a PNG of the phone's size (inline formats on a clear background). */
    public fun png(index: Int, view: View, file: File) {
        val bitmap = Bitmap.createBitmap(widthPx, heightPx, Bitmap.Config.ARGB_8888)
        view.draw(Canvas(bitmap))
        FileOutputStream(file).use { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }
        bitmap.recycle()
    }

    /** What frame [index] shows, in the protocol's words: every block's box after every transform, and the controls. */
    public fun frame(index: Int, root: View): JSONObject {
        val (plan, surface) = result.frames[index]
        val boxes = JSONArray()
        val reported = BoxReport.of(plan, surface, root, density)
        for ((i, box) in reported.withIndex()) boxes.put(spread(box.json(), plan, i))
        val chrome = ArrayList<ReportedBox>()
        for (id in BoxReport.chromeOf(format)) {
            val v = if (id == "\$peek") null else root.findViewWithTag<View>(id)
            if (v is Chrome.Indicator) {
                // What it draws: its dots or counter (the rest of its strip is clear)
                val r = v.drawn()
                val at = IntArray(2)
                val base = IntArray(2)
                v.getLocationInWindow(at)
                root.getLocationInWindow(base)
                val x = (at[0] - base[0] + r.left) / density
                val y = (at[1] - base[1] + r.top) / density
                chrome.add(ReportedBox(id, "chrome", x, y, r.width() / density, r.height() / density, null, 1f))
            } else if (v != null) {
                BoxReport.chrome(id, format, v, root, density)?.let { chrome.add(it) }
            }
        }
        roots[index]?.peek?.let { p ->
            chrome.add(ReportedBox("\$peek", "chrome", p.left / density, p.top / density, minOf(p.width() / density, LayoutEngine.PEEK_DP), p.height() / density, null, 1f))
        }
        for (c in chrome) boxes.put(c.json())
        return JSONObject().put("index", index).put("slide_id", plan.slideId ?: JSONObject.NULL).put("root_id", plan.rootId).put("boxes", boxes)
    }

    private fun spread(o: JSONObject, plan: FramePlan, i: Int): JSONObject {
        val shadow = o.optJSONObject("shadow") ?: return o
        val s = plan.blocks.getOrNull(i)?.style ?: return o
        shadow.put("spread", Math.round(Styles.spread(s) * plan.pxPerUnit / density * 1000.0) / 1000.0)
        return o
    }

    public fun close() {
        result.session.close()
        Fonts.faces = null
    }

    /** Puts each view at its own box. */
    private class Stage(context: Context) : GuardedGroup(context) {
        private val boxes = HashMap<View, Rect>()
        var peek: Rect? = null

        fun put(view: View, box: Rect) {
            (view.parent as? android.view.ViewGroup)?.removeView(view)
            boxes[view] = box
            addView(view)
        }

        override fun measureGuarded(widthMeasureSpec: Int, heightMeasureSpec: Int) {
            for ((v, b) in boxes) v.measure(MeasureSpec.makeMeasureSpec(b.width(), MeasureSpec.EXACTLY), MeasureSpec.makeMeasureSpec(b.height(), MeasureSpec.EXACTLY))
            setMeasuredDimension(MeasureSpec.getSize(widthMeasureSpec), MeasureSpec.getSize(heightMeasureSpec))
        }

        override fun layoutGuarded(changed: Boolean, left: Int, top: Int, right: Int, bottom: Int) {
            for ((v, b) in boxes) v.layout(b.left, b.top, b.right, b.bottom)
        }
    }
}
