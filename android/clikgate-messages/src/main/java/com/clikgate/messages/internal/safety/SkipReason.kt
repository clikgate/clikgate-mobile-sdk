package com.clikgate.messages.internal.safety

/**
 * Why a message wasn't shown (or was taken down): the `reason` of an `inapp_render_skipped` event.
 * Codes are lowercase letters, digits and `_`, at most 40 characters, and the same on every platform.
 *
 * Not reasons (nothing is reported): not in the audience, a limit reached, a quiet screen, outside the schedule,
 * no translation, an image still downloading.
 */
internal enum class SkipReason {
    // The message itself: the same on every phone
    /** The layout's `schema_version` is newer than this SDK draws. */
    SCHEMA_VERSION_UNSUPPORTED,
    /** A block type, a field, a style, an icon or an action type this SDK doesn't know. Nothing is half-drawn. */
    UNKNOWN_BLOCK,
    /** A question or a reveal, which only an app with the blocks add-on draws (the block's type is the detail). */
    BLOCK_NOT_DRAWN,
    UNKNOWN_FIELD,
    UNKNOWN_STYLE,
    UNKNOWN_ICON,
    UNKNOWN_ACTION,
    /** The layout isn't a valid layout description (a wrong type, a missing part, a value out of range). */
    INVALID_LAYOUT,
    /** More blocks, nesting, buttons, images, slides or text than a message may have. */
    LIMIT_EXCEEDED,
    /**
     * The shared size limits every renderer refuses by (L9), one reason each: a picture with a side of 0, a block's
     * text over 2,000 letters, a block of more than 200 lines, a frame over 4,000 units, a box edge outside -360 to
     * 4,360.
     */
    IMAGE_SIZE,
    TEXT_TOO_LONG,
    TOO_MANY_LINES,
    FRAME_TOO_TALL,
    BOX_OUT_OF_BOUNDS,
    /** A text has no words in the language chosen. */
    TEXT_MISSING,
    /** A button would open something a message may not open (a scheme, a domain, an address form). */
    ACTION_UNSAFE,
    /** A button's target isn't there in this app version (a link the app doesn't handle, an action it didn't register). */
    ACTION_UNAVAILABLE,
    /** Carrying out a checked action failed (the app's own handler threw, the system refused). */
    ACTION_FAILED,

    // Its images
    /** An image isn't in the store when the message is about to show. */
    ASSET_MISSING,
    /** An image doesn't match its checksum (it is deleted and fetched again). */
    ASSET_CORRUPT,
    /** The images of live messages fill the store: this message waits. */
    ASSET_STORE_FULL,
    IMAGE_DECODE_FAILED,
    /** An image file, or its picture, is larger than a message image may be. */
    IMAGE_TOO_LARGE,
    /** Not a PNG, JPEG or WebP still image. */
    IMAGE_FORMAT_UNSUPPORTED,

    // The phone, right now: tried again later
    /** The images don't fit the memory a message may use, or the phone said memory is low. */
    MEMORY_LOW,
    /** An allocation failed while message code ran (and was caught). */
    OUT_OF_MEMORY,
    /** Getting the message ready didn't finish in time (the phone was too busy). */
    PREPARE_TIMEOUT,

    // The renderer
    /** Planning the layout needed more running time than a layout may take. */
    LAYOUT_TIMEOUT,
    LAYOUT_FAILED,
    RENDER_FAILED,
    /** Message code held the main thread longer than a frame may be blocked. */
    RENDER_TIMEOUT,
    /** The screen in front has nowhere to put a pop-up message. */
    HOST_UNAVAILABLE,

    // The module protecting the app
    /** The app closed while this message was being drawn, the launch before. */
    PREVIOUS_CRASH,
    /** Repeated failures: nothing more is drawn until the next launch. */
    CIRCUIT_OPEN,
    INTERNAL_ERROR,

    /**
     * The message isn't one the organisation's own signing service signed for this app, mode and time: no built-in
     * key signed it, it was changed, its key was revoked, it is for another app or mode, it has ended, or a newer
     * version of it has already been seen.
     */
    SIGNATURE_INVALID;

    /** What is sent: the name in small letters (pinned, value by value, by the tests). */
    @JvmField
    val code: String = name.lowercase(java.util.Locale.ROOT)
}
