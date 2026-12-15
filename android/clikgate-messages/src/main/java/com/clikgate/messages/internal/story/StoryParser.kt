package com.clikgate.messages.internal.story

import com.clikgate.messages.internal.layout.BlockKind
import com.clikgate.messages.internal.layout.Block
import com.clikgate.messages.internal.layout.LayoutParser
import com.clikgate.messages.internal.layout.BlockAddOn
import com.clikgate.messages.internal.layout.MessageFormat
import com.clikgate.messages.internal.layout.ParsedFrame
import com.clikgate.messages.internal.layout.ParsedMessage
import com.clikgate.messages.internal.safety.Refused
import com.clikgate.messages.internal.safety.SkipReason
import org.json.JSONArray
import org.json.JSONObject

/** One part of a story as signed: its layout (read as a full-screen message), time and colour. */
internal class StoryPartLayout(
    @JvmField val id: String,
    /** The part as a full-screen layout of its own. */
    @JvmField val content: JSONObject,
    /** 0 for the usual time. */
    @JvmField val durationMs: Long,
    /** The colour around the part's frame (ARGB), 0 when it has none of its own. */
    @JvmField val background: Int,
    @JvmField val parsed: ParsedMessage,
)

/** A story as signed: its circle's label and picture, and its parts. */
internal class StoryLayout(
    @JvmField val labelId: String,
    /** The circle's picture: an image of its own, else the first image of a part ([thumbnailPart] or the first). */
    @JvmField val thumbnailAsset: String?,
    @JvmField val thumbnailPart: String?,
    @JvmField val parts: List<StoryPartLayout>,
    /** Every part's frames as one message, for its words, pictures and goals. */
    @JvmField val parsed: ParsedMessage,
)

/**
 * Reads a story strictly, as a message's layout is read: `{"schema_version": 2, "story": {"label", "thumbnail"?},
 * "parts": [...]}` with 1 to 10 parts. Each part is checked as a full-screen layout with at most one button. A key
 * this version doesn't know, or anything out of shape, refuses the whole story.
 */
internal object StoryParser {
    private const val TOP = " schema_version story parts "
    private const val STORY = " label thumbnail "
    private const val PART = " id design_mode root dark duration_seconds background text_overflow "
    const val MIN_SECONDS = 3
    const val MAX_SECONDS = 15
    const val MAX_BUTTONS = 1

    private fun bad(): Nothing = throw Refused(SkipReason.INVALID_LAYOUT)

    fun read(content: JSONObject): StoryLayout {
        val version = (content.opt("schema_version") as? Number)?.toDouble() ?: bad()
        if (version != 2.0 && (version != 3.0 || BlockAddOn.installed == null)) throw Refused(SkipReason.SCHEMA_VERSION_UNSUPPORTED)
        LayoutParser.onlyKeys(content, TOP)
        val story = content.opt("story") as? JSONObject ?: bad()
        LayoutParser.onlyKeys(story, STORY)
        val label = LayoutParser.textId(story.opt("label"))
        var asset: String? = null
        var from: String? = null
        if (story.has("thumbnail") && !story.isNull("thumbnail")) {
            val thumbnail = story.opt("thumbnail") as? JSONObject ?: bad()
            if (thumbnail.length() != 1) bad()
            when {
                thumbnail.has("asset_id") -> asset = LayoutParser.assetId(thumbnail.opt("asset_id"))
                thumbnail.has("part") -> from = LayoutParser.id(thumbnail.opt("part"))
                else -> bad()
            }
        }
        val list = content.opt("parts") as? JSONArray ?: bad()
        if (list.length() < 1) bad()
        if (list.length() > StoryHost.MAX_PARTS) throw Refused(SkipReason.LIMIT_EXCEEDED)
        val parts = ArrayList<StoryPartLayout>()
        val frames = ArrayList<ParsedFrame>()
        val ids = HashSet<String>()
        for (i in 0 until list.length()) {
            val node = list.opt(i) as? JSONObject ?: bad()
            LayoutParser.onlyKeys(node, PART)
            val id = LayoutParser.id(node.opt("id"))
            if (!ids.add(id)) bad()
            val layout = JSONObject().put("schema_version", version.toInt())
            for (key in arrayOf("design_mode", "root", "dark", "text_overflow")) if (node.has(key)) layout.put(key, node.opt(key))
            val parsed = LayoutParser.parse(MessageFormat.FULL_SCREEN, layout, true)
            // A part without the story's optional block is a version 2 layout by itself
            if (parsed.block == null) layout.put("schema_version", 2)
            val frame = parsed.frames.single()
            if (maxOf(buttons(frame.root), buttons(frame.darkRoot)) > MAX_BUTTONS) throw Refused(SkipReason.LIMIT_EXCEEDED)
            val seconds = if (node.isNull("duration_seconds")) 0 else {
                val n = node.opt("duration_seconds") as? Number ?: bad()
                if (n.toDouble() != Math.floor(n.toDouble()) || n.toInt() !in MIN_SECONDS..MAX_SECONDS) bad()
                n.toInt()
            }
            val background = if (node.isNull("background")) 0 else LayoutParser.hex(node.opt("background")) ?: bad()
            parts.add(StoryPartLayout(id, layout, seconds * 1000L, background, parsed))
            frames.add(ParsedFrame(id, frame.mode, frame.root, frame.darkRoot, null, false, 0, 0, null, background))
        }
        if (from != null && from !in ids) bad()
        val all = ParsedMessage(MessageFormat.FULL_SCREEN, frames, parts[0].parsed.dismiss, false, null).also { it.version = version.toInt() }
        // L88: a story holds at most one optional block, in whichever part, and never a reveal
        BlockAddOn.installed?.check(MessageFormat.FULL_SCREEN, all, true)
        if (version == 3.0 && all.block == null) bad()
        return StoryLayout(label, asset, from, parts, all)
    }

    private fun buttons(b: Block?): Int = if (b == null) 0 else (if (b.kind == BlockKind.BUTTON) 1 else 0) + b.children.sumOf { buttons(it) }
}
