/// Why a message wasn't shown (or was taken down): the `reason` of an `inapp_render_skipped` event. The codes are
/// lowercase letters, digits and `_`, at most 40 characters, and the same on every platform.
///
/// Not reasons (nothing is reported): not in the audience, a limit reached, a quiet screen, outside the schedule,
/// no translation, an image still downloading.
enum SkipReason {
  // The message itself: the same on every phone
  /// The layout's `schema_version` is newer than this package draws.
  schemaVersionUnsupported('schema_version_unsupported'),

  /// A block type, a field, a style, an icon or an action type this package doesn't know. Nothing is half-drawn.
  unknownBlock('unknown_block'),
  unknownField('unknown_field'),
  unknownStyle('unknown_style'),
  unknownIcon('unknown_icon'),
  unknownAction('unknown_action'),

  /// The layout isn't a valid layout description (a wrong type, a missing part, a value out of range).
  invalidLayout('invalid_layout'),

  /// More blocks, nesting, buttons, images, slides or text than a message may have.
  limitExceeded('limit_exceeded'),

  /// An image block's picture has a width or a height of 0 or less.
  imageSize('image_size'),

  /// A block's text or caption holds more than 2,000 code points once it is filled in and cleaned.
  textTooLong('text_too_long'),

  /// Laid out, a block's text or caption breaks into more than 200 lines.
  tooManyLines('too_many_lines'),

  /// Laid out, the message is taller than 4,000 units of its frame.
  frameTooTall('frame_too_tall'),

  /// Laid out, an edge of a box lies outside -360 to 4,360 units of its frame.
  boxOutOfBounds('box_out_of_bounds'),

  /// A text has no words in the language chosen.
  textMissing('text_missing'),

  /// A button would open something a message may not open (a scheme, a domain, an address form).
  actionUnsafe('action_unsafe'),

  /// A button's target isn't there in this app version (a custom action it didn't register, a link not signed
  /// with the message).
  actionUnavailable('action_unavailable'),

  /// Carrying out a checked action failed (the app's own handler threw, nothing on the phone opened it).
  actionFailed('action_failed'),

  // Its images
  /// An image isn't in the store when the message is about to show.
  assetMissing('asset_missing'),

  /// An image doesn't match its checksum (it is deleted and fetched again).
  assetCorrupt('asset_corrupt'),

  /// The images of live messages fill the store: this message waits.
  assetStoreFull('asset_store_full'),
  imageDecodeFailed('image_decode_failed'),

  /// An image file, or its picture, is larger than a message image may be.
  imageTooLarge('image_too_large'),

  /// Not a PNG, JPEG or WebP still image.
  imageFormatUnsupported('image_format_unsupported'),

  // The phone, right now: tried again later
  /// The images don't fit the memory a message may use, or the phone said memory is low.
  memoryLow('memory_low'),

  /// An allocation failed while message code ran (and was caught).
  outOfMemory('out_of_memory'),

  /// Getting the message ready didn't finish in time (the phone was too busy).
  prepareTimeout('prepare_timeout'),

  // The renderer
  /// Planning the layout needed more time than a layout may take.
  layoutTimeout('layout_timeout'),
  layoutFailed('layout_failed'),
  renderFailed('render_failed'),

  /// Message code held the screen longer than a frame may be blocked.
  renderTimeout('render_timeout'),

  /// Nothing in the app can hold a pop-up message (no host widget in the tree).
  hostUnavailable('host_unavailable'),

  // The package protecting the app
  /// The app closed while this message was being drawn, the launch before.
  previousCrash('previous_crash'),

  /// Repeated failures: nothing more is drawn until the next launch.
  circuitOpen('circuit_open'),
  internalError('internal_error'),

  /// The message isn't one the organisation's own signing service signed for this app, mode and time. The event's
  /// `detail` says which check failed.
  signatureInvalid('signature_invalid'),

  /// The layout holds an optional block (a Question or a Reveal) this app doesn't draw: the blocks add-on isn't in
  /// use. The event's `detail` is the block's type.
  blockNotDrawn('block_not_drawn');

  const SkipReason(this.code);

  /// What travels in the event.
  final String code;
}

/// An exception that is control flow inside the package. The guard always catches it.
///
/// A check that refuses a message throws this with the reason to report; [detail] is the word that goes with
/// `signature_invalid` or `block_not_drawn` (never anything personal).
class Refused implements Exception {
  const Refused(this.reason, [this.detail]);

  final SkipReason reason;
  final String? detail;

  @override
  String toString() => reason.code;
}

/// Work ran out of the time it may take.
class BudgetExceeded implements Exception {
  const BudgetExceeded();
}

/// Planning on the screen's own isolate has used its share of this frame and goes on in the next one. Nothing
/// failed: whoever plans catches it, waits for a frame and plans again (what was measured is remembered).
class SliceEnd implements Exception {
  const SliceEnd();
}
