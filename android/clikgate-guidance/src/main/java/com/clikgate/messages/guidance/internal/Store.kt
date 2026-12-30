package com.clikgate.messages.guidance.internal

import android.content.Context
import com.clikgate.messages.internal.safety.SmallFiles
import java.io.File
import org.json.JSONObject

/**
 * What the add-on keeps on the phone, in the app's no-backup folder: the last guidance list as it came (each entry
 * checked again before use), what its signatures' check remembers, and when the add-on last told Clikgate it is in
 * the app. Nothing about the person. Callers hold [lock].
 */
internal class Store(context: Context) {
    val lock = Any()
    val root = File(context.applicationContext.noBackupFilesDir, "clikgate_guidance")
    val reportFile = File(root, "report.json")
    val manifestFile = File(root, "manifest.json")

    fun read(file: File, max: Long): JSONObject? = try {
        SmallFiles.text(file, max)?.let { JSONObject(it) }
    } catch (_: Throwable) {
        null
    }

    fun write(file: File, o: JSONObject) {
        root.mkdirs()
        SmallFiles.write(file, o.toString().toByteArray(Charsets.UTF_8), sync = false)
    }
}
