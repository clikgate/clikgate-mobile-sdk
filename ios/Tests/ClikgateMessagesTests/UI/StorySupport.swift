import UIKit
import XCTest
@_spi(ClikgateBlocks) @testable import ClikgateMessages

/// A story player on a stage, with time the test moves by hand, and everything it says written down.
@MainActor
final class StoryStage: MsgStoryListener, MsgStoryChrome, MsgStoryProgress {
    let stage: Stage
    let time = ManualTime()
    let host: MsgStoryHost
    /// Why each request was closed.
    var closed: [String] = []
    /// "part story/index first|again" and "left story/index reason watched|-", in order.
    var log: [String] = []
    /// Every preparation asked for: "id check" or "id draw", with the width.
    var asked: [(part: String, pictures: Bool, width: CGFloat)] = []
    /// The parts that can't be prepared.
    var broken: Set<String> = []
    /// Prepared parts that hold decoded pictures and are still alive.
    let pictured = NSHashTable<MsgPrepared>.weakObjects()
    /// How many of them there are. (Asked inside a pool of its own: the list of them would keep them alive until the
    /// test's own pool is emptied.)
    var picturesHeld: Int { autoreleasepool { pictured.allObjects.count } }
    var decorated: [String] = []
    weak var controls: MsgStoryControls?
    var progress: [(index: Int, count: Int, milliseconds: Int, elapsed: Int, running: Bool)] = []
    var assisted: Bool?
    var untappable: [String] = []

    init(_ test: XCTestCase, manual: Bool = true) {
        let stage = Stage(test)
        self.stage = stage
        let time = self.time
        host = manual ? MsgStoryHost(runtime: stage.runtime, now: { time.milliseconds }, after: { time.after($0, $1) }) : MsgStoryHost(runtime: stage.runtime)
        stage.runtime.storyHost = host
        stage.runtime.performer = performer
        host.listener = self
        host.moves = { true }
        stage.storeImage()
    }

    final class Performer: MsgActionPerforming {
        var done: [String] = []
        func perform(_ action: MsgSafeAction, message: MsgRef, blockId: String?) { done.append(blockId ?? "") }
    }

    let performer = Performer()

    var texts: [String: String] {
        var all = stage.texts
        all["l_tap"] = "Open the offer"
        return all
    }

    /// A part: a full-screen layout with a picture, words, a button that opens a screen of the app and one that closes.
    func part(_ id: String, milliseconds: Int = 0, picture: Bool = true, content: [String: Any]? = nil) -> MsgStoryPart {
        let layout = content ?? stage.cardContent(picture: picture, suffix: "_" + id)
        return MsgStoryPart(id: id, milliseconds: milliseconds) { [unowned self] width, pictures, done in
            self.asked.append((id, pictures, width))
            guard !self.broken.contains(id), let request = try? self.stage.request(layout, format: "full_screen", width: width) else { return done(nil) }
            request.env.texts = self.texts
            request.env.untappable = self.untappable
            request.decodes = pictures
            self.stage.runtime.prepare(request) { [weak self] prepared in
                if pictures, let prepared = prepared { self?.pictured.add(prepared) }
                done(prepared)
            }
        }
    }

    func story(_ name: String, _ parts: [MsgStoryPart], seen: Bool = false) -> MsgStory {
        MsgStory(ref: MsgRef(id: TestIds.make("iam_", name), version: 1), parts: parts, seen: seen)
    }

    private var names: [String: String] = [:]

    @discardableResult
    func open(_ stories: [MsgStory], start: Int = 0, names: [String]? = nil) -> Bool {
        for (index, story) in stories.enumerated() { self.names[story.ref.id] = names?[index] ?? "\(index)" }
        let request = MsgStoryRequest(stories: stories, start: start)
        request.near = stage.root.view
        request.onClosed = { [weak self] in self?.closed.append($0) }
        return host.open(request)
    }

    /// Three parts of one story, open and showing its first.
    func openThree(_ test: XCTestCase, milliseconds: [Int] = [0, 0, 0]) {
        let parts = milliseconds.enumerated().map { part("p\($0.offset)", milliseconds: $0.element) }
        XCTAssertTrue(open([story("A", parts)]))
        test.wait(10, "the story to open") { self.host.isOpen }
    }

    /// Waits until the part that came up last is `part` of story `story`.
    func waitPart(_ test: XCTestCase, _ story: Int = 0, _ part: Int, file: StaticString = #filePath, line: UInt = #line) {
        let want = "part \(story)/\(part) "
        test.wait(10, want, until: { self.log.last { $0.hasPrefix("part") }?.hasPrefix(want) == true }, file: file, line: line)
    }

    /// A point of the story's window, `share` of the way across, where nothing takes taps itself.
    func free(_ share: CGFloat) -> CGPoint {
        let x = size.width * share
        var y = size.height - 12
        while y > 0, let surface = host.currentSurface, surface.tappable(at: controller.view.convert(CGPoint(x: x, y: y), to: surface)) != nil { y -= 8 }
        return CGPoint(x: x, y: y)
    }

    var controller: MsgStoryController { host.controller! }
    var size: CGSize { controller.view.bounds.size }

    /// The middle of a block of the part that is up, in the story's window.
    func center(of block: String) -> CGPoint? {
        guard let surface = host.currentSurface else { return nil }
        for view in surface.subviews.flatMap({ [$0] + $0.subviews }) {
            if let box = view as? MsgBoxView, box.box.id == block { return box.convert(CGPoint(x: box.bounds.midX, y: box.bounds.midY), to: controller.view) }
        }
        return nil
    }

    func view(of block: String) -> MsgBoxView? {
        guard let surface = host.currentSurface else { return nil }
        return surface.subviews.flatMap { [$0] + $0.subviews }.compactMap { $0 as? MsgBoxView }.first { $0.box.id == block }
    }

    /// A quick tap at `point`.
    func tap(_ point: CGPoint) {
        host.touchBegan(point)
        time.advance(60)
        host.touchEnded(point)
    }

    /// A finger from `from` to `to` in `milliseconds`, lifted there.
    func drag(from: CGPoint, to: CGPoint, milliseconds: Int = 400, lift: Bool = true) {
        host.touchBegan(from)
        for step in 1...4 {
            time.advance(milliseconds / 4)
            let share = CGFloat(step) / 4
            host.touchMoved(CGPoint(x: from.x + (to.x - from.x) * share, y: from.y + (to.y - from.y) * share))
        }
        if lift { host.touchEnded(to) }
    }

    // MARK: What the player says

    func storyPart(_ story: MsgRef, show: Int, partId: String, index: Int, count: Int, first: Bool) {
        log.append("part \(names[story.id] ?? "?")/\(index) \(first ? "first" : "again")")
    }

    func storyLeft(_ story: MsgRef, show: Int, partId: String, index: Int, reason: String, watched: Bool) {
        log.append("left \(names[story.id] ?? "?")/\(index) \(reason) \(watched ? "watched" : "-")")
    }

    func decorate(_ view: UIView, story: MsgStory, controls: MsgStoryControls) -> MsgStoryProgress? {
        decorated.append(names[story.ref.id] ?? "?")
        self.controls = controls
        let bar = UIView(frame: CGRect(x: 0, y: 0, width: 40, height: 4))
        bar.tag = 77
        view.addSubview(bar)
        return self
    }

    func part(_ index: Int, of count: Int, milliseconds: Int, elapsed: Int, running: Bool) {
        progress.append((index, count, milliseconds, elapsed, running))
    }

    func assist(_ on: Bool) { assisted = on }
}
