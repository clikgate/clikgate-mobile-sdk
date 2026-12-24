import XCTest
@_spi(ClikgateEngage) @testable import Clikgate

/// The SDK key and everything the SDK sends go out over https. Another address for the API counts in a development
/// build only (a simulator, or a build signed for development or testing).
final class ApiAddressTests: XCTestCase {
    var h: Harness!
    let server = StubServer.shared

    override func setUp() {
        super.setUp()
        server.reset()
        h = Harness()
    }

    override func tearDown() {
        h.cleanUp()
        super.tearDown()
    }

    private func address(_ given: String, channel: String) async throws -> String {
        server.reset()
        h.cleanUp()
        h = Harness()
        h.installFacts.channelValue = channel
        stubHappyPath()
        let options = ClikgateOptions(apiBaseUrl: try XCTUnwrap(URL(string: given)), linkDomains: ["inv.myapp.com"], logLevel: .none)
        let core = h.makeCore(options: options)
        await core.start(startTimers: false)
        return try await core.requestContext(wait: false).apiBaseUrl.absoluteString
    }

    func testAnAddressThatIsNotHttpsIsNeverUsedInAStoreOrTestFlightBuild() async throws {
        for channel in ["app_store", "testflight"] {
            for given in ["http://sdk.clikgate.com", "http://staging.example.com:8000", "http://192.168.1.20:8000", "http://localhost:8000",
                          "ftp://sdk.example.com", "ws://sdk.example.com", "sdk.example.com"] {
                let used = try await address(given, channel: channel)
                XCTAssertEqual(used, "https://sdk.clikgate.com", "\(given) in a \(channel) build")
            }
        }
    }

    func testAnHttpsAddressIsUsedAsGiven() async throws {
        for channel in ["app_store", "testflight", "xcode"] {
            let used = try await address("https://sdk.staging.example.com", channel: channel)
            XCTAssertEqual(used, "https://sdk.staging.example.com", channel)
        }
    }

    func testADevelopmentBuildMayUseALocalAddress() async throws {
        let used = try await address("http://192.168.1.20:8000", channel: "xcode")
        XCTAssertEqual(used, "http://192.168.1.20:8000")
    }

    func testCallsGoToTheAddressThatIsUsed() async throws {
        h.installFacts.channelValue = "app_store"
        stubHappyPath()
        let seen = LogLines()
        h.logger.testSink = { seen.add($0) }
        let core = h.makeCore(options: ClikgateOptions(apiBaseUrl: URL(string: "http://sdk.example.com")!, logLevel: .none))
        await core.start(startTimers: false)
        XCTAssertEqual(server.requests("POST /v1/sdk/install").count, 1)
        XCTAssertTrue(seen.all.contains { $0.contains("apiBaseUrl must be https") })
    }
}
