import Foundation
@preconcurrency import UserNotifications

/// Shows the image of a push Clikgate sends for a flow. Add a Notification Service Extension target to the app and
/// make its principal class a subclass:
///
///     import ClikgateNotificationService
///     class NotificationService: ClikgateNotificationService {}
///
/// or, in an extension that already has its own `didReceive`, call ``attachImage(to:completion:)``.
/// Other pushes, and Clikgate pushes without an image, are shown exactly as they came. This module stands alone: it
/// doesn't need the Clikgate SDK, sends nothing to Clikgate and stores nothing.
open class ClikgateNotificationService: UNNotificationServiceExtension {
    private let lock = NSLock()
    private var contentHandler: ((UNNotificationContent) -> Void)?
    private var original: UNNotificationContent?

    open override func didReceive(_ request: UNNotificationRequest,
                                  withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void) {
        lock.lock()
        self.contentHandler = contentHandler
        original = request.content
        lock.unlock()
        Self.attachImage(to: request) { [weak self] in self?.deliver($0) }
    }

    /// The system's time for the extension runs out before the image arrived: the push is shown without it.
    open override func serviceExtensionTimeWillExpire() {
        lock.lock()
        let content = original
        lock.unlock()
        if let content = content { deliver(content) }
    }

    /// Hands the content to the system once (the download and the system's deadline can race).
    private func deliver(_ content: UNNotificationContent) {
        lock.lock()
        let handler = contentHandler
        contentHandler = nil
        lock.unlock()
        handler?(content)
    }

    /// The https image of a push Clikgate sent for a flow: `cg.i` (sent through APNs), or `fcm_options.image`
    /// (sent through Firebase, which marks it with `cg_t`). Nil for any other push.
    public static func imageURL(_ userInfo: [AnyHashable: Any]) -> URL? {
        let cg = userInfo["cg"] as? [AnyHashable: Any]
        let image: Any?
        if (cg?["t"] as? String) == "fp" {
            image = cg?["i"]
        } else if (userInfo["cg_t"] as? String) == "fp" {
            image = (userInfo["fcm_options"] as? [AnyHashable: Any])?["image"]
        } else {
            return nil
        }
        guard let s = image as? String, let url = URL(string: s), url.scheme == "https", url.host != nil else { return nil }
        return url
    }

    /// Downloads the image of a Clikgate push and calls `completion` with the content to show: with the image attached,
    /// or the push as it came when it has no image or the image can't be loaded. Always calls `completion` once.
    public static func attachImage(to request: UNNotificationRequest,
                                   completion: @escaping (UNNotificationContent) -> Void) {
        guard let url = imageURL(request.content.userInfo),
              let content = request.content.mutableCopy() as? UNMutableNotificationContent else {
            return completion(request.content)
        }
        let pending = Pending(content: content, completion: completion)
        URLSession.shared.downloadTask(with: url) { file, response, _ in
            if let file = file, let response = response as? HTTPURLResponse, response.statusCode == 200,
               let type = response.mimeType, type.hasPrefix("image/"),
               let attachment = attachment(file, type: type) {
                pending.content.attachments = [attachment]
            }
            pending.completion(pending.content)
        }.resume()
    }

    /// The content and the caller's completion, carried through the download's callback (used on that one thread).
    private final class Pending: @unchecked Sendable {
        let content: UNMutableNotificationContent
        let completion: (UNNotificationContent) -> Void
        init(content: UNMutableNotificationContent, completion: @escaping (UNNotificationContent) -> Void) {
            self.content = content
            self.completion = completion
        }
    }

    /// Moves the download where the attachment can keep it, with the extension the system reads the type from.
    static func attachment(_ file: URL, type: String) -> UNNotificationAttachment? {
        let ext = type.dropFirst("image/".count).split(separator: "+").first.map(String.init) ?? "jpg"
        let dest = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "." + ext)
        guard (try? FileManager.default.moveItem(at: file, to: dest)) != nil else { return nil }
        return try? UNNotificationAttachment(identifier: "clikgate-image", url: dest)
    }
}
