@_spi(ClikgateEngage) import Clikgate
import XCTest
@_spi(ClikgateWrapper) @testable import ClikgateMessages

/// What a message call says about who is asking.
final class BridgeTests: XCTestCase {
    func testMessageCallsCarryTheKeyTheVersionAndTheInstallationAndNeverTheIdentityToken() throws {
        let token = "eyJhbGciOiJFZERTQSJ9.customer-42.c2lnbmF0dXJl"
        let image = try XCTUnwrap(MsgAssetRef(sha256: String(repeating: "a", count: 64), bytes: 10))
        let paths = ["v1/sdk/inapp/manifest", "v1/sdk/inapp/keys", "v1/sdk/inapp/events", "v1/sdk/inapp/arrival", "v1/sdk/inapp/report",
                     "v1/sdk/inapp/pair", MsgURLSessionAssetFetcher.path(image)]
        for native in [nil, "ios/2.2.0"] as [String?] {
            // An app that told the core who its signed-in customer is
            let context = ClikgateRequestContext(installationId: "6a1f0c2e-0000-4000-8000-000000000001", sdkKey: "cg_sdk_test_abc",
                                                 environment: "sandbox", apiBaseUrl: try XCTUnwrap(URL(string: "https://sdk.clikgate.com")),
                                                 identityToken: token, customerUserId: "customer-42",
                                                 sdkVersion: native == nil ? "ios/2.2.0" : "flutter/2.2.0", nativeSdkVersion: native)
            XCTAssertEqual(context.headers["Clikgate-Identity-Token"], token, "the core's own calls carry it")
            var expected = ["Clikgate-SDK-Key": context.sdkKey, "Clikgate-SDK-Version": context.sdkVersion,
                            "Clikgate-Installation-Id": context.installationId]
            if let native = native { expected["Clikgate-SDK-Native-Version"] = native }
            for path in paths {
                // The manifest call also says which Clikgate Engage asks, and the oldest Clikgate SDK it works with
                var wanted = expected
                if path == "v1/sdk/inapp/manifest" {
                    wanted["Clikgate-Engage-Version"] = "1.0.0"
                    wanted["Clikgate-Engage-Requires-SDK"] = "2.1.8"
                }
                for method in ["GET", "POST"] {
                    let request = MsgLiveCoreHost.request(context, path: path, method: method)
                    XCTAssertEqual(request.allHTTPHeaderFields, wanted, path)
                    XCTAssertEqual(request.httpMethod, method)
                    XCTAssertEqual(request.url?.absoluteString, "https://sdk.clikgate.com/" + path)
                    var sent = request.url?.absoluteString ?? ""
                    for (name, value) in request.allHTTPHeaderFields ?? [String: String]() { sent += " " + name + " " + value }
                    XCTAssertFalse(sent.contains(token) || sent.contains("customer-42") || sent.lowercased().contains("identity"), path)
                }
            }
        }
    }

    func testAPackageThatWrapsTheAddOnIsNamedOnTheManifestCallAndNowhereElse() throws {
        addTeardownBlock { MsgAddOn.wrapper.value = [] }
        let context = ClikgateRequestContext(installationId: "6a1f0c2e-0000-4000-8000-000000000001", sdkKey: "cg_sdk_test_abc",
                                             environment: "sandbox", apiBaseUrl: try XCTUnwrap(URL(string: "https://sdk.clikgate.com")),
                                             identityToken: nil, customerUserId: nil, sdkVersion: "react-native/2.1.8", nativeSdkVersion: "ios/2.1.8")
        func headers(_ path: String) -> [String: String] { MsgLiveCoreHost.request(context, path: path, method: "GET").allHTTPHeaderFields ?? [:] }
        // A native app: no wrapper is named
        XCTAssertNil(headers("v1/sdk/inapp/manifest")["Clikgate-Engage-Wrapper"])
        XCTAssertNil(headers("v1/sdk/inapp/manifest")["Clikgate-Engage-Wrapper-Requires-SDK"])
        // Values that aren't what they should be change nothing
        for (name, version, needs) in [("React Native", "3.0.0", "2.1.8"), ("", "3.0.0", "2.1.8"), ("9native", "3.0.0", "2.1.8"), ("react_native", "3.0.0", "2.1.8"),
                                       (String(repeating: "a", count: 31), "3.0.0", "2.1.8"), ("react-native", "", "2.1.8"), ("react-native", "v3", "2.1.8"),
                                       ("react-native", "3.0.0\r\nX-Evil: 1", "2.1.8"), ("react-native", "3.0.0", ""), ("react-native", "3.0.0", "two"),
                                       ("react-native", "3.0.0", "2.1.8 "), ("react-native", "3.0.0", String(repeating: "1", count: 41)), ("react-native/x", "3.0.0", "2.1.8")] {
            XCTAssertFalse(ClikgateMessages.setWrapper(name: name, version: version, requiresSdk: needs), "\(name) \(version) \(needs)")
        }
        XCTAssertEqual(MsgAddOn.wrapper.value, [])
        XCTAssertNil(headers("v1/sdk/inapp/manifest")["Clikgate-Engage-Wrapper"])
        // The package says who it is: its name and version, and the oldest of its framework's Clikgate SDK it
        // works with, beside the add-on's own versions
        XCTAssertTrue(ClikgateMessages.setWrapper(name: "react-native", version: "3.0.0-beta.1+build", requiresSdk: "2.1.8"))
        let manifest = headers("v1/sdk/inapp/manifest")
        XCTAssertEqual(manifest["Clikgate-Engage-Wrapper"], "react-native/3.0.0-beta.1+build")
        XCTAssertEqual(manifest["Clikgate-Engage-Wrapper-Requires-SDK"], "2.1.8")
        XCTAssertEqual(manifest["Clikgate-Engage-Version"], MsgAddOn.version)
        XCTAssertEqual(manifest["Clikgate-Engage-Requires-SDK"], MsgAddOn.firstSDK)
        for path in ["v1/sdk/inapp/events", "v1/sdk/inapp/pair", "v1/sdk/inapp/previews", "v1/sdk/inapp/report"] {
            XCTAssertNil(headers(path)["Clikgate-Engage-Wrapper"], path)
            XCTAssertNil(headers(path)["Clikgate-Engage-Wrapper-Requires-SDK"], path)
        }
        // And a phone preview says which framework drew the message
        XCTAssertEqual(MsgAddOn.wrapper.value.last, "react_native")
        XCTAssertTrue(ClikgateMessages.setWrapper(name: "flutter", version: "1.0.0", requiresSdk: "2.1.8"))
        XCTAssertEqual(MsgAddOn.wrapper.value, ["flutter/1.0.0", "2.1.8", "flutter"])
        XCTAssertTrue(ClikgateMessages.setWrapper(name: "another", version: "1.0.0", requiresSdk: "2.1.8"))
        XCTAssertEqual(MsgAddOn.wrapper.value.last, "ios", "a framework Clikgate doesn't know draws with the iOS add-on")
    }

    func testMessageCallsAreHeldToTheSizeAndTimeLimitsWhileTheyArrive() {
        // The same loader as the images (its limits are tested with the images and the calls' answers): 4 MB, a
        // minute for a whole call, no redirect
        let server = MsgLiveServer()
        XCTAssertEqual(MsgLiveServer.maxBody, 4 * 1024 * 1024)
        XCTAssertEqual(server.liveSession().configuration.timeoutIntervalForResource, 60)
        XCTAssertEqual(server.liveSession().configuration.timeoutIntervalForRequest, 20)
        XCTAssertTrue(server.liveSession().delegate === server)
    }

    // MARK: The add-on and the Clikgate SDK

    func testTheAddOnNamesItselfTheSDKAndTheRangeThePodspecHoldsAppsTo() {
        XCTAssertEqual(MsgAddOn.sdk, Clikgate.sdkVersion)
        // The podspec says the same
        let podspec = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../ClikgateEngage.podspec").standardizedFileURL, encoding: .utf8)) ?? ""
        if !podspec.isEmpty {
            XCTAssertTrue(podspec.contains("s.version          = '\(MsgAddOn.version)'"))
            XCTAssertTrue(podspec.contains("s.dependency 'Clikgate', '>= \(MsgAddOn.firstSDK)', '< 3.0'"))
        }
    }
}
