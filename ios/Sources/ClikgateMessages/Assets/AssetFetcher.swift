import Foundation

/// Downloads image files over HTTPS from the SDK API host only.
///
/// Safety limits, applied while the bytes arrive (never after buffering a whole body): the status must be 200,
/// the declared and the received length may not pass the file's size, redirects are refused, and nothing is
/// cached or stored by the URL loading system (the image store keeps the file, by checksum).
final class MsgURLSessionAssetFetcher: NSObject, MsgAssetFetching, URLSessionDataDelegate, @unchecked Sendable {
    /// Builds the request for a file (the API base, `/v1/sdk/inapp/assets/<checksum>`, the SDK headers), or
    /// answers nil when the SDK may not call the server right now.
    typealias RequestMaker = @Sendable (MsgAssetRef, @escaping @Sendable (URLRequest?) -> Void) -> Void

    private struct Pending {
        let ref: MsgAssetRef
        var data = Data()
        var refused = false
        let completion: @Sendable (Data?) -> Void
    }

    private let makeRequest: RequestMaker
    private let protocolClasses: [AnyClass]?
    private let lock = NSLock()
    private var pending: [Int: Pending] = [:]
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
            self.pending[task.taskIdentifier] = Pending(ref: ref, completion: completion)
            self.lock.unlock()
            task.resume()
        }
    }

    // MARK: URLSessionDataDelegate

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)   // images never redirect
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        lock.lock()
        let ref = pending[dataTask.taskIdentifier]?.ref
        lock.unlock()
        let http = response as? HTTPURLResponse
        let length = response.expectedContentLength
        guard let ref = ref, http?.statusCode == 200, length <= Int64(ref.bytes) else {
            refuse(dataTask)
            return completionHandler(.cancel)
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        var over = false
        if var item = pending[dataTask.taskIdentifier] {
            item.data.append(data)
            over = item.data.count > item.ref.bytes
            if over { item.refused = true; item.data = Data() }
            pending[dataTask.taskIdentifier] = item
        }
        lock.unlock()
        if over { dataTask.cancel() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let item = pending.removeValue(forKey: task.taskIdentifier)
        lock.unlock()
        guard let item = item else { return }
        let whole = error == nil && !item.refused && item.data.count == item.ref.bytes
        item.completion(whole ? item.data : nil)
    }

    private func refuse(_ task: URLSessionTask) {
        lock.lock()
        pending[task.taskIdentifier]?.refused = true
        lock.unlock()
    }
}
