import Foundation

/// The downloads of the service extension: a design (a few kilobytes, with the SDK key) and pictures. Sessions of
/// its own, made once: no cookies, no cache, a size cap, a deadline, and no redirect followed on a call that
/// carries the SDK key (it goes to the API's own address only).
final class RichLoader: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    static let shared = RichLoader(.ephemeral)
    /// The image types iOS shows in a notification, by the answer's type.
    static let types = ["image/jpeg": "jpg", "image/jpg": "jpg", "image/png": "png", "image/gif": "gif",
                        "image/webp": "webp", "image/heic": "heic"]

    private final class Job {
        let max: Int, image: Bool, redirects: Bool
        let done: (Data?, Int, String?) -> Void
        var data = Data()
        var status = 0
        var ext: String?
        var refused = false
        init(max: Int, image: Bool, redirects: Bool, done: @escaping (Data?, Int, String?) -> Void) {
            self.max = max; self.image = image; self.redirects = redirects; self.done = done
        }
    }

    private let lock = NSLock()
    private var jobs: [Int: Job] = [:]
    private(set) var session: URLSession!
    /// The same, but never in Low Data Mode: for pictures.
    private(set) var careful: URLSession!

    /// `timeout`: seconds without a byte; twice that in all.
    init(_ configuration: URLSessionConfiguration, timeout: Double = 8) {
        configuration.waitsForConnectivity = false
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout * 2
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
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
    func load(_ request: URLRequest, max: Int, image: Bool, redirects: Bool,
              done: @escaping (Data?, Int, String?) -> Void) -> URLSessionTask {
        let task = (image ? careful : session).dataTask(with: request)
        lock.lock()
        jobs[task.taskIdentifier] = Job(max: max, image: image, redirects: redirects, done: done)
        lock.unlock()
        task.resume()
        return task
    }

    /// The same, waited for (the extension works through one push on a queue of its own).
    func fetch(_ request: URLRequest, max: Int, image: Bool = false, redirects: Bool = false, holder: RichTasks? = nil)
        -> (data: Data?, status: Int, ext: String?) {
        let wait = DispatchSemaphore(value: 0)
        var out: (Data?, Int, String?) = (nil, 0, nil)
        let task = load(request, max: max, image: image, redirects: redirects) { data, status, ext in
            out = (data, status, ext)
            wait.signal()
        }
        holder?.hold(task)
        wait.wait()
        return out
    }

    private func job(_ task: URLSessionTask) -> Job? {
        lock.lock(); defer { lock.unlock() }
        return jobs[task.taskIdentifier]
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(job(task)?.redirects == true && request.url?.scheme == "https" ? request : nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let job = job(dataTask) else { return completionHandler(.cancel) }
        job.status = (response as? HTTPURLResponse)?.statusCode ?? 0
        job.ext = response.mimeType.flatMap { Self.types[$0.lowercased()] }
        // Not what was asked for, or larger than the cap by its own count: nothing of it is downloaded
        let ok = job.status == 200 && (!job.image || job.ext != nil) && response.expectedContentLength <= Int64(job.max)
        job.refused = !ok
        completionHandler(ok ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let job = job(dataTask) else { return }
        job.data.append(data)
        if job.data.count > job.max {
            job.refused = true
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let job = jobs.removeValue(forKey: task.taskIdentifier)
        lock.unlock()
        guard let job = job else { return }
        job.done(error == nil && !job.refused && job.status == 200 ? job.data : nil, job.status, job.ext)
    }
}

/// The downloads of one push, to stop when the system's time for the extension runs out.
final class RichTasks: @unchecked Sendable {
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
