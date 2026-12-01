import UIKit

/// "Preview on my phone": a paired test phone sends the dashboard a picture of the previewed message alone, with how
/// it came out here (it fits, no text is cut off, every image is drawn) and what the phone is. Only for a preview,
/// with a test key, on a paired phone; never with a live key. Each look of a message (light or dark, text size,
/// language, width) is sent once.
///
/// The picture is taken on the main thread by ``MsgRuntime/picture(of:_:completion:)`` and put into the form on the
/// work queue (made smaller first when it has to be).
extension MsgPresenter {
    /// `view` (a place's content, drawn the first time or again; a pop-up's card, when it first shows) shows
    /// `entry` as `prepared`, in `language`:
    /// once it has settled, its picture goes to the dashboard if it is a preview on a paired test phone. Asked
    /// 600 ms later, then every 400 ms, at most eight times, while no picture can be made yet.
    func askPreview(_ entry: MsgEntry, _ view: UIView, _ prepared: MsgPrepared, language: String?, tries: Int = 0) {
        guard entry.isPreview, let fingerprint = entry.fingerprint, tries < 8 else { return }
        MsgMain.after(tries == 0 ? 0.6 : 0.4) { [weak self, weak view] in
            // A view that left the screen was drawn again (the new one asks for itself) or taken down
            guard let self = self, let view = view, let window = view.window, self.previews["refused"] == nil,
                  self.previews["stale " + fingerprint] == nil, self.services.signing.isPairedTest else { return }
            // Not laid out yet (a place still opening): the picture would be nothing, so it is asked again in a moment
            let size = view.bounds.size
            guard size.width >= 1, size.height >= 1 else { return self.askPreview(entry, view, prepared, language: language, tries: tries + 1) }
            let env = prepared.env
            var model = [CChar](repeating: 0, count: 64), length = 64
            #if targetEnvironment(simulator)
            let machine = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] ?? ""
            #else
            let machine = sysctlbyname("hw.machine", &model, &length, nil, 0) == 0 ? String(cString: model) : ""
            #endif
            // What the phone is and how the message looks on it, written out here: every value has a narrow shape (the
            // signed id, 64 hexadecimal characters, the system's model and version names, numbers, a word, a language
            // code of the API's pattern)
            var parts = ["{\"message_id\":\"", entry.id, "\",\"fingerprint\":\"", fingerprint, "\",\"framework\":\"ios\",\"device\":{\"model\":\"",
                         MsgPattern.matches(machine, 1, 80, upper: true, extra: ",_") ? machine : "iPhone", "\",\"os_version\":\"",
                         UIDevice.current.systemVersion.cut(40), "\",\"screen_width\":", String(Int(min(max(window.bounds.width.rounded(), 200), 3_000))),
                         ",\"appearance\":\"", env.isDark ? "dark" : "light", "\",\"text_scale\":", String(min(max(env.textScale, 0.5), 4))]
            if let language = language, language.range(of: "^[A-Za-z]{2,3}(-[A-Za-z0-9]{2,8}){0,2}$", options: .regularExpression) != nil {
                parts += [",\"language\":\"", language, "\""]
            }
            let look = parts.joined()
            // The same look of the same message goes once: taken now, given back when it wasn't sent
            guard self.previews[look] == nil else { return }
            self.previews[look] = ""
            let server = self.server, signing = self.services.signing
            let answered: @Sendable (Int) -> Void = { status in
                MsgMain.run { [weak self] in self?.previewAnswered(status, look: look, fingerprint: fingerprint) }
            }
            self.runtime.picture(of: view, prepared) { png, fits, textWhole, imagesLoaded in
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
                var form = ["--", boundary, "\r\nContent-Disposition: form-data; name=\"details\"\r\n\r\n", look, "},\"checks\":{\"fits\":",
                            String(fits), ",\"text_not_cut_off\":", String(textWhole), ",\"images_loaded\":", String(imagesLoaded), "}}\r\n--", boundary,
                            "\r\nContent-Disposition: form-data; name=\"picture\"; filename=\"message.png\"\r\nContent-Type: image/png\r\n\r\n"]
                    .joined().data(using: .utf8) ?? Data()
                form.append(png)
                form.append(("\r\n--" + boundary + "--\r\n").data(using: .utf8) ?? Data())
                let body = form
                // Never with a live key, whatever happened since the picture was taken
                server.mode { mode in
                    guard mode?.hasPrefix("test") == true, signing.isPairedTest else { return answered(403) }
                    server.send("v1/sdk/inapp/previews", method: "POST", query: [:],
                                headers: ["Content-Type": "multipart/form-data; boundary=" + boundary], body: body) { answered($0?.status ?? 0) }
                }
            }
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
        // Not a paired test phone as the server sees it (or no longer a test key here): none for this launch
        if status == 403 { previews["refused"] = "" }
        // Not sent: this look may go at the message's next drawing
        previews[look] = nil
    }
}
