import UIKit

/// One opening of stories over the app: the row it moves through, what was counted of it and the part that is up.
@MainActor
final class MsgStoryShowing {
    let row: [MsgEntry]
    /// Opened by a tap on a circle (the person asked: no pop-up limit counts it).
    let fromCircle: Bool
    /// It counts against the pop-ups of the session (a trigger opened it).
    let counts: Bool
    var show = -1
    /// The story that is up.
    var up: MsgEntry?
    var current: String?
    var partId: String?
    var tracker: MsgViewTracker?
    var followOn: MsgEntry?
    /// A story previewed on a paired phone: what its parts came out as.
    var preview: MsgStoryPreview?

    init(row: [MsgEntry], fromCircle: Bool, counts: Bool) {
        self.row = row
        self.fromCircle = fromCircle
        self.counts = counts
    }

    /// The story `id` is (or is about to be) the one up.
    func isOpen(_ id: String) -> Bool { current == id || (current == nil && row.contains { $0.id == id }) }

    /// The part of story `id` that is up.
    func part(of id: String) -> String? { current == id ? partId : nil }
}

/// What "Preview on my phone" gathers of a story part by part: each part's checks, and the first part's picture.
@MainActor
final class MsgStoryPreview {
    let id: String
    let count: Int
    var look: String?
    var png: Data?
    /// The parts seen so far: their ids, what is sent of each, and whether every one passed.
    var ids: [String] = [], parts: [String] = []
    var passed = true
    var sent = false

    init(id: String, count: Int) {
        self.id = id
        self.count = count
    }
}

extension MsgPresenter: MsgStoryListener {
    // MARK: Circles

    private func storyKey(_ entry: MsgEntry) -> String { entry.id + ":" + String(entry.version) }

    /// The stories that place `key` shows as circles now, in their order (not seen first, then by priority), at
    /// most eight; nil when there are none. A story is offered only when every picture of every part is stored and
    /// verified, and its dates, audience and words allow it. Showing circles counts no view and no limit.
    func storyRow(_ key: String) -> [MsgEntry]? {
        guard let manifest = manifest, manifest.active else { return nil }
        var list: [MsgEntry] = []
        for entry in manifest.entries where entry.story != nil && entry.placeKey == key && !entry.followOnOnly && storyAllowed(entry) {
            list.append(entry)
        }
        guard !list.isEmpty else { return nil }
        // Not seen first, then the more important, then by id (a few entries: placed one by one)
        var rank: [Int] = []
        var ordered: [MsgEntry] = []
        for entry in list {
            let score = (ledger.hasSeen(storyKey(entry)) ? 0 : 4) + entry.priority
            var at = 0
            while at < ordered.count, rank[at] > score || rank[at] == score && ordered[at].id < entry.id { at += 1 }
            // (Put at its place by moving the later ones up one)
            rank.append(score)
            ordered.append(entry)
            var move = rank.count - 1
            while move > at {
                rank[move] = rank[move - 1]
                ordered[move] = ordered[move - 1]
                move -= 1
            }
            rank[at] = score
            ordered[at] = entry
        }
        while ordered.count > 8 { ordered.removeLast() }
        return ordered
    }

    /// What lets a story show now, besides its limits (a circle shows whatever they say).
    private func storyAllowed(_ entry: MsgEntry) -> Bool {
        guard usable.has(entry.id), !unfilled.has(entry.id), !entry.isPreview || pairedNow, storyLabel(entry) != nil else { return false }
        let now = Date()
        if let start = entry.notBefore, now < start { return false }
        if let end = entry.notAfter, now >= end { return false }
        guard checker.allows(entry.schedule),
              MsgRules.conditionsAllow(entry.conditions, appVersion: appVersion, appLanguage: appLanguage,
                                       phoneLanguage: MsgLanguages.phoneLanguage(), device: deviceType) else { return false }
        // Every part's pictures, stored and verified
        return isReady(entry, entry.layout)
    }

    /// A story's label in the language it is shown in; nil when it has none.
    func storyLabel(_ entry: MsgEntry) -> String? {
        guard let story = entry.story, let choice = choice(entry) else { return nil }
        let label = (entry.words(choice.key)[story.labelId] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return label.isEmpty ? nil : label
    }

    /// Shows the circles of `row` in the place of `slot` (the same row again changes nothing).
    func showCircles(_ row: [MsgEntry], in slot: MsgSlot, force: Bool) {
        let traits = slot.place?.traitCollection ?? UIScreen.main.traitCollection
        let dark = theme.appearance == .dark || theme.appearance == .system && traits.userInterfaceStyle == .dark
        let accent = theme.color("primary", isDark: dark)
        let rtl = MsgLanguages.isRTL(appLanguage)
        let scale = min(MsgRuntime.textScale(traits), manifest?.settings.textScaleCap ?? 1.3)
        let screen = Double(UIScreen.main.scale)
        var circles: [(label: String, seen: Bool)] = []
        var pictures: [MsgAssetRef?] = []
        var key = String(accent.red) + "," + String(accent.green) + "," + String(accent.blue) + (rtl ? "r" : "l") + String(scale) + (dark ? "d" : "")
        for entry in row {
            let label = storyLabel(entry) ?? ""
            let seen = ledger.hasSeen(storyKey(entry))
            let asset = entry.story?.thumbnail.flatMap { entry.asset(entry.imageOverride(choice(entry)?.key, $0) ?? $0, scale: screen) }
            circles.append((label, seen))
            pictures.append(asset)
            key += "|" + storyKey(entry) + (seen ? "+" : "-") + label + (asset?.sha256 ?? "")
        }
        guard force || slot.circles != key else { return }
        slot.circles = key
        let view = MsgStoryCirclesView(circles, accent: UIColor(cgColor: accent.cgColor), rtl: rtl, textScale: CGFloat(scale), language: appLanguage)
        view.onOpen = { [weak self] index in self?.openStories(row, at: index, fromCircle: true, counts: false) }
        loadThumbnails(view, pictures, row)
        if let place = slot.place {
            runtime.track(place)
            place.owner = self
            let ref = row[0].ref
            _ = services.guardian.runTimed(.placeAttach, ref) { () -> Bool in
                place.show(view, height: view.height, animated: true)
                return true
            }
        } else if let deliver = slot.deliverRow {
            slot.pendingRow = (view, view.height)
            deliver(view, view.height)
        }
    }

    /// Decodes each circle's picture off the main thread, at the circle's size, within the module's image memory.
    private func loadThumbnails(_ view: MsgStoryCirclesView, _ pictures: [MsgAssetRef?], _ row: [MsgEntry]) {
        let store = services.store, decoder = services.decoder, guardian = services.guardian
        let side = Int((MsgStoryCirclesView.ring * UIScreen.main.scale).rounded(.up))
        for (index, picture) in pictures.enumerated() {
            guard let ref = picture else { continue }
            let message = row[index].ref
            services.queue.async {
                let decoded: MsgDecodedImage? = guardian.run(.imageDecode, message) {
                    try decoder.decode(try store.verifiedFile(ref), checksum: ref.sha256, boxWidth: side, boxHeight: side, fit: .cover)
                }
                guard let image = decoded else { return }
                MsgMain.run { [weak view] in view?.setPicture(image, at: index) }
            }
        }
    }

    // MARK: Opening

    /// Opens story `at` of `row` over the screen in front: a tap on a circle (`fromCircle`), a trigger, "Show now"
    /// or a follow-on. Each part is drawn from the signed, verified story alone, through the ordinary preparation.
    func openStories(_ row: [MsgEntry], at start: Int, fromCircle: Bool, counts: Bool) {
        guard services.gate.mayDraw, popUpsAllowed, storyShowing == nil, row.indices.contains(start) else {
            return MsgDebugLog.note(row.indices.contains(start) ? row[start].id : nil, "the story can't open now")
        }
        let host = installStories()
        let showing = MsgStoryShowing(row: row, fromCircle: fromCircle, counts: counts)
        var stories: [MsgStory] = []
        for entry in row {
            var parts: [MsgStoryPart] = []
            for part in entry.story?.parts ?? [] {
                parts.append(MsgStoryPart(id: part.id, milliseconds: part.milliseconds) { [weak self] width, pictures, done in
                    // From the message as it is listed now: one withdrawn or changed meanwhile isn't drawn
                    guard let self = self, self.manifest?.entry(entry.id)?.stamp == entry.stamp else { return done(nil) }
                    // (Nothing here keeps what comes back: the player alone holds the part that is up and the next)
                    self.prepare(entry, layout: part.layout, width: width, anchor: host.controller?.view, decodes: pictures) { prepared, _ in done(prepared) }
                })
            }
            stories.append(MsgStory(ref: entry.ref, parts: parts, seen: ledger.hasSeen(storyKey(entry))))
        }
        let request = MsgStoryRequest(stories: stories, start: start)
        request.near = overlayAnchor()
        // Around a part's column: its own colour, else its root's, else the theme's surface
        request.backdrop = { [weak self] prepared in
            prepared.layout.background.map { UIColor(cgColor: $0.cgColor) } ?? self?.backdrop(prepared)
        }
        request.onClosed = { [weak self, weak showing] reason in self?.storyClosed(showing, reason) }
        storyShowing = showing
        if !host.open(request) {
            storyShowing = nil
            MsgDebugLog.note(row[start].id, "the story can't open now")
        }
    }

    /// The story that is up is looked at again (another manifest came, an end may have passed, it just came up):
    /// it stays while what let it show still does (it is listed and signed, its end hasn't come, a preview is on a
    /// phone that is still paired). Else it closes, as a pop-up does. (One listed in another version closes at its next part.)
    func storyCheck() {
        if let entry = storyShowing?.up, !storyAllowed(entry) { runtime.storyHost?.dismiss(MsgStoryEnd.gone) }
    }

    /// The player, set up for this presenter the first time a story opens.
    private func installStories() -> MsgStoryHost {
        let host = runtime.stories
        if host.listener == nil { host.listener = self }
        if host.chrome == nil { host.chrome = MsgStoryHeader(presenter: self) }
        if host.allowed == nil { host.allowed = { [weak self] in self?.popUpsAllowed != false } }
        if host.onAction == nil {
            host.onAction = { [weak self] action, ref, blockId in
                guard let self = self else { return true }
                if action.target.kind == .close {
                    self.tapped(ref, blockId: blockId, action: action)
                } else {
                    self.actions.perform(action, message: ref, blockId: blockId)
                }
                return true
            }
        }
        return host
    }

    private func storyClosed(_ showing: MsgStoryShowing?, _ reason: String) {
        guard let showing = showing else { return }
        showing.tracker?.stop()
        showing.tracker = nil
        finishPreview(showing)
        if storyShowing === showing { storyShowing = nil }
        MsgDebugLog.note(showing.current, "story closed: " + reason)
        if let next = showing.followOn { present(next, ignoreRules: true, followingOn: true) }
    }

    // MARK: What was shown

    func storyPart(_ story: MsgRef, show: Int, partId: String, index: Int, count: Int, first: Bool) {
        guard let showing = storyShowing, let entry = showing.row.first(where: { $0.id == story.id }) else { return }
        showing.up = entry
        showing.current = story.id
        showing.partId = partId
        if show != showing.show {
            // A story came up: opening it is one view, and its circle is grey from now on
            let firstStory = showing.show < 0
            showing.show = show
            showing.tracker?.stop()
            if let view = runtime.storyHost?.controller?.view {
                showing.tracker = track(view, entry: entry, choice: choice(entry), overlay: true, showing: MsgShowing(id: entry.id))
            }
            if firstStory, showing.counts { ledger.recordOverlay() }
            leaveAtEnd(entry)
            if !entry.isPreview {
                ledger.saw(storyKey(entry))
                ledger.markShown(entry.counted)
                saveLedger()
                refreshAll()
            }
            if entry.isPreview, showing.preview?.id != entry.id {
                finishPreview(showing)
                showing.preview = MsgStoryPreview(id: entry.id, count: count)
            }
        }
        guard first else { return }
        events.add("inapp_story_part_view", message: story, fields: ["slide_id": partId])
        if entry.isPreview { askStoryPart(entry, partId, showing) }
    }

    func storyLeft(_ story: MsgRef, show: Int, partId: String, index: Int, reason: String, watched: Bool) {
        // How far people get: where it was closed, or that it was watched to the end. A story sends no
        // `inapp_dismiss`
        if watched {
            events.add("inapp_story_complete", message: story)
        } else {
            events.add("inapp_story_close", message: story, fields: ["slide_id": partId])
        }
        saveLedger()
    }

    // MARK: Preview on my phone

    /// A part of a story previewed on this paired phone came up: its picture and checks are taken once it has settled.
    private func askStoryPart(_ entry: MsgEntry, _ partId: String, _ showing: MsgStoryShowing) {
        guard let fingerprint = entry.fingerprint else { return }
        MsgMain.after(0.6) { [weak self, weak showing] in
            guard let self = self, let showing = showing, let preview = showing.preview, preview.id == entry.id, !preview.sent,
                  self.services.signing.isPaired, self.previews["refused"] == nil, self.previews["stale " + fingerprint] == nil,
                  showing.part(of: entry.id) == partId, let host = self.runtime.storyHost, let surface = host.currentSurface,
                  let window = surface.window, let prepared = host.currentPrepared else { return }
            if preview.look == nil { preview.look = self.previewLook(entry, fingerprint, window, prepared.env, self.choice(entry)?.key) }
            let first = preview.png == nil && preview.parts.isEmpty
            self.runtime.picture(of: surface, prepared) { [weak self] png, fits, textWhole, imagesLoaded in
                let checks = MsgPresenter.checks(fits, textWhole, imagesLoaded), passed = fits && textWhole && imagesLoaded
                MsgMain.run { [weak self] in
                    guard !preview.sent, !preview.ids.contains(partId) else { return }
                    preview.ids.append(partId)
                    preview.parts.append("{\"part_id\":\"" + partId + "\",\"checks\":" + checks + "}")
                    preview.passed = preview.passed && passed
                    if first { preview.png = png }
                    if preview.parts.count >= preview.count { self?.sendStoryPreview(preview, fingerprint) }
                }
            }
        }
    }

    private func finishPreview(_ showing: MsgStoryShowing) {
        guard let preview = showing.preview, let entry = manifest?.entry(preview.id), let fingerprint = entry.fingerprint else { return }
        sendStoryPreview(preview, fingerprint)
    }

    /// The first part's picture with every part's checks. The whole story passes only when every part was seen and
    /// passed.
    private func sendStoryPreview(_ preview: MsgStoryPreview, _ fingerprint: String) {
        guard !preview.sent, let look = preview.look, preview.png != nil else { return }
        preview.sent = true
        let parts = preview.parts, all = parts.count >= preview.count && preview.passed
        let key = look + "|" + parts.joined()
        guard previews[key] == nil else { return }
        previews[key] = ""
        let checks = all ? MsgPresenter.checks(true, true, true) : MsgPresenter.checks(false, false, false)
        sendPreview(look, checks, preview.png, fingerprint: fingerprint, extra: ",\"parts\":[" + parts.joined(separator: ",") + "]")
    }

    // MARK: The app's own variables

    /// The variables the app can fill: names and descriptions only (values stay on the phone).
    func setLocalVariables(_ list: [(name: String, description: String?)]) {
        var kept: [(name: String, description: String?)] = []
        for item in list where MsgLocalValues.isName(item.name) && !kept.contains(where: { $0.name == item.name }) && kept.count < 200 {
            let about = item.description?.trimmingCharacters(in: .whitespacesAndNewlines).cut(200)
            kept.append((item.name, about?.isEmpty == false ? about : nil))
        }
        localVariables = kept
        services.locals.set(declared: kept.map { $0.name })
        MsgDebugLog.note(nil, "Local variables: names reported, values never sent")
        start()
        scheduleReport()
        refreshAll()
    }

    /// How the app gives its values: asked off the main thread, just before a message that uses them is drawn.
    func setValueSource(_ source: @escaping @Sendable ([String], @escaping @Sendable ([String: String?]) -> Void) -> Void) {
        services.locals.set(source: { (needed: [String], answer: @escaping @Sendable ([String: Any]?) -> Void) in
            source(needed) { (given: [String: String?]) in
                var out: [String: Any] = [:]
                for (name, value) in given {
                    if let value = value { out[name] = value }
                }
                #if DEBUG
                // Names and counts only, never a value
                var filled = 0
                for name in needed where (out[name] as? String)?.isEmpty == false { filled += 1 }
                let names: String = needed.joined(separator: ", ")
                let counts: String = String(filled) + " given, " + String(needed.count - filled) + " fallback)"
                MsgDebugLog.note(nil, "values asked: " + names + " (" + counts)
                #endif
                answer(out)
            }
        })
    }

    /// The names and descriptions, as the setup report and the variables report send them.
    func variablesJSON() -> [[String: Any]] {
        var out: [[String: Any]] = []
        for item in localVariables {
            var one: [String: Any] = ["name": item.name]
            if let about = item.description { one["description"] = about }
            out.append(one)
        }
        return out
    }

    /// Sends the names and descriptions with the app version to `v1/sdk/inapp/variables`, when they changed since
    /// they were last taken. Never a value.
    func reportVariables() {
        let list = variablesJSON()
        guard !list.isEmpty, let mode = mode else { return }
        var made: [String: Any] = ["variables": list]
        if let version = appVersion { made["app_version"] = version.cut(50) }
        let sent = MsgLoose(made)
        let file = stateRoot.appendingPathComponent(mode, isDirectory: true).appendingPathComponent("variables.json")
        let server = self.server, sending = variablesSending, queue = services.queue
        queue.async {
            let body = sent.value
            guard let data = try? JSONSerialization.data(withJSONObject: body, options: .sortedKeys) else { return }
            let hash = MsgDigest.sha256Hex(data)
            // (Nor while the same names are on their way: a second report before the answer would send them twice)
            guard (MsgFile.read(file) as? [String: Any])?.at("sent") as? String != hash,
                  !sending.value.has(hash) else { return }
            sending.value.append(hash)
            server.post("v1/sdk/inapp/variables", json: body) { response in
                if response?.isSuccess == true { MsgFile.write(["sent": hash], to: file) }
                queue.async { while let at = sending.value.firstIndex(of: hash) { sending.value.remove(at: at) } }
            }
        }
    }
}

// MARK: - Words

/// The SDK's own words around stories, in the app's language: 0 "Next", 1 "Back", 2 a circle not seen, 3 a circle
/// seen (`~` is the label). English, and the same words as the Android SDK, waiting for a native speaker's check.
enum MsgStoryWords {
    static func word(_ index: Int, _ language: String) -> String {
        let base = MsgLanguages.base(language)
        var found: [String] = []
        for row in """
            en/Next/Back/Story: ~, not seen/Story: ~, seen|fr/Suivant/Précédent/Story : ~, non vue/Story : ~, vue|\
            ha/Na gaba/Baya/Labari: ~, ba a gani ba/Labari: ~, an gani|ig/Nke ọzọ/Azụ/Akụkọ: ~, ịhụbeghị ya/Akụkọ: ~, ị hụla ya|\
            yo/Èyí tó kàn/Padà/Ìtàn: ~, o kò tíì wò ó/Ìtàn: ~, o ti wò ó|pcm/Next/Go back/Story: ~, you never see am/Story: ~, you don see am
            """.components(separatedBy: "|") {
            let words = row.components(separatedBy: "/")
            if found.isEmpty || words[0] == base { found = words }
            if words[0] == base { break }
        }
        return found[index + 1]
    }
}

// MARK: - Circles

/// A place's row of story circles: up to eight, sliding sideways when they don't all fit. A ring in the theme's
/// colour marks a story not seen yet, a grey one a story seen. Each circle is a button for screen readers
/// ("Story: Offers, not seen"), 76 points across, with its label under it. Showing the row is no view of any story.
@MainActor
final class MsgStoryCirclesView: UIScrollView {
    static let cell: CGFloat = 76, ring: CGFloat = 68, gap: CGFloat = 4, side: CGFloat = 12
    private(set) var cells: [MsgStoryCircle] = []
    let height: CGFloat
    private let rtl: Bool
    var onOpen: ((Int) -> Void)?

    init(_ circles: [(label: String, seen: Bool)], accent: UIColor, rtl: Bool, textScale: CGFloat, language: String) {
        self.rtl = rtl
        let font = UIFont.systemFont(ofSize: 12 * max(1, textScale), weight: .medium)
        height = (6 + Self.ring + 4 + font.lineHeight + 6).rounded(.up)
        super.init(frame: CGRect(x: 0, y: 0, width: 320, height: height))
        showsHorizontalScrollIndicator = false
        alwaysBounceHorizontal = false
        backgroundColor = .clear
        semanticContentAttribute = rtl ? .forceRightToLeft : .forceLeftToRight
        for (index, circle) in circles.enumerated() {
            let view = MsgStoryCircle(label: circle.label, seen: circle.seen, accent: accent, font: font)
            view.accessibilityLabel = MsgStoryWords.word(circle.seen ? 3 : 2, language).replacingOccurrences(of: "~", with: circle.label)
            view.onTap = { [weak self] in self?.onOpen?(index) }
            cells.append(view)
            addSubview(view)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func setPicture(_ image: MsgDecodedImage, at index: Int) {
        if cells.indices.contains(index) { cells[index].picture = image }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let total = 2 * Self.side + CGFloat(cells.count) * Self.cell + CGFloat(max(0, cells.count - 1)) * Self.gap
        let width = max(total, bounds.width)
        contentSize = CGSize(width: width, height: height)
        for (index, cell) in cells.enumerated() {
            let start = Self.side + CGFloat(index) * (Self.cell + Self.gap)
            // Right to left: the first circle at the right edge, the row going left
            cell.frame = CGRect(x: rtl ? width - start - Self.cell : start, y: 0, width: Self.cell, height: height)
        }
    }
}

/// One circle: the ring, the picture or the label's first letter, and the label under it.
@MainActor
final class MsgStoryCircle: UIControl {
    private let ringLayer = CAShapeLayer()
    private let pictureLayer = CALayer()
    private let letter = UILabel()
    private let title = UILabel()
    let seen: Bool
    var onTap: (() -> Void)?
    var picture: MsgDecodedImage? {
        didSet {
            pictureLayer.contents = picture?.image
            letter.isHidden = picture != nil
        }
    }

    init(label: String, seen: Bool, accent: UIColor, font: UIFont) {
        self.seen = seen
        super.init(frame: .zero)
        isAccessibilityElement = true
        accessibilityTraits = .button
        ringLayer.fillColor = nil
        ringLayer.lineWidth = 2.5
        ringLayer.strokeColor = (seen ? UIColor(white: 0.74, alpha: 1) : accent).cgColor
        layer.addSublayer(ringLayer)
        pictureLayer.backgroundColor = accent.cgColor
        pictureLayer.masksToBounds = true
        pictureLayer.contentsGravity = .resizeAspectFill
        layer.addSublayer(pictureLayer)
        letter.text = label.first.map { String($0) }
        letter.textColor = .white
        letter.textAlignment = .center
        letter.font = .systemFont(ofSize: 28, weight: .bold)
        addSubview(letter)
        title.text = label
        title.font = seen ? font.withSize(font.pointSize) : UIFont.systemFont(ofSize: font.pointSize, weight: .semibold)
        title.textColor = seen ? .secondaryLabel : .label
        title.textAlignment = .center
        title.lineBreakMode = .byTruncatingTail
        addSubview(title)
        addTarget(self, action: #selector(tapped), for: .touchUpInside)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    @objc private func tapped() { onTap?() }

    override func accessibilityActivate() -> Bool {
        onTap?()
        return true
    }

    override var isHighlighted: Bool { didSet { alpha = isHighlighted ? 0.6 : 1 } }

    override func layoutSubviews() {
        super.layoutSubviews()
        let ring = MsgStoryCirclesView.ring, top: CGFloat = 6
        let circle = CGRect(x: (bounds.width - ring) / 2, y: top, width: ring, height: ring)
        ringLayer.frame = bounds
        ringLayer.path = UIBezierPath(ovalIn: circle.insetBy(dx: 1.25, dy: 1.25)).cgPath
        let inner = circle.insetBy(dx: 4.5, dy: 4.5)
        pictureLayer.frame = inner
        pictureLayer.cornerRadius = inner.width / 2
        letter.frame = inner
        title.frame = CGRect(x: 2, y: circle.maxY + 4, width: bounds.width - 4, height: bounds.height - circle.maxY - 4)
    }
}

// MARK: - Header

/// What a story shows over its parts: a bar for each part (the one that is up filling as its time goes), the app's
/// name and the story's label, and next and back buttons while parts don't move on by themselves. The close
/// button is the player's own (44 points to touch). Every control is named for screen readers.
@MainActor
final class MsgStoryHeader: MsgStoryChrome {
    private weak var presenter: MsgPresenter?

    init(presenter: MsgPresenter) { self.presenter = presenter }

    func decorate(_ view: UIView, story: MsgStory, controls: MsgStoryControls) -> MsgStoryProgress? {
        let entry = presenter?.manifest?.entry(story.ref.id)
        let label = entry.flatMap { presenter?.storyLabel($0) } ?? ""
        let language = presenter?.appLanguage ?? "en"
        let name = (Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") ?? Bundle.main.object(forInfoDictionaryKey: "CFBundleName")) as? String
        let chrome = MsgStoryChromeView(frame: view.bounds, app: (name ?? "").cut(40), label: label, language: language, controls: controls)
        chrome.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(chrome)
        // The close button speaks the app's language too, where the SDK has words for it
        if let close = MsgLanguages.word(1, in: language) {
            for case let button as MsgCloseButton in view.subviews { button.accessibilityLabel = close }
        }
        return chrome
    }
}

/// The header, the bars and the next and back buttons, inside the part's column (at most 600 points).
@MainActor
final class MsgStoryChromeView: UIView, MsgStoryProgress {
    private let shade = CAGradientLayer()
    private var tracks: [CALayer] = []
    private var fills: [CALayer] = []
    let title = UILabel()
    let nextButton: MsgStoryButton
    let backButton: MsgStoryButton
    private var index = 0
    private var count = 0
    private var share: CGFloat = 0
    private var remaining: Double = 0
    private var running = false
    private let rtl: Bool

    init(frame: CGRect, app: String, label: String, language: String, controls: MsgStoryControls) {
        rtl = MsgLanguages.isRTL(language)
        nextButton = MsgStoryButton(forward: !rtl)
        backButton = MsgStoryButton(forward: rtl)
        super.init(frame: frame)
        shade.colors = [UIColor(white: 0, alpha: 0.35).cgColor, UIColor.clear.cgColor]
        layer.addSublayer(shade)
        let words = NSMutableAttributedString(string: app, attributes: [.font: UIFont.systemFont(ofSize: 14, weight: .semibold), .foregroundColor: UIColor.white])
        words.append(NSAttributedString(string: (app.isEmpty ? "" : "  ") + label,
                                        attributes: [.font: UIFont.systemFont(ofSize: 14), .foregroundColor: UIColor(white: 1, alpha: 0.8)]))
        title.attributedText = words
        title.lineBreakMode = .byTruncatingTail
        title.textAlignment = rtl ? .right : .left
        // (What a screen reader reads is the part itself; the header is drawn for the eye)
        title.isAccessibilityElement = false
        addSubview(title)
        nextButton.accessibilityLabel = MsgStoryWords.word(0, language)
        backButton.accessibilityLabel = MsgStoryWords.word(1, language)
        nextButton.onTap = { [weak controls] in controls?.next() }
        backButton.onTap = { [weak controls] in controls?.previous() }
        for button in [nextButton, backButton] {
            button.isHidden = true
            addSubview(button)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// Only its buttons take touches: everything else is the story's.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit === self ? nil : hit
    }

    /// The part's column in this view: the safe area, at most 600 points, in the middle.
    private var column: CGRect {
        let safe = safeAreaInsets
        let room = max(0, bounds.width - safe.left - safe.right)
        let width = min(room, CGFloat(MsgLimits.columnWidth))
        return CGRect(x: safe.left + (room - width) / 2, y: safe.top, width: width, height: max(0, bounds.height - safe.top - safe.bottom))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let column = self.column
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shade.frame = CGRect(x: 0, y: 0, width: bounds.width, height: column.minY + 72)
        let side: CGFloat = 8, gap: CGFloat = 4
        let each = count > 0 ? max(0, (column.width - 2 * side - CGFloat(count - 1) * gap) / CGFloat(count)) : 0
        for k in 0..<tracks.count {
            let x = rtl ? column.maxX - side - CGFloat(k + 1) * each - CGFloat(k) * gap : column.minX + side + CGFloat(k) * (each + gap)
            let bar = CGRect(x: x, y: column.minY + 4, width: each, height: 3)
            tracks[k].frame = bar
            fills[k].bounds = CGRect(origin: .zero, size: bar.size)
            fills[k].position = CGPoint(x: rtl ? bar.maxX : bar.minX, y: bar.midY)
        }
        CATransaction.commit()
        title.frame = CGRect(x: column.minX + side + (rtl ? 48 : 0), y: column.minY + 8, width: max(0, column.width - 2 * side - 48), height: 32)
        let size: CGFloat = 44
        nextButton.frame = CGRect(x: rtl ? column.minX + 4 : column.maxX - size - 4, y: column.midY - size / 2, width: size, height: size)
        backButton.frame = CGRect(x: rtl ? column.maxX - size - 4 : column.minX + 4, y: column.midY - size / 2, width: size, height: size)
    }

    func part(_ index: Int, of count: Int, milliseconds: Int, elapsed: Int, running: Bool) {
        if count != self.count {
            for bar in tracks { bar.removeFromSuperlayer() }
            tracks = []
            fills = []
            for _ in 0..<count {
                let track = CALayer(), fill = CALayer()
                track.backgroundColor = UIColor(white: 1, alpha: 0.4).cgColor
                track.cornerRadius = 1.5
                fill.backgroundColor = UIColor.white.cgColor
                fill.cornerRadius = 1.5
                fill.anchorPoint = CGPoint(x: rtl ? 1 : 0, y: 0.5)
                layer.addSublayer(track)
                layer.addSublayer(fill)
                tracks.append(track)
                fills.append(fill)
            }
            self.count = count
            setNeedsLayout()
            layoutIfNeeded()
        }
        self.index = index
        share = milliseconds > 0 ? CGFloat(min(1, max(0, Double(elapsed) / Double(milliseconds)))) : 0
        remaining = Double(max(0, milliseconds - elapsed)) / 1_000
        self.running = running
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (k, fill) in fills.enumerated() {
            fill.removeAllAnimations()
            let filled: CGFloat = k < index ? 1 : (k == index ? share : 0)
            fill.transform = CATransform3DMakeScale(max(filled, 0.0001), 1, 1)
            // The bar of the part that is up moves on by itself while its time runs; the player's clock decides
            guard k == index, running, share < 1, remaining > 0 else { continue }
            let move = CABasicAnimation(keyPath: "transform.scale.x")
            move.fromValue = max(share, 0.0001)
            move.toValue = 1
            move.duration = remaining
            fill.transform = CATransform3DIdentity
            fill.add(move, forKey: "time")
        }
        CATransaction.commit()
    }

    /// The share of part `k`'s bar that is filled now (tests).
    func filled(_ k: Int) -> CGFloat { k < index ? 1 : (k == index ? share : 0) }
    var isRunning: Bool { running }
    var barCount: Int { tracks.count }

    func assist(_ on: Bool) {
        nextButton.isHidden = !on
        backButton.isHidden = !on
    }
}

/// Next or back: a chevron on a round shade, 44 points across.
@MainActor
final class MsgStoryButton: UIControl {
    private let forward: Bool
    var onTap: (() -> Void)?

    init(forward: Bool) {
        self.forward = forward
        super.init(frame: .zero)
        isOpaque = false
        backgroundColor = .clear
        isAccessibilityElement = true
        accessibilityTraits = .button
        addTarget(self, action: #selector(tapped), for: .touchUpInside)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    @objc private func tapped() { onTap?() }

    override func accessibilityActivate() -> Bool {
        onTap?()
        return true
    }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        context.setFillColor(UIColor(white: 0, alpha: 0.4).cgColor)
        context.fillEllipse(in: bounds.insetBy(dx: 6, dy: 6))
        let r: CGFloat = 5, cx = bounds.midX, cy = bounds.midY
        let tip = forward ? cx + r / 2 : cx - r / 2, tail = forward ? cx - r / 2 : cx + r / 2
        context.setStrokeColor(UIColor.white.cgColor)
        context.setLineWidth(2)
        context.setLineCap(.round)
        context.move(to: CGPoint(x: tail, y: cy - r))
        context.addLine(to: CGPoint(x: tip, y: cy))
        context.addLine(to: CGPoint(x: tail, y: cy + r))
        context.strokePath()
    }
}
