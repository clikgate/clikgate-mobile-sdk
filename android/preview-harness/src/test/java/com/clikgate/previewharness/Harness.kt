package com.clikgate.previewharness

import android.app.Activity
import android.os.Looper
import android.view.View
import android.view.ViewGroup
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.requiredSize
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.viewinterop.AndroidView
import androidx.test.core.app.ApplicationProvider
import com.clikgate.messages.preview.ClikgatePreview
import java.io.File
import java.util.Properties
import kotlin.system.exitProcess
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Test
import org.junit.runner.JUnitCore
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/** `describe` and `render --jobs <batch>`, the preview service's harness protocol (version 2). */
object HarnessMain {
    fun properties(): Properties = Properties().also { p ->
        HarnessMain::class.java.classLoader!!.getResourceAsStream("clikgate-preview-harness.properties")?.use { p.load(it) }
    }

    @JvmStatic
    fun main(args: Array<String>) {
        when (args.firstOrNull()) {
            "describe" -> {
                // Outside Robolectric there is no Android (not even org.json): plain text
                val p = properties()
                println(
                    "{\"protocol\": ${ClikgatePreview.PROTOCOL}, \"platform\": \"android\", \"variants\": [\"views\", \"compose\"], " +
                        "\"device_families\": [\"android\"], \"renderer_version\": \"${p.getProperty("renderer_version", "unknown")}\", " +
                        "\"sdk_version\": \"${p.getProperty("sdk_version", "unknown")}\", \"max_batch\": 32}",
                )
                exitProcess(0)
            }
            "render" -> {
                val at = args.indexOf("--jobs")
                val batch = args.getOrNull(at + 1)
                if (at < 0 || batch == null || !File(batch).isDirectory) {
                    System.err.println("usage: render --jobs <batch folder>")
                    exitProcess(2)
                }
                System.setProperty(RenderJobs.BATCH, File(batch).absolutePath)
                System.setProperty("robolectric.graphicsMode", "NATIVE")
                val result = JUnitCore.runClasses(RenderJobs::class.java)
                for (f in result.failures) System.err.println(f.trace)
                exitProcess(if (result.wasSuccessful()) 0 else 1)
            }
            else -> {
                System.err.println("usage: describe | render --jobs <batch folder>")
                exitProcess(2)
            }
        }
    }
}

/**
 * Draws every job of the batch named by the [BATCH] system property. Each job's picture is the SDK's own views for
 * the "views" variant, and the same views hosted by Jetpack Compose (the SDK's Compose layer does the same) for the
 * "compose" variant. A job that breaks writes `error.json`; the batch goes on.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class RenderJobs {
    @Test
    fun render() {
        val batch = System.getProperty(BATCH) ?: return
        val folders = File(batch).listFiles()?.filter { File(it, "job.json").isFile }?.sortedBy { it.name } ?: return
        for (folder in folders) {
            val out = File(folder, "out")
            out.mkdirs()
            try {
                one(folder, out)
            } catch (t: Throwable) {
                File(out, "result.json").delete()
                File(out, "error.json").writeText(
                    JSONObject().put("reason", "renderer_error").put("detail", (t.javaClass.simpleName + ": " + (t.message ?: "")).take(300))
                        .put("retryable", false).toString(),
                )
            }
        }
    }

    private fun one(folder: File, out: File) {
        val job = JSONObject(File(folder, "job.json").readText())
        val device = job.getJSONObject("device")
        val case = job.getJSONObject("case")
        val density = device.getDouble("density")
        val dark = case.optString("appearance") == "dark"
        val wDp = Math.ceil(device.getDouble("pixel_width") / density).toInt()
        val hDp = Math.ceil(device.getDouble("pixel_height") / density).toInt()
        RuntimeEnvironment.setQualifiers("w${wDp}dp-h${hDp}dp-" + (if (dark) "night" else "notnight") + "-${Math.round(density * 160)}dpi")
        val variant = case.optString("variant", "views")
        val props = HarnessMain.properties()
        val renderer = JSONObject().put("platform", "android").put("variant", variant).put("version", props.getProperty("renderer_version", "unknown"))
        val context = ApplicationProvider.getApplicationContext<android.app.Application>()
        if (System.getenv("CLIKGATE_HARNESS_DEBUG") != null) {
            for (f in File(folder, "files").listFiles().orEmpty().filter { it.name.endsWith(".png") }) {
                val o = android.graphics.BitmapFactory.Options().also { it.inJustDecodeBounds = true }
                android.graphics.BitmapFactory.decodeFile(f.path, o)
                val full = try { android.graphics.BitmapFactory.decodeFile(f.path)?.width } catch (t: Throwable) { t.toString() }
                System.err.println("debug ${f.name}: ${o.outWidth}x${o.outHeight} ${o.outMimeType} full=$full")
            }
        }
        val scene = ClikgatePreview.scene(context, folder)
        val result = JSONObject().put("protocol", ClikgatePreview.PROTOCOL).put("job_id", job.getString("job_id")).put("renderer", renderer)
        try {
            val skipped = scene.skipped
            if (skipped != null) {
                result.put("status", "skipped").put("skip_reason", skipped).put("frames", JSONArray())
            } else {
                val frames = JSONArray()
                for (i in 0 until scene.frames) {
                    val root = scene.root(i)
                    val drawn = if (variant == "compose") compose(root, scene.widthPx, scene.heightPx) else views(root, scene.widthPx, scene.heightPx)
                    scene.png(i, drawn, File(out, "frame-$i.png"))
                    frames.put(scene.frame(i, drawn).put("png", "frame-$i.png"))
                    (drawn.parent as? ViewGroup)?.removeView(drawn)
                    (root.parent as? ViewGroup)?.removeView(root)
                }
                result.put("status", "rendered").put("frames", frames)
            }
        } finally {
            scene.close()
            // What the renderer left for the main thread's next turn (a skipped message's images are given back there)
            shadowOf(Looper.getMainLooper()).idle()
        }
        File(out, "result.json").writeText(result.toString())
    }

    /** The SDK's views at the phone's size, laid out as the phone would. */
    private fun views(root: View, w: Int, h: Int): View {
        val activity = Robolectric.buildActivity(Activity::class.java).setup().get()
        activity.setContentView(root, ViewGroup.LayoutParams(w, h))
        exact(root, w, h)
        return root
    }

    /** The same views hosted by Compose (an AndroidView in a composition, as the SDK's ClikgatePlace does). */
    private fun compose(root: View, w: Int, h: Int): View {
        val controller = Robolectric.buildActivity(ComponentActivity::class.java)
        val activity = controller.get()
        activity.setContent {
            val d = LocalDensity.current
            Box(Modifier.requiredSize(with(d) { w.toDp() }, with(d) { h.toDp() })) {
                AndroidView(factory = { root }, modifier = Modifier.requiredSize(with(d) { w.toDp() }, with(d) { h.toDp() }))
            }
        }
        controller.setup()
        shadowOf(Looper.getMainLooper()).idle()
        val host = activity.findViewById<ViewGroup>(android.R.id.content).getChildAt(0)
        exact(host, w, h)
        shadowOf(Looper.getMainLooper()).idle()
        exact(host, w, h)
        return host
    }

    private fun exact(v: View, w: Int, h: Int) {
        v.measure(View.MeasureSpec.makeMeasureSpec(w, View.MeasureSpec.EXACTLY), View.MeasureSpec.makeMeasureSpec(h, View.MeasureSpec.EXACTLY))
        v.layout(0, 0, w, h)
    }

    companion object {
        const val BATCH = "clikgate.preview.jobs"
    }
}
