package com.clikgate.messages.internal.safety

/**
 * Every place where message code is entered. Each call into a renderer, the layout engine, an image, an action or
 * a view callback goes through [Guard] under one of these; the fault tests break each of them in turn.
 * [reason] is reported when the failure doesn't say more itself.
 */
internal enum class GuardSite(@JvmField val reason: SkipReason) {
    // Background work
    PARSE(SkipReason.INVALID_LAYOUT),
    STYLE(SkipReason.LAYOUT_FAILED),
    MEASURE(SkipReason.LAYOUT_FAILED),
    PLAN(SkipReason.LAYOUT_FAILED),
    ASSET(SkipReason.ASSET_MISSING),
    DECODE(SkipReason.IMAGE_DECODE_FAILED),
    ACTION_CHECK(SkipReason.ACTION_UNSAFE),
    BACKGROUND(SkipReason.INTERNAL_ERROR),

    // Main thread: building and showing
    CREATE_VIEW(SkipReason.RENDER_FAILED),
    BIND_VIEW(SkipReason.RENDER_FAILED),
    MOUNT(SkipReason.RENDER_FAILED),
    PRESENT(SkipReason.RENDER_FAILED),
    ATTACH(SkipReason.RENDER_FAILED),
    DETACH(SkipReason.RENDER_FAILED),

    // Main thread: view callbacks
    VIEW_MEASURE(SkipReason.RENDER_FAILED),
    VIEW_LAYOUT(SkipReason.RENDER_FAILED),
    VIEW_DRAW(SkipReason.RENDER_FAILED),
    VIEW_TOUCH(SkipReason.RENDER_FAILED),
    VIEW_ACCESSIBILITY(SkipReason.RENDER_FAILED),
    VIEW_STATE(SkipReason.RENDER_FAILED),
    ANIMATION(SkipReason.RENDER_FAILED),
    TIMER(SkipReason.RENDER_FAILED),

    // Main thread: taps
    ACTION(SkipReason.ACTION_FAILED),

    // Callbacks from the app and the system
    LIFECYCLE(SkipReason.INTERNAL_ERROR),
    CALLBACK(SkipReason.INTERNAL_ERROR),
}
