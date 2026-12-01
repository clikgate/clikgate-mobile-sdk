import XCTest
@testable import ClikgateMessages

final class GateTests: XCTestCase {
    private func gate(activated: Bool = true, plist: Bool = true, sentinel: MsgCrashSentinel? = nil)
        -> (MsgGate, FakeHost, MsgBreaker) {
        let host = FakeHost(activated: activated), breaker = MsgBreaker()
        return (MsgGate(host: host, breaker: breaker, sentinel: sentinel, enabledInInfoPlist: plist), host, breaker)
    }

    func testNothingIsAllowedUntilTheFirstMessageIsPublished() {
        let (gate, host, _) = gate(activated: false)
        XCTAssertEqual(gate.networkBlock, .notActivated)
        XCTAssertFalse(gate.mayUseNetwork)
        XCTAssertFalse(gate.mayDownload)
        XCTAssertFalse(gate.mayDraw)
        // Publishing the first message turns the core's switch on at its next configuration fetch
        host.set(MsgGate.featureKey, true)
        XCTAssertTrue(gate.mayUseNetwork)
        XCTAssertEqual(gate.downloadBlock, .waitingForManifest)
    }

    func testAPairedTestPhoneIsAwakeBeforeAnythingIsPublished() {
        let (gate, _, _) = gate(activated: false)
        XCTAssertEqual(gate.networkBlock, .notActivated)
        gate.setPairedTestDevice(true)
        XCTAssertTrue(gate.mayUseNetwork)
        XCTAssertEqual(gate.drawBlock, .waitingForManifest)
        gate.setRemote(.active)
        XCTAssertTrue(gate.mayDraw)
        // The switch in the app still wins
        gate.setEnabledInApp(false)
        XCTAssertFalse(gate.mayUseNetwork)
        gate.setEnabledInApp(true)
        gate.setPairedTestDevice(false)
        XCTAssertEqual(gate.networkBlock, .notActivated)
    }

    func testWithoutTheOrganisationsSigningKeysTheModuleStaysOff() {
        // No message could be trusted, so none is asked for: no network call, nothing drawn
        let host = FakeHost(activated: true), breaker = MsgBreaker(), signing = MsgSigning(identifier: TestSigner.bundleId)
        let gate = MsgGate(host: host, breaker: breaker, signing: signing)
        XCTAssertEqual(gate.networkBlock, .noSigningKeys)
        XCTAssertFalse(gate.mayUseNetwork)
        gate.setRemote(.active)
        gate.setPairedTestDevice(true)
        XCTAssertFalse(gate.mayDownload)
        XCTAssertFalse(gate.mayDraw, "not even for a paired test phone")
        // Texts that aren't keys change nothing
        signing.setKeys(["", "cgpk_live_", "not a key", "cgsk_live_" + String(repeating: "a", count: 60)])
        XCTAssertEqual(gate.networkBlock, .noSigningKeys)
        XCTAssertTrue(signing.keyIds.isEmpty)
        signing.setKeys(TestSigner().keys)
        XCTAssertTrue(gate.mayUseNetwork)
        XCTAssertTrue(gate.mayDraw)
        // The switch in the app still comes first
        gate.setEnabledInApp(false)
        XCTAssertEqual(gate.networkBlock, .switchedOffInApp)
    }

    func testAnUnknownFeatureKeyIsOff() {
        let host = FakeHost(activated: true)
        XCTAssertFalse(host.isFeatureEnabled("something_else"))
    }

    func testTheManifestDecidesDownloadsAndDrawing() {
        let (gate, _, _) = gate()
        XCTAssertTrue(gate.mayUseNetwork)
        XCTAssertFalse(gate.mayDraw)
        gate.setRemote(.active)
        XCTAssertTrue(gate.mayDownload)
        XCTAssertTrue(gate.mayDraw)
        for (reason, block) in [("paused", MsgGateBlock.paused), ("stopped", .stopped), ("nothing_published", .nothingPublished),
                                ("unavailable", .unavailable), ("something_new", .unavailable)] {
            gate.setRemote(.from(active: false, reason: reason))
            XCTAssertEqual(gate.drawBlock, block, reason)
            XCTAssertFalse(gate.mayDownload)
            // Still asks for the manifest, so switching back on reaches the phone
            XCTAssertTrue(gate.mayUseNetwork)
        }
        gate.setRemote(.from(active: true, reason: nil))
        XCTAssertTrue(gate.mayDraw)
    }

    func testTheSwitchInCodeStopsEverything() {
        let (gate, _, _) = gate()
        gate.setRemote(.active)
        gate.setEnabledInApp(false)
        XCTAssertEqual(gate.networkBlock, .switchedOffInApp)
        XCTAssertFalse(gate.mayUseNetwork)
        XCTAssertFalse(gate.mayDraw)
        XCTAssertFalse(gate.isEnabledInApp)
        gate.setEnabledInApp(true)
        XCTAssertTrue(gate.mayDraw)
    }

    func testTheInfoPlistSwitch() {
        let (gate, host, _) = gate(plist: false)
        gate.setRemote(.active)
        XCTAssertEqual(gate.networkBlock, .switchedOffInApp)
        // Off in the app means the core isn't even asked
        XCTAssertEqual(host.timesAsked, 0)
        XCTAssertTrue(MsgGate.enabledInInfoPlist(Bundle(for: GateTests.self)))
    }

    func testTheBreakerClosesTheGate() {
        let (gate, _, breaker) = gate()
        gate.setRemote(.active)
        breaker.trip(.renderTimeout)
        XCTAssertEqual(gate.networkBlock, .circuitOpen)
        XCTAssertFalse(gate.mayDraw)
    }

    func testListenersHearOnlyChangesOfMayDraw() {
        let (gate, host, breaker) = gate()
        let heard = Locked<[Bool]>([])
        gate.onDrawingChange { heard.value.append($0) }
        gate.setRemote(.active)
        gate.setRemote(.active)
        gate.setEnabledInApp(false)
        gate.setEnabledInApp(false)
        gate.setEnabledInApp(true)
        host.set(MsgGate.featureKey, false)
        gate.refresh()   // the core's switch has no callback: the module asks again at natural moments
        gate.refresh()
        host.set(MsgGate.featureKey, true)
        gate.refresh()
        breaker.trip(.renderFailed)
        XCTAssertEqual(heard.value, [true, false, true, false, true, false])
    }

    // MARK: Crash sentinel

    func testAnEndDuringDrawingOnTwoLaunchesInARowPausesDrawingForADay() {
        let folder = TestFiles.folder(self)
        let now = Locked(Date(timeIntervalSince1970: 1_800_000_000))
        func launch() -> MsgCrashSentinel { MsgCrashSentinel(directory: folder, now: { now.value }) }

        var sentinel = launch()
        XCTAssertFalse(sentinel.load())
        sentinel.willDraw()          // …and the app ends here

        sentinel = launch()
        XCTAssertTrue(sentinel.load())
        XCTAssertFalse(sentinel.isBlocked, "one strike isn't enough")
        sentinel.willDraw()          // …and again

        sentinel = launch()
        XCTAssertTrue(sentinel.load())
        XCTAssertTrue(sentinel.isBlocked)
        let (gate, _, _) = gate(sentinel: sentinel)
        gate.setRemote(.active)
        XCTAssertEqual(gate.drawBlock, .previousCrash)
        XCTAssertTrue(gate.mayUseNetwork, "the manifest is still read, so a pause or a fix reaches the phone")

        // The pause survives a relaunch and ends after a day
        sentinel = launch()
        XCTAssertFalse(sentinel.load())
        XCTAssertTrue(sentinel.isBlocked)
        now.value = now.value.addingTimeInterval(MsgCrashSentinel.blockSeconds + 1)
        XCTAssertFalse(sentinel.isBlocked)
    }

    func testADrawThatSettlesClearsTheNoteAndTheStrikes() {
        let folder = TestFiles.folder(self)
        var sentinel = MsgCrashSentinel(directory: folder)
        sentinel.load()
        sentinel.willDraw()
        sentinel = MsgCrashSentinel(directory: folder)
        XCTAssertTrue(sentinel.load())       // strike one
        sentinel.willDraw()
        sentinel.didSettle()                  // this time drawing went fine
        sentinel = MsgCrashSentinel(directory: folder)
        XCTAssertFalse(sentinel.load())
        sentinel.willDraw()
        sentinel = MsgCrashSentinel(directory: folder)
        XCTAssertTrue(sentinel.load())
        XCTAssertFalse(sentinel.isBlocked, "the earlier strike was cleared, so this is strike one again")
    }

    func testLeavingTheForegroundIsNotACrash() {
        let folder = TestFiles.folder(self)
        var sentinel = MsgCrashSentinel(directory: folder)
        sentinel.load()
        sentinel.willDraw()
        sentinel.standDown()                  // the app went to the background, then the system ended it
        sentinel = MsgCrashSentinel(directory: folder)
        XCTAssertFalse(sentinel.load())
    }

    func testNothingIsWrittenBeforeTheNoteWasRead() {
        let folder = TestFiles.folder(self)
        let sentinel = MsgCrashSentinel(directory: folder)
        sentinel.willDraw()
        sentinel.didSettle()
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("drawing.json").path))
        XCTAssertFalse(sentinel.isBlocked)
    }

    // MARK: Services

    func testCreatingTheServicesTouchesNoFileAndAsksNothingOfTheNetwork() {
        let folder = TestFiles.folder(self)
        let assets = folder.appendingPathComponent("assets"), state = folder.appendingPathComponent("state")
        let host = FakeHost(activated: false)
        let services = MsgServices(host: host, assetDirectory: assets, stateDirectory: state)
        services.startIfActive()
        let done = expectation(description: "queue drained")
        services.queue.async { done.fulfill() }
        wait(for: [done], timeout: 5)
        XCTAssertFalse(FileManager.default.fileExists(atPath: assets.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: state.path))
        XCTAssertFalse(services.gate.mayUseNetwork)
    }

    func testAPreviousCrashIsReportedOnceTheModuleIsActive() {
        let folder = TestFiles.folder(self)
        let state = folder.appendingPathComponent("state")
        for _ in 0..<2 {
            let earlier = MsgCrashSentinel(directory: state)
            earlier.load()
            earlier.willDraw()
        }
        let services = MsgServices(host: FakeHost(activated: true), assetDirectory: folder.appendingPathComponent("assets"), stateDirectory: state)
            .withKeys()
        let reports = SkipCollector()
        services.guardian.setReporter(reports)
        services.gate.setRemote(.active)
        services.startIfActive()
        wait(5, "the crash note to be read") { reports.reasons == [.previousCrash] }
        XCTAssertEqual(services.gate.drawBlock, .previousCrash)
    }
}

final class PairCodeTests: XCTestCase {
    func testTheCodeIsReadFromTheQrCodeOrAsTyped() {
        XCTAssertEqual(MsgPairCode.parse("clikgate-pair:AB12CD"), "AB12CD")
        XCTAssertEqual(MsgPairCode.parse("  Clikgate-Pair: ab12cd34 \n"), "AB12CD34")
        XCTAssertEqual(MsgPairCode.parse("ab12cd"), "AB12CD")
        XCTAssertEqual(MsgPairCode.parse("ABCDEFGH1234"), "ABCDEFGH1234")
    }

    func testAnythingElseIsNotACode() {
        for text in ["", "clikgate-pair:", "abc", "ABCDEFGH12345", "AB 12 CD", "AB12-CD", "https://example.com/AB12CD", "clikgate-pair:../../x",
                     "clikgate-pair:AB12CD?x=1", "javascript:alert(1)"] {
            XCTAssertNil(MsgPairCode.parse(text), text)
        }
    }
}
