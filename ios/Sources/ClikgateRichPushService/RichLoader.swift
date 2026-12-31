import Foundation

/// The downloads of the service extension: a design (a few kilobytes, with the SDK key) and pictures. Sessions of
/// its own, made once: no cookies, no cache, a size cap, a deadline, and no redirect followed on a call that
/// carries the SDK key (it goes to the API's own address only).
@_spi(ClikgateRichPush) public final class RichLoader: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    public static let shared = RichLoader(.ephemeral)
    /// The image types iOS shows in a notification, by the answer's type.
    static let types = ["image/jpeg": "jpg", "image/jpg": "jpg", "image/png": "png", "image/gif": "gif",
                        "image/webp": "webp", "image/heic": "heic"]

    private final class Job {
        let max: Int, image: Bool, redirects: Bool, any: Bool
        let done: (Data?, Int, String?, HTTPURLResponse?) -> Void
        var data = Data()
        var status = 0
        var ext: String?
        var refused = false
        var head: HTTPURLResponse?
        init(max: Int, image: Bool, redirects: Bool, any: Bool, done: @escaping (Data?, Int, String?, HTTPURLResponse?) -> Void) {
            self.max = max; self.image = image; self.redirects = redirects; self.any = any; self.done = done
        }
    }

    private let lock = NSLock()
    /// By the task itself: a task's number is only its own session's, and there are two sessions here.
    private var jobs: [ObjectIdentifier: Job] = [:]
    /// The longest a waited call is waited for: a little over the sessions' own limit.
    private let patience: Double
    private(set) var session: URLSession!
    /// The same, but never in Low Data Mode: for pictures.
    private(set) var careful: URLSession!

    /// `timeout`: seconds without a byte; twice that in all.
    public init(_ configuration: URLSessionConfiguration, timeout: Double = 8) {
        configuration.waitsForConnectivity = false
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout * 2
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        patience = timeout * 2 + 2
        super.init()
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        // (A copy: a session keeps the configuration it was made with)
        let saving = configuration.copy() as? URLSessionConfiguration ?? configuration
        saving.allowsConstrainedNetworkAccess = false
        careful = URLSession(configuration: saving, delegate: self, delegateQueue: nil)
    }

    /// Starts `request`. `done` is called once with the body (nil unless the answer came whole, within `max`
    /// bytes, and, for `image`, is of a type iOS shows), the status (0: no answer) and an image's file extension.
    @discardableResult
    func load(_ request: URLRequest, max: Int, image: Bool, redirects: Bool, any: Bool = false,
              done: @escaping (Data?, Int, String?, HTTPURLResponse?) -> Void) -> URLSessionTask {
        let task = (image ? careful : session).dataTask(with: request)
        lock.lock()
        jobs[ObjectIdentifier(task)] = Job(max: max, image: image, redirects: redirects, any: any, done: done)
        lock.unlock()
        task.resume()
        return task
    }

    /// The same, waited for (the extension works through one push on a queue of its own). `any`: the body of an
    /// answer that isn't `200` too (an error's code).
    public func fetch(_ request: URLRequest, max: Int, image: Bool = false, redirects: Bool = false, any: Bool = false, holder: RichTasks? = nil)
        -> (data: Data?, status: Int, ext: String?, head: HTTPURLResponse?) {
        let wait = DispatchSemaphore(value: 0)
        var out: (Data?, Int, String?, HTTPURLResponse?) = (nil, 0, nil, nil)
        let task = load(request, max: max, image: image, redirects: redirects, any: any) { data, status, ext, head in
            out = (data, status, ext, head)
            wait.signal()
        }
        holder?.hold(task)
        // Never waited for longer than the call may take: one that didn't answer by then is stopped, and counts as
        // no answer
        guard wait.wait(timeout: .now() + patience) == .success else {
            task.cancel()
            return (nil, 0, nil, nil)
        }
        return out
    }

    /// A call to Clikgate's API that isn't for a push being drawn now (events, clean-ups, the list of designs),
    /// waited for. After one that failed (no answer, `429`, a server's own failure) the next waits: a minute, then
    /// twice as long each time, to an hour (and at least what `Retry-After` asks, to a quarter of an hour); `403`
    /// (rich pushes are off for the organisation) waits the hour. The wait is kept in the app group, so the app
    /// and its extension share it; a key Clikgate refuses (`401`) waits the hour too. Status 0: it failed, or wasn't
    /// made because a wait runs. `holder`: for a push being drawn (its design waits with the rest).
    public func call(_ request: URLRequest?, max: Int, _ store: RichStore, now: Date, holder: RichTasks? = nil) -> (data: Data?, status: Int, etag: String?) {
        let gate = store.file("", "net.json"), kept = store.read(gate), at = now.timeIntervalSince1970
        let failures = J.i(kept, "failures") ?? 0
        if failures > 0, let next = J.d(kept, "next"), at < next, next - at <= 3_600 { return (nil, 0, nil) }
        guard let request = request else { return (nil, 0, nil) }
        let answer = fetch(request, max: max, holder: holder), status = answer.status
        // (A call stopped because the extension's time ran out isn't a failure of the network, nor is one held back
        // by Low Data Mode)
        if status == 0, holder?.isStopped == true || !request.allowsConstrainedNetworkAccess { return (nil, 0, nil) }
        if status == 0 || status == 401 || status == 403 || status == 429 || status >= 500 {
            let count = min(failures + 1, 7)
            var wait = status == 401 || status == 403 ? 3_600 : min(3_600, 60 * Double(1 << (count - 1)))
            wait = Swift.max(wait, min(Self.retryAfter(answer.head), 900))
            store.write(["failures": count, "next": at + wait], gate)
            return (nil, 0, nil)
        }
        if failures > 0 { try? FileManager.default.removeItem(at: gate) }
        return (answer.data, status, answer.head?.value(forHTTPHeaderField: "ETag"))
    }

    /// The seconds an answer asks to wait (0: none, or not a number).
    public static func retryAfter(_ head: HTTPURLResponse?) -> Double {
        guard let asked = Double(head?.value(forHTTPHeaderField: "Retry-After") ?? ""), asked.isFinite, asked > 0 else { return 0 }
        return asked
    }

    private func job(_ task: URLSessionTask) -> Job? {
        lock.lock(); defer { lock.unlock() }
        return jobs[ObjectIdentifier(task)]
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(job(task)?.redirects == true && request.url?.scheme == "https" ? request : nil)
    }

    public func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let job = job(dataTask) else { return completionHandler(.cancel) }
        job.head = response as? HTTPURLResponse
        job.status = job.head?.statusCode ?? 0
        job.ext = response.mimeType.flatMap { Self.types[$0.lowercased()] }
        // Not what was asked for, or larger than the cap by its own count: nothing of it is downloaded
        let ok = (job.status == 200 || job.any) && (!job.image || job.ext != nil) && response.expectedContentLength <= Int64(job.max)
        job.refused = !ok
        completionHandler(ok ? .allow : .cancel)
    }

    public func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let job = job(dataTask) else { return }
        job.data.append(data)
        if job.data.count > job.max {
            job.refused = true
            dataTask.cancel()
        }
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let job = jobs.removeValue(forKey: ObjectIdentifier(task))
        lock.unlock()
        guard let job = job else { return }
        job.done(error == nil && !job.refused && (job.status == 200 || job.any) ? job.data : nil, job.status, job.ext, job.head)
    }
}

/// The downloads of one push, to stop when the system's time for the extension runs out.
@_spi(ClikgateRichPush) public final class RichTasks: @unchecked Sendable {
    private let lock = NSLock()
    private var tasks: [URLSessionTask] = []
    private var stopped = false

    func hold(_ task: URLSessionTask) {
        lock.lock()
        let stop = stopped
        if !stop { tasks.append(task) }
        lock.unlock()
        if stop { task.cancel() }
    }

    func stop() {
        lock.lock()
        stopped = true
        let all = tasks
        tasks = []
        lock.unlock()
        for task in all { task.cancel() }
    }

    var isStopped: Bool {
        lock.lock(); defer { lock.unlock() }
        return stopped
    }
}
