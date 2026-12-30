import Foundation

/// What the guidance add-on asks of the presenter (the rest of its way in is beside the manifest's reader).
@_spi(ClikgateGuidance) extension MsgDoor {
    /// `entries`: manifest entries, read after the manifest's own from now on. `turn` is given every document whose
    /// signature held, and answers the document Engage reads in its place (a message for a place), or nil for one
    /// that stays as it is. The kept manifest is read again with them, and the message `redraw` is then drawn
    /// again where it shows (the same showing).
    @MainActor public static func set(_ entries: [Any], redraw: String?, _ turn: @escaping @Sendable ([String: Any]) -> [String: Any]?) {
        MsgBlockHost.lock.lock()
        listed = entries
        self.turn = turn
        MsgBlockHost.lock.unlock()
        guard let p = MsgPresenter.live else { return }
        p.services.queue.async { [loader = p.loader] in
            loader.reread()
            if let id = redraw { MsgMain.async { MsgPresenter.live?.refresh(messageId: id) } }
        }
    }

    /// The screen the app named last.
    @MainActor public static var screen: String? { MsgPresenter.live?.screen }

    /// True when the message `id` may show over the screen now, as a pop-up may: none is up, the screen isn't a
    /// quiet one, and its own limits and the organisation's leave room. `begin` counts it as one of the session's.
    @MainActor public static func mayShow(_ id: String, begin: Bool) -> Bool {
        guard let p = MsgPresenter.live, let manifest = p.manifest, let entry = manifest.entry(id), !p.isOverlayShowing, p.popUpsAllowed,
              !MsgRules.isQuiet(p.screen, settings: manifest.settings),
              p.ledger.block(entry, settings: manifest.settings, now: Date(), overlay: true) == nil else { return false }
        if begin { p.ledger.recordOverlay() }
        return true
    }

    /// An event of the message `id`, sent with Engage's own.
    @MainActor public static func record(_ type: String, _ id: String, _ fields: [String: Any]) {
        if let p = MsgPresenter.live, let entry = p.manifest?.entry(id) { p.events.add(type, message: entry.ref, fields: fields) }
    }
}
