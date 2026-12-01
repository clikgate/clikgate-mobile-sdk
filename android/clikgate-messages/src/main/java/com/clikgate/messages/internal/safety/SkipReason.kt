package com.clikgate.messages.internal.safety

/**
 * Why a message wasn't shown (or was taken down): the `reason` of an `inapp_render_skipped` event.
 * Codes are lowercase letters, digits and `_`, at most 40 characters, and the same on every platform.
 *
 * Not reasons (nothing is reported): not in the audience, a limit reached, a quiet screen, outside the schedule,
 * no translation, an image still downloading.
 */
internal enum class SkipReason(@JvmField val code: String) {
    // The message itself: the same on every phone
    /** The layout's `schema_version` is newer than this SDK draws. */
    SCHEMA_VERSION_UNSUPPORTED("schema_version_unsupported"),
    /** A block type, a field, a style, an icon or an action type this SDK doesn't know. Nothing is half-drawn. */
    UNKNOWN_BLOCK("unknown_block"),
    UNKNOWN_FIELD("unknown_field"),
    UNKNOWN_STYLE("unknown_style"),
    UNKNOWN_ICON("unknown_icon"),
    UNKNOWN_ACTION("unknown_action"),
    /** The layout isn't a valid layout description (a wrong type, a missing part, a value out of range). */
    INVALID_LAYOUT("invalid_layout"),
    /** More blocks, nesting, buttons, images, slides or text than a message may have. */
    LIMIT_EXCEEDED("limit_exceeded"),
    /** A text has no words in the language chosen. */
    TEXT_MISSING("text_missing"),
    /** A button would open something a message may not open (a scheme, a domain, an address form). */
    ACTION_UNSAFE("action_unsafe"),
    /** A button's target isn't there in this app version (a link the app doesn't handle, an action it didn't register). */
    ACTION_UNAVAILABLE("action_unavailable"),
    /** Carrying out a checked action failed (the app's own handler threw, the system refused). */
    ACTION_FAILED("action_failed"),

    // Its images
    /** An image isn't in the store when the message is about to show. */
    ASSET_MISSING("asset_missing"),
    /** An image doesn't match its checksum (it is deleted and fetched again). */
    ASSET_CORRUPT("asset_corrupt"),
    /** The images of live messages fill the store: this message waits. */
    ASSET_STORE_FULL("asset_store_full"),
    IMAGE_DECODE_FAILED("image_decode_failed"),
    /** An image file, or its picture, is larger than a message image may be. */
    IMAGE_TOO_LARGE("image_too_large"),
    /** Not a PNG, JPEG or WebP still image. */
    IMAGE_FORMAT_UNSUPPORTED("image_format_unsupported"),

    // The phone, right now: tried again later
    /** The images don't fit the memory a message may use, or the phone said memory is low. */
    MEMORY_LOW("memory_low"),
    /** An allocation failed while message code ran (and was caught). */
    OUT_OF_MEMORY("out_of_memory"),
    /** Getting the message ready didn't finish in time (the phone was too busy). */
    PREPARE_TIMEOUT("prepare_timeout"),

    // The renderer
    /** Planning the layout needed more running time than a layout may take. */
    LAYOUT_TIMEOUT("layout_timeout"),
    LAYOUT_FAILED("layout_failed"),
    RENDER_FAILED("render_failed"),
    /** Message code held the main thread longer than a frame may be blocked. */
    RENDER_TIMEOUT("render_timeout"),
    /** The screen in front has nowhere to put a pop-up message. */
    HOST_UNAVAILABLE("host_unavailable"),

    // The module protecting the app
    /** The app closed while this message was being drawn, the launch before. */
    PREVIOUS_CRASH("previous_crash"),
    /** Repeated failures: nothing more is drawn until the next launch. */
    CIRCUIT_OPEN("circuit_open"),
    INTERNAL_ERROR("internal_error"),

    /**
     * The message isn't one the organisation's own signing service signed for this app, mode and time: no built-in
     * key signed it, it was changed, its key was revoked, it is for another app or mode, it has ended, or a newer
     * version of it has already been seen.
     */
    SIGNATURE_INVALID("signature_invalid"),
}
