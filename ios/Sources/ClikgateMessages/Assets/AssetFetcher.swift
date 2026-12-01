import Foundation

/// Downloads image files over HTTPS from the SDK API host only.
///
/// Safety limits, applied while the bytes arrive (never after buffering a whole body): the status must be 200,
/// the declared and the received length may not pass the file's size, redirects are refused, and nothing is
/// cached or stored by the URL loading system (the image store keeps the file, by checksum).
///
/// The session is given this object as its delegate and asks it, by name, whether it answers to each call about a
/// task or its data. Only the session's own delegate protocol is named here: naming the task and data protocols
/// would put the whole list of their calls into the SDK for the four that are used.
final class MsgURLSessionAssetFetcher: NSObject, MsgAssetFetching, URLSessionDelegate, @unchecked Sendable {
    /// Builds the request for a file (the API base, `/v1/sdk/inapp/assets/<checksum>`, the SDK headers), or
    /// answers nil when the SDK may not call the server right now.
    typealias RequestMaker = @Sendable (MsgAssetRef, @escaping @Sendable (URLRequest?) -> Void) -> Void

    /// One download on its way, by its task's number.
    private final class Pending {
        let task: Int
        let ref: MsgAssetRef
        var data = Data()
        var refused = false
        let completion: @Sendable (Data?) -> Void

        init(_ task: Int, _ ref: MsgAssetRef, _ completion: @escaping @Sendable (Data?) -> Void) {
            self.task = task
            self.ref = ref
            self.completion = completion
        }
    }

    private let makeRequest: RequestMaker
    private let protocolClasses: [AnyClass]?
    private let lock = NSLock()
    private var pending = ContiguousArray<Pending>()
    private var session: URLSession?

    /// `protocolClasses`: tests answer requests in the process instead of on the network.
    init(makeRequest: @escaping RequestMaker, protocolClasses: [AnyClass]? = nil) {
        self.makeRequest = makeRequest
        self.protocolClasses = protocolClasses
        super.init()
    }

    /// The path of an image on the SDK API, by checksum.
    static func path(_ ref: MsgAssetRef) -> String { "v1/sdk/inapp/assets/\(ref.sha256)" }

    private func liveSession() -> URLSession {
        lock.lock(); defer { lock.unlock() }
        if let session = session { return session }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 60
        configuration.httpMaximumConnectionsPerHost = 2
        if let classes = protocolClasses { configuration.protocolClasses = classes }
        let made = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        session = made
        return made
    }

    func fetch(_ ref: MsgAssetRef, completion: @escaping @Sendable (Data?) -> Void) {
        makeRequest(ref) { [weak self] request in
            guard let self = self, var request = request, request.url?.scheme?.lowercased() == "https" else {
                return completion(nil)
            }
            request.httpMethod = "GET"
            request.setValue("image/webp, image/png", forHTTPHeaderField: "Accept")
            let task = self.liveSession().dataTask(with: request)
            self.lock.lock()
            self.pending.append(Pending(task.taskIdentifier, ref, completion))
            self.lock.unlock()
            task.resume()
        }
    }

    // MARK: What the session calls (by these names)

    @objc(URLSession:task:willPerformHTTPRedirection:newRequest:completionHandler:)
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)   // images never redirect
    }

    @objc(URLSession:dataTask:didReceiveResponse:completionHandler:)
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        lock.lock()
        var allowed = false
        if let item = itemLocked(dataTask) {
            // A length that isn't declared is -1: the bytes are counted as they arrive
            allowed = (response as? HTTPURLResponse)?.statusCode == 200 && response.expectedContentLength <= Int64(item.ref.bytes)
            item.refused = !allowed
        }
        lock.unlock()
        completionHandler(allowed ? .allow : .cancel)
    }

    @objc(URLSession:dataTask:didReceiveData:)
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        var over = false
        if let item = itemLocked(dataTask) {
            item.data.append(data)
            over = item.data.count > item.ref.bytes
            if over {
                item.refused = true
                item.data = Data()
            }
        }
        lock.unlock()
        if over { dataTask.cancel() }
    }

    @objc(URLSession:task:didCompleteWithError:)
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let item = itemLocked(task, remove: true)
        lock.unlock()
        guard let item = item else { return }
        let whole = error == nil && !item.refused && item.data.count == item.ref.bytes
        item.completion(whole ? item.data : nil)
    }

    /// The download `task` belongs to. With `remove`, it is taken off the list as well.
    private func itemLocked(_ task: URLSessionTask, remove: Bool = false) -> Pending? {
        for (index, item) in pending.enumerated() where item.task == task.taskIdentifier {
            if remove { pending.remove(at: index) }
            return item
        }
        return nil
    }
}
