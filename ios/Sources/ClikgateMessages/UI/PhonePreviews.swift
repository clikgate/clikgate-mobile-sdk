import UIKit

/// "Preview on my phone": a paired phone sends the dashboard a picture of the previewed message alone, with how
/// it came out here (it fits, no text is cut off, every image is drawn) and what the phone is. Only for a preview,
/// on a phone the dashboard is paired with (a test build or the store's app). Each look of a message (light or
/// dark, text size, language, width) is sent once.
///
/// The picture is taken on the main thread by ``MsgRuntime/picture(of:_:completion:)`` and put into the form on the
/// work queue (made smaller first when it has to be).
extension MsgPresenter {
    /// `view` (a place's content, drawn the first time or again; a pop-up's card, when it first shows) shows
    /// `entry` as `prepared`, in `language`:
    /// once it has settled, its picture goes to the dashboard if it is a preview on a paired phone. Asked
    /// 600 ms later, then every 400 ms, at most eight times, while no picture can be made yet.
    func askPreview(_ entry: MsgEntry, _ view: UIView, _ prepared: MsgPrepared, language: String?, tries: Int = 0) {
        guard entry.isPreview, let fingerprint = entry.fingerprint, tries < 8 else { return }
        MsgMain.after(tries == 0 ? 0.6 : 0.4) { [weak self, weak view] in
            // A view that left the screen was drawn again (the new one asks for itself) or taken down
            guard let self = self, let view = view, let window = view.window, self.previews["refused"] == nil,
                  self.previews["stale " + fingerprint] == nil, self.services.signing.isPaired else { return }
            // Not laid out yet (a place still opening): the picture would be nothing, so it is asked again in a moment
            let size = view.bounds.size
            guard size.width >= 1, size.height >= 1 else { return self.askPreview(entry, view, prepared, language: language, tries: tries + 1) }
            let look = self.previewLook(entry, fingerprint, window, prepared.env, language)
            // The same look of the same message goes once: taken now, given back when it wasn't sent
            guard self.previews[look] == nil else { return }
            self.previews[look] = ""
            self.runtime.picture(of: view, prepared) { [weak self] png, fits, textWhole, imagesLoaded in
                let checks = MsgPresenter.checks(fits, textWhole, imagesLoaded)
                MsgMain.run { [weak self] in self?.sendPreview(look, checks, png, fingerprint: fingerprint) }
            }
        }
    }

    /// `{"fits":…,"text_not_cut_off":…,"images_loaded":…}`.
    nonisolated static func checks(_ fits: Bool, _ textWhole: Bool, _ imagesLoaded: Bool) -> String {
        ["{\"fits\":", String(fits), ",\"text_not_cut_off\":", String(textWhole), ",\"images_loaded\":", String(imagesLoaded), "}"].joined()
    }

    /// What the phone is and how the message looks on it, written out here, up to the end of `device`: every value
    /// has a narrow shape (the signed id, 64 hexadecimal characters, the system's model and version names, numbers,
    /// a word, a language code of the API's pattern). A phone or a tablet, and how it is held, go with it.
    func previewLook(_ entry: MsgEntry, _ fingerprint: String, _ window: UIWindow, _ env: MsgLayoutEnvironment, _ language: String?) -> String {
        let wide = window.windowScene.map { $0.interfaceOrientation.isLandscape } ?? (window.bounds.width > window.bounds.height)
        var parts = ["{\"message_id\":\"", entry.id, "\",\"fingerprint\":\"", fingerprint, "\",\"framework\":\"", MsgAddOn.wrapper.value.last ?? "ios", "\",\"device\":{\"model\":\"",
                     MsgPairCode.model(), "\",\"os_version\":\"",
                     UIDevice.current.systemVersion.cut(40), "\",\"screen_width\":", String(Int(min(max(window.bounds.width.rounded(), 200), 3_000))),
                     ",\"appearance\":\"", env.isDark ? "dark" : "light", "\",\"text_scale\":", String(min(max(env.textScale, 0.5), 4)),
                     ",\"device_type\":\"", deviceType, "\",\"orientation\":\"", wide ? "landscape" : "portrait", "\""]
        if let language = language, language.range(of: "^[A-Za-z]{2,3}(-[A-Za-z0-9]{2,8}){0,2}$", options: .regularExpression) != nil {
            parts.append(",\"language\":\"")
            parts.append(language)
            parts.append("\"")
        }
        return parts.joined()
    }

    /// Sends a picture (`png`) for the look `look` with its `checks` (and, for a story, `extra`: each part's).
    func sendPreview(_ look: String, _ checks: String, _ png: Data?, fingerprint: String, extra: String = "") {
        let server = self.server
        let answered: @Sendable (Int) -> Void = { status in
            MsgMain.run { [weak self] in self?.previewAnswered(status, look: look, fingerprint: fingerprint) }
        }
        services.queue.async {
            guard var png = png else { return answered(0) }
            // At most 3 MB: halved in size until it is, at most twice
            for _ in 0..<2 where png.count > 3 * 1_024 * 1_024 {
                guard let image = UIImage(data: png) else { break }
                let half = CGSize(width: max(1, (image.size.width / 2).rounded()), height: max(1, (image.size.height / 2).rounded()))
                UIGraphicsBeginImageContextWithOptions(half, false, 1)
                image.draw(in: CGRect(origin: .zero, size: half))
                png = UIGraphicsGetImageFromCurrentImageContext()?.pngData() ?? png
                UIGraphicsEndImageContext()
            }
            guard png.count <= 3 * 1_024 * 1_024 else { return answered(0) }
            let boundary = "clikgate" + UUID().uuidString
            var form = ["--", boundary, "\r\nContent-Disposition: form-data; name=\"details\"\r\n\r\n", look, "},\"checks\":", checks, extra,
                        "}\r\n--", boundary, "\r\nContent-Disposition: form-data; name=\"picture\"; filename=\"message.png\"\r\nContent-Type: image/png\r\n\r\n"]
                .joined().data(using: .utf8) ?? Data()
            form.append(png)
            form.append(("\r\n--" + boundary + "--\r\n").data(using: .utf8) ?? Data())
            server.send("v1/sdk/inapp/previews", method: "POST", query: [:],
                        headers: ["Content-Type": "multipart/form-data; boundary=" + boundary], body: form) { answered($0?.status ?? 0) }
        }
    }

    private func previewAnswered(_ status: Int, look: String, fingerprint: String) {
        if status / 100 == 2 { return MsgDebugLog.note(nil, "phone preview sent") }
        if status == 409 {
            // The message was changed in the dashboard after this phone got it: the new version comes with the next
            // manifest, with a new fingerprint, and is sent when it is drawn
            previews["stale " + fingerprint] = ""
            return fetch()
        }
        // Not a paired phone as the server sees it: none for this launch
        if status == 403 { previews["refused"] = "" }
        // Not sent: this look may go at the message's next drawing
        previews[look] = nil
    }
}
