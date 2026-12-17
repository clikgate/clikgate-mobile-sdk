import UIKit
import XCTest
@_spi(ClikgateBlocks) @testable import ClikgateMessages

/// The module's share of the app's start: at most 20 ms on the main thread, measured here on the drawing half
/// (the runtime, a place, the overlay host) in the two states an app can start in.
@MainActor
final class StartupTests: XCTestCase {
    /// The organisation's public keys as an app carries them: three, read on the main thread at the app's start
    /// (the measured time includes that).
    private let keys = TestSigner().keys + [TestKey(role: "live", name: "p256 live key 1", p256: true).text]

    private func milliseconds(_ work: () -> Void) -> Double {
        let start = DispatchTime.now().uptimeNanoseconds
        work()
        return Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
    }

    func testAnAppWithNoPublishedMessageStartsWithNoMessageWorkAtAll() throws {
        Stage.prepareProcess()
        let folder = TestFiles.folder(self)
        let host = FakeHost(activated: false)
        var services: MsgServices?
        var runtime: MsgRuntime?
        var place: MsgPlaceView?
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = UIViewController()
        window.isHidden = false
        let took = milliseconds {
            // Everything an app does at its start: the module comes up, a place is put on the first screen
            let made = MsgServices(host: host, assetDirectory: folder.appendingPathComponent("assets"), stateDirectory: folder.appendingPathComponent("state"))
            made.signing.setKeys(keys)
            let drawing = MsgRuntime(services: made)
            let view = MsgPlaceView(frame: CGRect(x: 0, y: 0, width: 390, height: 0))
            window.rootViewController?.view.addSubview(view)
            drawing.track(view)
            made.startIfActive()
            _ = made.gate.mayDraw
            _ = drawing.overlayHost(near: view)?.canPresent
            services = made; runtime = drawing; place = view
        }
        print("STARTUP not activated: \(String(format: "%.2f", took)) ms on the main thread (limit \(MsgLimits.startupMilliseconds) ms)")
        XCTAssertLessThan(took, MsgLimits.startupMilliseconds)
        // And nothing else happened: no file, no folder, nothing shown, nothing waiting in the background
        let drained = expectation(description: "drained")
        services?.queue.async { drained.fulfill() }
        wait(for: [drained], timeout: 5)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("assets").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("state").path))
        XCTAssertEqual(place?.isHidden, true)
        XCTAssertEqual(services?.gate.networkBlock, .notActivated)
        runtime?.ambient.invalidate()
        window.isHidden = true
    }

    func testAnAppWithLiveMessagesStartsWithItsWorkInTheBackground() throws {
        let stage = Stage(self)
        stage.storeImage()
        let request = try stage.request(stage.cardContent(), format: "inline_card", width: 358)
        let answered = expectation(description: "prepared")
        let folder = stage.folder
        var runtime: MsgRuntime?
        let took = milliseconds {
            let made = MsgServices(host: stage.host, assetDirectory: folder.appendingPathComponent("assets"), stateDirectory: folder.appendingPathComponent("state2"))
            made.signing.setKeys(keys)
            made.gate.setRemote(.active)
            let drawing = MsgRuntime(services: made)
            let view = MsgPlaceView(frame: CGRect(x: 0, y: 0, width: 358, height: 0))
            stage.root.view.addSubview(view)
            // The first message is asked for at once; its layout and its picture are worked out off the main thread
            drawing.prepare(request) { [weak view] prepared in
                if let prepared = prepared, let view = view { drawing.show(prepared, in: view, animated: false) }
                answered.fulfill()
            }
            runtime = drawing
        }
        print("STARTUP with a live message: \(String(format: "%.2f", took)) ms on the main thread (limit \(MsgLimits.startupMilliseconds) ms)")
        XCTAssertLessThan(took, MsgLimits.startupMilliseconds)
        wait(for: [answered], timeout: 15)
        XCTAssertLessThan(runtime?.services.guardian.longestMainThreadMilliseconds ?? 1e9, MsgLimits.startupMilliseconds,
                          "building the first message's views is inside the limit too")
        runtime?.ambient.invalidate()
    }
}
