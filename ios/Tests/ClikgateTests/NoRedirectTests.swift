import XCTest
@testable import Clikgate

/// The SDK's own session follows no redirect: a call carries the SDK key and the identity token, which go to the
/// API's own address only. An answer that points elsewhere is the answer.
final class NoRedirectTests: XCTestCase {
    func testTheSessionOfTheSDKFollowsNoRedirect() async throws {
        let delegate = try XCTUnwrap(URLSessionTransport.makeSession().delegate, "the session has the SDK's answer to redirects")
        // A declared task delegate: no system version has to find the answer by its name alone
        XCTAssertTrue(delegate is URLSessionTaskDelegate)
        XCTAssertTrue(delegate.conforms(to: URLSessionTaskDelegate.self))
        let status = await Redirects.ask(delegate, "https://sdk.example.com/v1/sdk/config")
        XCTAssertEqual(status, 307, "the redirect is the answer")
        XCTAssertEqual(Redirects.seen, ["sdk.example.com"], "nothing was sent to the address of the redirect")
    }

    func testTheSDKsObjectIsADeclaredTaskDelegateForTheRuntime() throws {
        _ = URLSessionTransport.makeSession()
        let task = try XCTUnwrap(NSProtocolFromString("NSURLSessionTaskDelegate"), "the system has the protocol under its name")
        XCTAssertTrue(class_conformsToProtocol(Clikgate.self, task))
        XCTAssertTrue(class_conformsToProtocol(Clikgate.self, URLSessionTaskDelegate.self))
        XCTAssertTrue(class_conformsToProtocol(Clikgate.self, URLSessionDelegate.self), "and so a session delegate")
        XCTAssertTrue(Clikgate.shared.conforms(to: URLSessionTaskDelegate.self))
        let redirect = #selector(URLSessionTaskDelegate.urlSession(_:task:willPerformHTTPRedirection:newRequest:completionHandler:))
        XCTAssertTrue(Clikgate.shared.responds(to: redirect))
    }

    func testWithoutTheProtocolTheSessionHasNoDelegateAndReachesNothing() async throws {
        // A name the runtime doesn't have: the SDK's object can't be made the delegate
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 5
        let session = Clikgate.session(config, delegateName: "ClikgateNoSuchProtocol")
        XCTAssertNil(session.delegate)
        let proxy = try XCTUnwrap(session.configuration.connectionProxyDictionary)
        XCTAssertEqual(proxy["HTTPSProxy"] as? String, "127.0.0.1")
        XCTAssertEqual(proxy["HTTPSPort"] as? Int, 9)
        XCTAssertEqual(proxy["HTTPSEnable"] as? Int, 1)
        XCTAssertEqual(proxy["HTTPProxy"] as? String, "127.0.0.1")
        XCTAssertEqual(proxy["HTTPPort"] as? Int, 9)
        XCTAssertEqual(proxy["HTTPEnable"] as? Int, 1)
        // A call through it fails on the phone itself: nothing is sent to the API or to anywhere it could point
        var request = URLRequest(url: URL(string: "https://sdk.example.com/v1/sdk/config")!)
        request.setValue("cg_sdk_test", forHTTPHeaderField: "Clikgate-SDK-Key")
        let failed: Bool = await withCheckedContinuation { c in
            session.dataTask(with: request) { _, response, error in c.resume(returning: error != nil && response == nil) }.resume()
        }
        XCTAssertTrue(failed, "no answer: the call never left the phone")
        // And the session the SDK makes is not that one
        XCTAssertNotNil(URLSessionTransport.makeSession().delegate)
        XCTAssertNil(URLSessionTransport.makeSession().configuration.connectionProxyDictionary?["HTTPSProxy"])
    }

    func testASessionWithoutTheAnswerWouldHaveFollowed() async {
        // The same stub with no delegate: the session asks the other address too (what the SDK's session never does)
        let status = await Redirects.ask(nil, "https://sdk.example.com/v1/sdk/config")
        XCTAssertEqual(status, 307)
        XCTAssertEqual(Redirects.seen, ["sdk.example.com", "elsewhere.example.com"])
    }
}

/// Answers every request with a redirect to another host, and notes which hosts were asked.
final class Redirects: URLProtocol {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var hosts: [String] = []
    static var seen: [String] {
        get { lock.lock(); defer { lock.unlock() }; return hosts }
        set { lock.lock(); hosts = newValue; lock.unlock() }
    }

    /// One request with the SDK key through a session that has `delegate`; the status of the answer.
    static func ask(_ delegate: URLSessionDelegate?, _ address: String) async -> Int {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Redirects.self]
        seen = []
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        var request = URLRequest(url: URL(string: address)!)
        request.setValue("cg_sdk_test", forHTTPHeaderField: "Clikgate-SDK-Key")
        return await withCheckedContinuation { c in
            session.dataTask(with: request) { _, response, _ in c.resume(returning: (response as? HTTPURLResponse)?.statusCode ?? 0) }.resume()
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Redirects.lock.lock()
        Redirects.hosts.append(request.url?.host ?? "")
        Redirects.lock.unlock()
        let target = URL(string: "https://elsewhere.example.com/collect")!
        let response = HTTPURLResponse(url: request.url!, statusCode: 307, httpVersion: nil, headerFields: ["Location": target.absoluteString])!
        if request.url?.host != target.host {
            var next = request
            next.url = target
            client?.urlProtocol(self, wasRedirectedTo: next, redirectResponse: response)
        }
        // When the session refuses to follow, the redirect itself is the answer
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
