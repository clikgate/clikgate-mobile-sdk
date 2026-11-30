import UIKit
import XCTest

/// The harness's entry point. `bin/clikgate-ios-preview-harness render --jobs <batch>` runs this test inside the
/// iOS Simulator with the batch folder in `CLIKGATE_PREVIEW_JOBS`; it draws every job of the batch in this process.
/// Run without a batch (as part of an ordinary test run) it has nothing to draw and returns.
@MainActor
final class RenderJobs: XCTestCase {
    func testRenderJobs() {
        let environment = ProcessInfo.processInfo.environment
        guard let batch = environment["CLIKGATE_PREVIEW_JOBS"], !batch.isEmpty else { return }
        #if targetEnvironment(macCatalyst)
        // A Mac Catalyst test is a bare process: AppKit's application object must exist before windows and scroll
        // views are made
        if let application = NSClassFromString("NSApplication") as? NSObject.Type {
            _ = application.perform(NSSelectorFromString("sharedApplication"))
        }
        #endif
        // One window stays for the whole batch, so the scene doesn't go away between jobs
        let anchor = UIWindow(frame: CGRect(x: 0, y: 0, width: 10, height: 10))
        anchor.isHidden = false
        defer { anchor.isHidden = true }
        let renderer = PreviewRenderer(version: environment["CLIKGATE_PREVIEW_RENDERER_VERSION"] ?? "dev")
        renderer.render(batch: URL(fileURLWithPath: batch, isDirectory: true))
    }
}
