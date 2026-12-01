@_spi(ClikgateEngage) import Clikgate
import XCTest
@testable import ClikgateMessages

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

    // MARK: The add-on and the Clikgate SDK

    func testTheAddOnWorksOnlyWithTheClikgateSDKVersionsItWasMadeFor() {
        XCTAssertTrue(MsgAddOn.works, "the SDK in this package: \(Clikgate.sdkVersion)")
        for version in ["2.1.8", "2.1.9", "2.1.10", "2.2.0", "2.10.0", "2.99.99", "2.1.8-beta.1"] {
            XCTAssertNil(MsgAddOn.refusal(sdk: version), version)
        }
        for version in ["2.1.7", "2.0.9", "1.9.9", "3.0.0", "3.2.0", "10.0.0", "2.1", "", "next", "2.x.1"] {
            let line = MsgAddOn.refusal(sdk: version)
            XCTAssertEqual(line, "Clikgate Engage 1.0.0 needs Clikgate SDK 2.1.8 or later, before 3.0 (this app has \(version)): in-app messages are off.",
                           version)
        }
        // The podspec says the same
        let podspec = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../ClikgateEngage.podspec").standardizedFileURL, encoding: .utf8)) ?? ""
        if !podspec.isEmpty {
            XCTAssertTrue(podspec.contains("s.version          = '\(MsgAddOn.version)'"))
            XCTAssertTrue(podspec.contains("s.dependency 'Clikgate', '>= \(MsgAddOn.firstSDK)', '< \(MsgAddOn.beforeMajor).0'"))
        }
    }
}
