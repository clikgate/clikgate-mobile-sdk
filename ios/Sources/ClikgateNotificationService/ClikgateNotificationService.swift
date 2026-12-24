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
///
/// The image is downloaded with care for the person's data: never in Low Data Mode, at most 5 MB, within 10 seconds
/// of silence and 20 in all, without cookies or a cache, and only as JPEG, PNG, GIF, WebP or HEIC. On mobile data
/// without Low Data Mode it is downloaded (a push image is small and wanted). Whatever stops it, the push is shown
/// as it came.
open class ClikgateNotificationService: UNNotificationServiceExtension {
    private let lock = NSLock()
    private var contentHandler: ((UNNotificationContent) -> Void)?
    private var original: UNNotificationContent?
    private var task: URLSessionTask?
    /// The download (tests use their own).
    var loader = ImageLoader.shared

    open override func didReceive(_ request: UNNotificationRequest,
                                  withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void) {
        lock.lock()
        self.contentHandler = contentHandler
        original = request.content
        lock.unlock()
        let task = Self.attachImage(to: request, loader: loader) { [weak self] in self?.deliver($0) }
        lock.lock()
        // (Kept only while the push isn't shown yet)
        if self.contentHandler != nil { self.task = task }
        lock.unlock()
    }

    /// The system's time for the extension runs out before the image arrived: the push is shown without it, and the
    /// download stops.
    open override func serviceExtensionTimeWillExpire() {
        lock.lock()
        let content = original, task = self.task
        lock.unlock()
        if let content = content { deliver(content) }
        task?.cancel()
    }

    /// Hands the content to the system once (the download and the system's deadline can race).
    func deliver(_ content: UNNotificationContent) {
        lock.lock()
        let handler = contentHandler
        contentHandler = nil
        task = nil
        lock.unlock()
        if let handler = handler { return handler(content) }
        // The push was shown already (the system's deadline came first): the image that arrived after it isn't kept
        for attachment in content.attachments { try? FileManager.default.removeItem(at: attachment.url) }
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
    /// Returns the download, to cancel when the extension's time runs out (nil when there is nothing to download).
    @discardableResult
    public static func attachImage(to request: UNNotificationRequest,
                                   completion: @escaping (UNNotificationContent) -> Void) -> URLSessionTask? {
        attachImage(to: request, loader: .shared, completion: completion)
    }

    static func attachImage(to request: UNNotificationRequest, loader: ImageLoader,
                            completion: @escaping (UNNotificationContent) -> Void) -> URLSessionTask? {
        guard let url = imageURL(request.content.userInfo),
              let content = request.content.mutableCopy() as? UNMutableNotificationContent else {
            completion(request.content)
            return nil
        }
        return loader.load(url) { file in
            if let file = file { attach(file, to: content) }
            completion(content)
        }
    }

    /// Attaches the image in `file`; when iOS refuses it (too large for an attachment, say) nothing is left behind.
    static func attach(_ file: URL, to content: UNMutableNotificationContent) {
        if let attachment = try? UNNotificationAttachment(identifier: "clikgate-image", url: file) {
            content.attachments = [attachment]
        } else {
            try? FileManager.default.removeItem(at: file)
        }
    }
}

/// The image download: a session of its own (made once) and a size cap.
final class ImageLoader: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    static let shared = ImageLoader(.ephemeral)
    /// iOS shows an image attachment up to 10 MB; a push image needs far less.
    static let maxBytes = 5_000_000
    /// The file extension, by the answer's type: anything else isn't downloaded.
    static let types = ["image/jpeg": "jpg", "image/jpg": "jpg", "image/png": "png", "image/gif": "gif",
                        "image/webp": "webp", "image/heic": "heic"]

    private final class Job {
        let done: (URL?) -> Void
        var data = Data()
        var ext: String?
        init(_ done: @escaping (URL?) -> Void) { self.done = done }
    }

    private let lock = NSLock()
    private var jobs: [Int: Job] = [:]
    private(set) var session: URLSession!

    /// `timeout`: seconds without a byte; twice that in all.
    init(_ configuration: URLSessionConfiguration, timeout: Double = 10) {
        // Low Data Mode: the push shows without its image
        configuration.allowsConstrainedNetworkAccess = false
        configuration.waitsForConnectivity = false
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout * 2
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        super.init()
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }

    /// Downloads `url`; `done` gets the image in a file of the temporary folder, or nil. Called once.
    func load(_ url: URL, _ done: @escaping (URL?) -> Void) -> URLSessionTask {
        let task = session.dataTask(with: url)
        lock.lock()
        jobs[task.taskIdentifier] = Job(done)
        lock.unlock()
        task.resume()
        return task
    }

    private func job(_ task: URLSessionTask) -> Job? {
        lock.lock(); defer { lock.unlock() }
        return jobs[task.taskIdentifier]
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let ok = (response as? HTTPURLResponse)?.statusCode == 200
        let ext = ok ? response.mimeType.flatMap { Self.types[$0.lowercased()] } : nil
        job(dataTask)?.ext = ext
        // Not an image iOS shows, or larger than the cap by its own count: nothing of it is downloaded
        completionHandler(ext != nil && response.expectedContentLength <= Self.maxBytes ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let job = job(dataTask) else { return }
        job.data.append(data)
        if job.data.count > Self.maxBytes {
            job.ext = nil
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let job = jobs.removeValue(forKey: task.taskIdentifier)
        lock.unlock()
        guard let job = job else { return }
        var file: URL?
        if error == nil, let ext = job.ext {
            let dest = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "." + ext)
            if (try? job.data.write(to: dest)) != nil { file = dest }
        }
        job.done(file)
    }
}
