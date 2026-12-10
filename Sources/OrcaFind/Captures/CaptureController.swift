import AppKit
import SwiftUI

/// Everything the UI shows about saved captures.
@MainActor
@Observable
final class CaptureLibrary {
    static let shared = CaptureLibrary()
    private(set) var items: [Capture] = []
    private(set) var collections: [(name: String, count: Int)] = []
    /// Every tag in use, most used first.
    private(set) var tags: [(name: String, count: Int)] = []
    /// Bumped on every change so views can refresh thumbnails etc.
    private(set) var version = 0

    init() { reload() }

    func reload() {
        items = CaptureStore.shared.all()
        collections = CaptureStore.shared.collections()
        tags = CaptureLibrary.countTags(items)
        version += 1
    }

    func capture(_ id: String) -> Capture? { items.first { $0.id == id } ?? CaptureStore.shared.get(id) }

    func update(_ c: Capture) {
        CaptureStore.shared.save(c)
        reload()
    }

    /// Deleting keeps the capture in Recently removed for 30 days (no "are you sure?"; the toast has Undo).
    /// `keep: false` erases it at once: only for the Undo right after a capture is taken.
    func delete(_ c: Capture, keep: Bool = true) {
        if let r = c.reminderID { RemindersBridge.remove(r) }
        let kept = keep ? RemovalLog.shared.removeCapture(c) : nil
        CaptureStore.shared.delete(id: c.id)
        CaptureThumbs.cache.removeAllObjects()
        reload()
        if let kept {
            AppState.shared.showToast("Capture deleted. Kept for 30 days.", undo: {
                _ = try? RemovalLog.shared.putBack(kept)
            }, seeRemoved: true)
        }
    }

    /// Delete Clip, Keep Picture: the clip is kept 30 days the same way.
    func deleteClip(_ c: Capture) {
        let kept = RemovalLog.shared.removeClip(of: c)
        var c = c; c.clipSeconds = nil; update(c)
        if let kept {
            AppState.shared.showToast("Clip deleted. Kept for 30 days.", undo: {
                _ = try? RemovalLog.shared.putBack(kept)
            }, seeRemoved: true)
        }
    }

    var tagNames: [String] { tags.map(\.name) }
    /// Tags on two or more captures, or added by hand: the ones a note can bring in just by mentioning them.
    /// A tag misheard once ("clawed", "says-whether") mustn't keep coming back.
    var establishedTagNames: [String] {
        let byHand = Set(items.flatMap { c in c.tagList.filter { c.tagOrigins?[$0] == "you" } })
        return tags.filter { $0.count >= 2 || byHand.contains($0.name) }.map(\.name)
    }

    nonisolated static func countTags(_ list: [Capture]) -> [(name: String, count: Int)] {
        var order: [String] = []
        var counts: [String: Int] = [:]
        for c in list {
            for t in c.tagList {
                let key = order.first { CaptureTags.same($0, t) } ?? { order.append(t); return t }()
                counts[key, default: 0] += 1
            }
        }
        return order.map { ($0, counts[$0] ?? 0) }.sorted { $0.1 > $1.1 }
    }

    var upcomingReminders: Int { items.filter { ($0.reminderDate ?? .distantPast) > Date() }.count }
    var thisWeek: Int {
        let start = Calendar.current.date(byAdding: .day, value: -7, to: Date())!
        return items.filter { $0.created > start }.count
    }
}

/// Live state of one capture in progress (drives the recording strip).
@MainActor
@Observable
final class CaptureSession {
    enum Mode { case recording, typing, saving }
    let id = UUID().uuidString
    var mode: Mode = .recording
    var typed = ""
    var message: String?
    var pageURL: String?
    var pageTitle: String?
    /// The pin / post / video under the box, when the page itself is a feed (or the box wraps a link elsewhere).
    var itemURL: String?
    /// Where the YouTube video was when the box was drawn.
    var videoSeconds: Double?
    /// The page details have arrived (or there are none to wait for).
    var pageDone = false
    var pastedLinks: [String] = []
    /// Handed over from another app's Share menu rather than grabbed from the screen.
    var shared: SharedItem?
    var image: CGImage
    var pointSize: CGSize
    let context: CaptureContext
    let recorder = CaptureRecorder()
    var focusToken = 0
    /// Records the box as video alongside the voice (nil when clips are off in Settings).
    var clip: ClipRecorder?
    /// Orca saw movement in the box.
    var clipMoving = false
    /// V while talking: true = keep the clip, false = picture only, nil = let Orca decide.
    var clipChoice: Bool?
    var keepsClip: Bool { clip != nil && (clipChoice ?? clipMoving) }
    /// How tall the words may get before the strip scrolls (set from the space left on screen).
    var stripMaxText: CGFloat = 360
    /// "Add more" on the Saved card: this session's words go on the end of that capture's note.
    var addingTo: Capture?

    init(image: CGImage, pointSize: CGSize, context: CaptureContext) {
        self.image = image
        self.pointSize = pointSize
        self.context = context
    }

    var linkLabel: String? {
        guard let first = pastedLinks.last ?? itemURL ?? pageURL, let u = URL(string: first) else { return nil }
        var short = (u.host ?? "").replacingOccurrences(of: "www.", with: "") + u.path
        if short.count > 28 { short = String(short.prefix(26)) + "…" }
        if pastedLinks.isEmpty, itemURL == nil, let t = videoSeconds { short += " at \(SourceLinks.clock(t))" }
        return short
    }

    /// Links attached so far (for the "+2" next to the strip's link).
    var linkCount: Int { pastedLinks.count + (itemURL == nil ? 0 : 1) + (pageURL == nil ? 0 : 1) }
}

@MainActor
final class CaptureController {
    static let shared = CaptureController()

    private(set) var session: CaptureSession?
    private var strip: CapturePanel?
    private var outline: NSPanel?
    private var keyMonitor: Any?
    private var pageTask: Task<Void, Never>?
    private var savedPanel: CapturePanel?
    private var savedTask: Task<Void, Never>?
    /// The strip hangs below the grab and grows downward; above or over the grab it grows upward.
    private var stripGrowsDown = true
    /// Clicks anywhere but the grab and the strip end the capture.
    private var clickMonitors: [Any] = []
    /// The work Orca does after a capture is saved (better words, text in the picture, tags), per capture.
    /// "Add more" waits for it, so the two never write over each other.
    private var processing: [String: Task<Void, Never>] = [:]

    var isBusy: Bool { session != nil || RegionGrabber.shared.isActive }

    // MARK: 1 · Grab

    func start() {
        // The capture hotkey again while talking (or typing) means "done".
        if let s = session {
            if s.mode != .saving { finish() }
            return
        }
        guard !isBusy else { return }
        guard ScreenGrab.hasPermission else {
            ScreenGrab.requestPermission()
            AppState.shared.openMainWindow()
            AppState.shared.navigate(.captures)
            AppState.shared.showToast("Allow Orca under Screen & System Audio Recording, then press \(Preferences.shared.captureHotKey.display) again")
            return
        }
        hideSaved()
        let front = CaptureContext.snapshot()
        // Ask the browser for the page while the person is still dragging.
        let frontFetch: Task<(url: String, title: String?)?, Never>? = front.bundleID.flatMap { id in
            CaptureContext.browsers[id] == nil ? nil : Task { await CaptureContext.fetchPage(bundleID: id) }
        }
        if front.isBrowser { let pid = front.pid; Task.detached(priority: .userInitiated) { PageInspector.wake(pid: pid) } }
        RegionGrabber.shared.begin { [weak self] grabbed in
            guard let self, let grabbed else { return }
            let rect = grabbed.rect, screen = grabbed.screen, picture = grabbed.picture
            // The dimmed screen stays up (it's left out of every grab) and becomes the dim while you talk.
            self.outline?.orderOut(nil)
            self.outline = grabbed.cover
            // What was grabbed can sit in a window behind the app in front (a pin or a post in the browser
            // while another app is active); then that window's app is where the capture came from.
            var context = front
            var pageFetch = frontFetch
            let center = PageInspector.axRect(NSRect(x: rect.midX, y: rect.midY, width: 0, height: 0)).origin
            let sourcePid = picture.map { $0.pid } ?? CaptureContext.windowOwner(at: center) ?? 0
            if sourcePid > 0, sourcePid != front.pid {
                context = CaptureContext.app(pid: sourcePid)
                pageFetch = context.bundleID.flatMap { id in
                    CaptureContext.browsers[id] == nil ? nil : Task { await CaptureContext.fetchPage(bundleID: id) }
                }
            }
            let pid = context.pid
            // What's under the box (the pin, the post, where the video is) — read the moment the drag ends.
            let box = PageInspector.axRect(rect)
            let inspect: Task<PageInspector.Found, Never>? = context.isBrowser
                ? Task.detached(priority: .userInitiated) { PageInspector.inspect(pid: pid, box: box) } : nil
            Task { @MainActor in
                do {
                    // A clicked picture is already cut from the still; a dragged box is grabbed now
                    // (the dim isn't in it: Orca's own windows are left out).
                    let image: CGImage
                    if let still = grabbed.image { image = still } else { image = try await ScreenGrab.capture(rect: rect, on: screen) }
                    let s = CaptureSession(image: image, pointSize: rect.size, context: context)
                    self.session = s
                    self.showStrip(for: rect, on: screen, cover: grabbed.cover)
                    // A clicked picture: swap the screen grab for the picture's own file once it arrives
                    // (no hover buttons on top). A still picture needs no clip.
                    if let picture {
                        if let url = picture.url {
                            let shownPixels = CGFloat(image.width)
                            Task { @MainActor in
                                let original = await PictureFetch.image(from: url, referer: picture.pageURL, shown: rect.size)
                                CaptureLog.log(original.map { "original picture \($0.width)×\($0.height) (screen grab was \(Int(shownPixels)) wide)" } ?? "original picture not available, keeping the screen grab")
                                guard let original, CGFloat(original.width) >= shownPixels * 0.5,
                                      self.session === s, s.mode != .saving else { return }
                                s.image = original
                            }
                        }
                    } else if Preferences.shared.captureClips { self.startClip(s, rect: rect, screen: screen) }
                    if pageFetch != nil || inspect != nil {
                        self.pageTask = Task { @MainActor in
                            let page = await pageFetch?.value ?? nil
                            let found = await inspect?.value
                            s.pageURL = page?.url ?? found?.pageURL
                            s.pageTitle = page?.title
                            if let item = found?.itemURL, !SourceLinks.same(item, s.pageURL) { s.itemURL = item }
                            if let t = found?.videoSeconds, SourceLinks.supportsMoment(s.pageURL) { s.videoSeconds = t }
                            s.pageDone = true
                        }
                    } else {
                        s.pageDone = true
                    }
                    await self.beginRecording(s)
                } catch {
                    NSLog("OrcaFind: capture failed: \(error)")
                    AppState.shared.showToast("Couldn’t take the picture: \(error.localizedDescription)")
                    self.teardown()
                }
            }
        }
    }

    private func startClip(_ s: CaptureSession, rect: NSRect, screen: NSScreen) {
        let clip = ClipRecorder()
        clip.onMotion = { [weak s] in s?.clipMoving = true }
        s.clip = clip
        Task {
            do { try await clip.start(rect: rect, on: screen, to: CaptureStore.folder.appendingPathComponent("\(s.id).mov")) }
            catch {
                NSLog("OrcaFind: clip recording didn't start: \(error.localizedDescription)")
                await MainActor.run { if s.clip === clip { s.clip = nil } }
                clip.discard()
            }
        }
    }

    /// V while talking: keep the clip / picture only.
    func toggleClip() {
        guard let s = session, s.clip != nil, s.mode == .recording else { return }
        s.clipChoice = !s.keepsClip
    }

    // MARK: 1b · From the Share menu

    /// Share › Orca in any app: the same strip, under that window's Share button, already listening.
    func startShared(_ item: SharedItem) {
        guard !isBusy else { return }
        hideSaved()
        let context = CaptureContext.snapshot()
        Task { @MainActor in
            // Let the Share menu fade out before taking the picture of the page.
            try? await Task.sleep(nanoseconds: 250_000_000)
            let win = ShareImages.frontWindow(pid: context.pid)
            var item = item
            var image: CGImage?
            var size = CGSize.zero
            switch item.kind {
            case .page:
                // Browsers don't always hand over the page's title; ask them, as captures do.
                if item.title == nil, let id = context.bundleID, CaptureContext.browsers[id] != nil,
                   let page = await CaptureContext.fetchPage(bundleID: id) {
                    item.title = page.title.flatMap { CaptureContext.cleanTitle($0) ?? $0 }
                }
                if !ScreenGrab.hasPermission {
                    // Same as the capture hotkey: ask, and say where. This share still saves, with a card for a picture.
                    ScreenGrab.requestPermission()
                    AppState.shared.showToast("To keep a picture of shared pages, allow Orca under Screen & System Audio Recording")
                }
                if let win { image = await ShareImages.window(win.id, frame: win.frame); size = win.frame.size }
                ShareImages.log("page from \(context.appName ?? "?"): window \(win.map { "\(Int($0.frame.width))×\(Int($0.frame.height))" } ?? "none"), picture \(image == nil ? "card" : "window")")
                if image == nil {
                    image = ShareImages.card(item.headline, footer: item.host, paper: .white)
                    size = CGSize(width: 900, height: 600)
                }
            case .photo:
                image = ShareImages.sharedPicture()
            case .file:
                if let path = item.path { image = await ShareImages.thumbnail(path: path) }
            case .text:
                image = ShareImages.card(SharedItem.excerpt(item.text ?? "", 400), footer: context.appName)
            }
            guard let image else {
                AppState.shared.showToast("Orca couldn’t read what was shared")
                return
            }
            if size == .zero { size = CGSize(width: image.width, height: image.height) }
            let s = CaptureSession(image: image, pointSize: size, context: context)
            s.shared = item
            s.pageURL = item.kind == .page ? item.url : nil
            s.pageTitle = item.kind == .page ? item.title : item.headline
            s.pageDone = true
            self.session = s
            // Under the top-right of the window (where Share buttons live); top-right of the screen if there's no window.
            let screen = win.flatMap { w in NSScreen.screens.first { $0.frame.contains(NSPoint(x: w.frame.midX, y: w.frame.midY)) } }
                ?? NSScreen.main ?? NSScreen.screens[0]
            let top = win?.frame ?? screen.visibleFrame
            let width: CGFloat = 560
            let anchor = NSRect(x: top.maxX - width - 12, y: top.maxY - 40, width: width, height: 1)
            self.showStrip(for: anchor, on: screen, spotlight: false)
            await self.beginRecording(s)
        }
    }

    // MARK: 2 · Talk (or type)

    private func beginRecording(_ s: CaptureSession) async {
        do {
            try await s.recorder.start(audioURL: CaptureStore.folder.appendingPathComponent("\(s.id).m4a")) { [weak self] in
                self?.finish()
            }
        } catch {
            guard session === s else { return }
            s.message = error.localizedDescription
            switchToTyping()
        }
    }

    func switchToTyping() {
        guard let s = session, s.mode == .recording else { return }
        s.recorder.stop()
        // What was already said stays; keep typing after it.
        let said = s.recorder.transcript
        s.typed = said.isEmpty ? "" : said + " "
        s.mode = .typing
        s.focusToken += 1
    }

    private func pasteLink() -> Bool {
        guard let s = session else { return false }
        let pb = NSPasteboard.general
        var link: String?
        if let url = (pb.readObjects(forClasses: [NSURL.self]) as? [URL])?.first, url.scheme?.hasPrefix("http") == true {
            link = url.absoluteString
        } else if let str = pb.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !str.contains(" "), let u = URL(string: str), u.scheme?.hasPrefix("http") == true {
            link = str
        }
        guard let link else { return false }
        if !s.pastedLinks.contains(link) && link != s.pageURL && link != s.itemURL { s.pastedLinks.append(link) }
        return true
    }

    func cancel() {
        guard let s = session, s.mode != .saving else { return }
        s.recorder.stop()
        if let clip = s.clip { Task { _ = await clip.stop(); clip.discard() } }
        try? FileManager.default.removeItem(at: CaptureStore.folder.appendingPathComponent("\(s.id).m4a"))
        let frame = strip?.frame
        teardown()
        // Esc while adding more drops only the new words; the capture and its Saved card come back.
        if let target = s.addingTo, let c = CaptureLibrary.shared.capture(target.id) { showSaved(c, near: frame) }
    }

    // MARK: 3 · Save

    func finish() {
        guard let s = session, s.mode != .saving else { return }
        let duration = s.mode == .recording ? s.recorder.stop() : 0
        let typedMode = s.mode == .typing
        s.mode = .saving
        let note = (typedMode ? s.typed : s.recorder.transcript).trimmingCharacters(in: .whitespacesAndNewlines)
        let spokeSeconds = typedMode ? 0 : (s.recorder.heardSpeech ? duration : 0)
        let wasTyped = typedMode && !s.typed.isEmpty
        if let target = s.addingTo {
            finishAdding(s, to: target.id, words: note, spokeSeconds: spokeSeconds, typed: typedMode)
            return
        }

        var c = Capture(id: s.id, created: Date())
        c.note = note
        c.noteTyped = wasTyped
        c.sourceApp = s.context.appName
        c.sourceBundle = s.context.bundleID
        c.windowTitle = s.context.windowTitle
        c.pageURL = s.pageURL
        c.itemURL = s.itemURL
        c.videoSeconds = s.videoSeconds
        c.pastedLinks = s.pastedLinks
        c.width = Int(s.pointSize.width)
        c.height = Int(s.pointSize.height)
        c.audioSeconds = spokeSeconds
        if spokeSeconds == 0 { try? FileManager.default.removeItem(at: c.audioURL) }

        let intent = SpokenIntent.parse(note, existing: CaptureLibrary.shared.collections.map(\.name),
                                        existingTags: CaptureLibrary.shared.tagNames)
        c.collection = intent.collection
        c.collectionPhrase = intent.collectionPhrase
        c.reminderDate = intent.reminderDate
        c.reminderPhrase = intent.reminderPhrase
        let knownTags = CaptureLibrary.shared.tagNames
        for t in intent.tags { c.addTag(t, origin: "said") }
        for t in CaptureTags.mentioned(in: note, existing: CaptureLibrary.shared.establishedTagNames) { c.addTag(t, origin: "orca") }
        c.title = CaptureContext.title(page: s.pageTitle, window: s.context.windowTitle, note: note, ocr: "", app: s.context.appName)
        let clip = s.clip
        let keepClip = s.keepsClip
        if keepClip { c.clipSeconds = max(0.5, min(ClipRecorder.maxSeconds, s.recorder.elapsed)) }
        let sharedText = s.shared?.kind == .text ? s.shared?.text : nil
        if let sh = s.shared {
            if sh.kind == .file { c.filePath = sh.path }
            if let t = sharedText { c.ocr = t; c.textShared = true }
        }

        let image = s.image
        let pageDone = s.pageDone
        let fromBrowser = s.context.isBrowser && s.shared == nil
        let pending = pageTask
        _ = CaptureStore.writePNG(image, to: c.imageURL)
        CaptureStore.shared.save(c)
        CaptureLibrary.shared.reload()
        showSaved(c, near: strip?.frame)
        teardown()

        // 4 · Orca does the rest, in the background: page link (if still coming), text in the picture, reminder.
        let reminderTask = intent.reminderTask
        // Listen to the whole recording again right away (well under a second), while the rest runs.
        let relisten: Task<(text: String, source: NoteTranscriber.Source)?, Never>? =
            c.audioSeconds > 0 && !c.noteTyped ? Task { @MainActor in await NoteTranscriber.listen(c.audioURL, live: note) } : nil
        let work = Task { @MainActor in
            var c = c
            var reminderTask = reminderTask
            // Better words first, so the toast, title, tags and reminder all use what was really said.
            if let relisten, let (text, source) = await relisten.value {
                if NoteTranscriber.accept(text, over: c.note) {
                    if let task = NoteTranscriber.apply(text, source, to: &c, reminders: true) { reminderTask = task.isEmpty ? nil : task }
                    if s.pageTitle == nil && CaptureContext.cleanTitle(s.context.windowTitle) == nil {
                        c.title = CaptureContext.title(page: nil, window: nil, note: text, ocr: "", app: c.sourceApp)
                    }
                } else {
                    c.noteSource = source.rawValue
                }
                _ = CaptureController.store(c)   // the clip below still has to be stopped either way
            }
            // Then read it once for what was meant: misheard names, corrections, what to tag it and where to put it.
            if !c.note.isEmpty {
                let before = c.note
                c = await NoteUnderstanding.refine(c)
                if c.note != before, c.title == CaptureContext.title(page: nil, window: nil, note: before, ocr: "", app: c.sourceApp) {
                    c.title = CaptureContext.title(page: nil, window: nil, note: c.note, ocr: "", app: c.sourceApp)
                }
                _ = CaptureController.store(c)
            }
            if let clip {
                let seconds = await clip.stop()
                if keepClip && seconds > 0.3 {
                    c.clipSeconds = seconds
                } else {
                    clip.discard()
                    c.clipSeconds = nil
                }
                guard CaptureController.store(c) else { clip.discard(); return }
            }
            if !pageDone, let pending {
                await pending.value
                if let url = s.pageURL { c.pageURL = url }
                c.itemURL = s.itemURL
                c.videoSeconds = s.videoSeconds
                c.pastedLinks.removeAll { $0 == s.itemURL }
                if let t = s.pageTitle, let clean = CaptureContext.cleanTitle(t) { c.title = clean }
            }
            if fromBrowser { CaptureController.offerPageAccess() }
            // Shared text is already the words themselves; everything else is read from its picture.
            var text = sharedText ?? ""
            if sharedText == nil { text = await Task.detached(priority: .utility) { TextExtractor.recognizeCloseUp(image) }.value }
            c.ocr = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if s.pageTitle == nil && CaptureContext.cleanTitle(s.context.windowTitle) == nil && c.note.isEmpty {
                c.title = CaptureContext.title(page: nil, window: nil, note: "", ocr: c.ocr, app: c.sourceApp)
            }
            // One or two tags from the words and the picture, when Apple Intelligence is on this Mac.
            if Preferences.shared.captureAutoTags, c.tagList.count < 3 {
                for t in await CaptureTags.suggest(note: c.note, title: c.title, ocr: c.ocr, collection: c.collection,
                                                   existing: CaptureLibrary.shared.tagNames) {
                    c.addTag(t, origin: "orca")
                }
            }
            guard CaptureController.store(c) else { return }
            if let due = c.reminderDate {
                let title = reminderTask ?? (c.title.isEmpty ? "Look at your capture" : c.title)
                var notes = c.note
                if let link = c.links.first { notes += "\n\n" + link }
                if let id = await RemindersBridge.add(title: title, notes: notes, due: due, link: c.deepLink) {
                    c.reminderID = id
                    guard CaptureController.store(c) else { return }
                } else {
                    AppState.shared.showToast("Saved, but Reminders access is off. Turn it on in System Settings › Privacy & Security › Reminders.")
                }
            }
        }
        track(work, for: c.id)
    }

    /// Saves what background work found, unless the capture was undone or deleted meanwhile (saving would bring it back).
    @discardableResult
    static func store(_ c: Capture) -> Bool {
        guard CaptureStore.shared.get(c.id) != nil else { return false }
        CaptureLibrary.shared.update(c)
        return true
    }

    private func track(_ work: Task<Void, Never>, for id: String) {
        processing[id] = work
        Task { @MainActor [weak self] in
            await work.value
            if self?.processing[id] == work { self?.processing[id] = nil }
        }
    }

    // MARK: 3b · Add more (from the Saved card)

    /// The strip comes back where the Saved card was, already listening; what's said goes on the end of the same capture.
    func addMore(to id: String) {
        guard !isBusy, let c = CaptureLibrary.shared.capture(id) else { return }
        let card = savedPanel?.frame
        hideSaved()
        let s = CaptureSession(image: CaptureController.picture(of: c), pointSize: CGSize(width: c.width, height: c.height),
                               context: CaptureContext())
        s.addingTo = c
        s.pageDone = true
        session = s
        let screen = card.flatMap { f in NSScreen.screens.first { $0.frame.intersects(f) } } ?? NSScreen.main ?? NSScreen.screens[0]
        let vis = screen.visibleFrame
        let f = card ?? NSRect(x: vis.maxX - 476, y: vis.minY + 16, width: 460, height: 112)
        // showStrip hangs the strip 10 pt under the box it's given: this puts its top edge where the card's was.
        showStrip(for: NSRect(x: f.minX, y: f.maxY + 10, width: f.width, height: 0), on: screen, spotlight: false)
        Task { await beginRecording(s) }
    }

    private static func picture(of c: Capture) -> CGImage {
        if let img = CaptureThumbs.image(c.id, maxPixel: 1200)?.cgImage(forProposedRect: nil, context: nil, hints: nil) { return img }
        let ctx = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        return ctx.makeImage()!
    }

    private func finishAdding(_ s: CaptureSession, to id: String, words: String, spokeSeconds: TimeInterval, typed: Bool) {
        let piece = CaptureStore.folder.appendingPathComponent("\(s.id).m4a")
        let frame = strip?.frame
        guard !words.isEmpty else {
            // Nothing new was said: the card comes back as it was.
            try? FileManager.default.removeItem(at: piece)
            teardown()
            if let c = CaptureLibrary.shared.capture(id) { showSaved(c, near: frame) }
            return
        }
        let before = processing[id]
        let work = Task { @MainActor [weak self] in
            // The first save's background work goes first, so it can't write the old note back over this one.
            // (Usually long done by now; the strip says "Saving…" meanwhile.)
            await before?.value
            @MainActor func done() { if let self, self.session === s { self.teardown() } }
            guard var c = CaptureStore.shared.get(id) else {
                try? FileManager.default.removeItem(at: piece); done(); return
            }
            let earlier = c.note
            let voiceNote = !c.noteTyped && c.audioSeconds > 0 && FileManager.default.fileExists(atPath: c.audioURL.path)
            c.note = CaptureController.joinNote(earlier, words)
            if earlier.isEmpty, c.title == CaptureContext.title(page: nil, window: nil, note: "", ocr: c.ocr, app: c.sourceApp) {
                c.title = CaptureContext.title(page: nil, window: nil, note: c.note, ocr: c.ocr, app: c.sourceApp)
            }
            // The recording grows with the note, so listening again later hears all of it.
            var listenAgain = false
            if spokeSeconds > 0, FileManager.default.fileExists(atPath: piece.path) {
                if voiceNote {
                    if await AudioJoin.append(piece, to: c.audioURL) { c.audioSeconds += spokeSeconds; listenAgain = true }
                    else { c.noteTyped = true }   // the recording no longer has every word; never re-listen over it
                } else if c.audioSeconds == 0 || !FileManager.default.fileExists(atPath: c.audioURL.path) {
                    try? FileManager.default.removeItem(at: c.audioURL)
                    if (try? FileManager.default.moveItem(at: piece, to: c.audioURL)) != nil {
                        c.audioSeconds = spokeSeconds
                        listenAgain = earlier.isEmpty   // a typed note keeps its words; the recording is just extra
                        if earlier.isEmpty { c.noteTyped = false }
                    }
                }
            } else if typed && voiceNote {
                c.noteTyped = true   // typed words aren't in the recording; listening again would lose them
            }
            try? FileManager.default.removeItem(at: piece)

            let lib = CaptureLibrary.shared
            let intent = SpokenIntent.parse(words, existing: lib.collections.map(\.name), existingTags: lib.tagNames)
            if c.collection == nil, let col = intent.collection { c.collection = col; c.collectionPhrase = intent.collectionPhrase }
            // The whole note, not just the new words: "Add more" is where people say "not cloth, it's Claude".
            c.refileTags(text: c.note, existing: lib.tagNames, mentionable: lib.establishedTagNames)
            var reminderTask: String?
            var newReminder = false
            if c.reminderDate == nil, let due = intent.reminderDate {
                c.reminderDate = due; c.reminderPhrase = intent.reminderPhrase
                reminderTask = intent.reminderTask; newReminder = true
            }
            guard CaptureController.store(c) else { done(); return }
            done()
            self?.showSaved(c, near: frame)

            // Then the same quiet clean-up as a first save: better words over the whole recording, a tag or two, the reminder.
            if listenAgain, let (text, source) = await NoteTranscriber.listen(c.audioURL, live: c.note) {
                if NoteTranscriber.accept(text, over: c.note) {
                    if let task = NoteTranscriber.apply(text, source, to: &c, reminders: true) {
                        reminderTask = task.isEmpty ? nil : task; newReminder = true
                    }
                } else {
                    c.noteSource = source.rawValue
                }
                guard CaptureController.store(c) else { return }
            }
            c = await NoteUnderstanding.refine(c)
            guard CaptureController.store(c) else { return }
            if Preferences.shared.captureAutoTags, c.tagList.count < 3 {
                for t in await CaptureTags.suggest(note: c.note, title: c.title, ocr: c.ocr, collection: c.collection,
                                                   existing: CaptureLibrary.shared.tagNames) {
                    c.addTag(t, origin: "orca")
                }
                guard CaptureController.store(c) else { return }
            }
            if newReminder, let due = c.reminderDate {
                let title = reminderTask ?? (c.title.isEmpty ? "Look at your capture" : c.title)
                var notes = c.note
                if let link = c.links.first { notes += "\n\n" + link }
                if let rid = await RemindersBridge.add(title: title, notes: notes, due: due, link: c.deepLink) {
                    c.reminderID = rid
                    CaptureController.store(c)
                } else {
                    AppState.shared.showToast("Saved, but Reminders access is off. Turn it on in System Settings › Privacy & Security › Reminders.")
                }
            }
        }
        track(work, for: id)
    }

    /// "Sort of sci-fi" + "and it's for the newsletter" → "Sort of sci-fi. And it's for the newsletter".
    nonisolated static func joinNote(_ earlier: String, _ more: String) -> String {
        var a = earlier.trimmingCharacters(in: .whitespacesAndNewlines)
        var b = more.trimmingCharacters(in: .whitespacesAndNewlines)
        if a.isEmpty { return b }
        if b.isEmpty { return a }
        while let last = a.last, ",;:-–—".contains(last) { a.removeLast() }
        if let first = b.first, first.isLowercase { b = first.uppercased() + b.dropFirst() }
        let ended = a.last.map { ".!?…".contains($0) } ?? false
        return a + (ended ? " " : ". ") + b
    }

    /// The first time something is grabbed from a browser without Accessibility allowed, say once what it adds
    /// and show macOS's prompt. Never again after that; Settings › Captures has the switch.
    static func offerPageAccess() {
        let key = "askedPageAccess"
        guard !PageInspector.isAllowed, !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            AppState.shared.showToast("Saved with its page link. Allow Orca under Accessibility to also keep the exact pin, post or video moment")
            PageInspector.askForAccess()
        }
    }

    static func wordCount(_ s: String) -> Int { s.split(whereSeparator: { $0 == " " || $0 == "\n" }).count }

    /// Re-reads a capture's recording (Settings-free fix for notes that lost words).
    static func transcribeAgain(_ id: String) {
        guard var c = CaptureLibrary.shared.capture(id), c.hasAudio else { return }
        AppState.shared.showToast("Listening to the recording again…")
        Task { @MainActor in
            guard let (full, source) = await NoteTranscriber.listen(c.audioURL, live: c.note) else {
                AppState.shared.showToast("Couldn’t transcribe the recording"); return
            }
            c.noteTyped = false
            NoteTranscriber.apply(full, source, to: &c, reminders: false)
            CaptureLibrary.shared.update(c)
            AppState.shared.showToast("Updated what you said (\(wordCount(full)) words)")
        }
    }

    /// Reads the picture again with the close-up pass, for captures saved before it existed.
    static func readTextAgain(_ id: String) {
        guard let c = CaptureLibrary.shared.capture(id), c.textShared != true,
              let image = TextExtractor.loadCGImage(c.imageURL, maxPixel: 6000) else { return }
        AppState.shared.showToast("Reading the picture again…")
        Task { @MainActor in
            let text = await Task.detached(priority: .userInitiated) { TextExtractor.recognizeCloseUp(image) }.value
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard var fresh = CaptureLibrary.shared.capture(id) else { return }
            guard !text.isEmpty else { AppState.shared.showToast("Orca couldn’t find any text in the picture"); return }
            fresh.ocr = text
            CaptureLibrary.shared.update(fresh)
            AppState.shared.showToast("Updated the text Orca read")
        }
    }

    private func teardown() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        clickMonitors.forEach(NSEvent.removeMonitor)
        clickMonitors = []
        strip?.orderOut(nil); strip = nil
        outline?.orderOut(nil); outline = nil
        session = nil
        pageTask = nil
    }

    // MARK: Strip window (V2 A — under the grab)

    /// `cover`: the capture overlay's dimmed screen, to keep as the spotlight instead of fading in a new one.
    private func showStrip(for rect: NSRect, on screen: NSScreen, spotlight: Bool = true, cover: CapturePanel? = nil) {
        guard let s = session else { return }
        let vis = screen.visibleFrame
        let width = min(max(rect.width, 460), 640)
        let height: CGFloat = 138
        var x = rect.minX
        x = min(max(x, vis.minX + 8), vis.maxX - width - 8)
        var y = rect.minY - 10 - height
        stripGrowsDown = true
        if y < vis.minY + 8 { y = rect.maxY + 10; stripGrowsDown = false }
        if y + height > vis.maxY - 8 { y = max(vis.minY + 8, rect.minY + 12); stripGrowsDown = false }
        // Room for the words: everything between the strip's fixed edge and the screen edge, less the header and hints.
        let room = stripGrowsDown ? (y + height) - vis.minY - 8 : vis.maxY - y - 8
        s.stripMaxText = max(60, room - 96)

        let p = CapturePanel(contentRect: NSRect(x: x, y: y, width: width, height: height),
                             styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
                             backing: .buffered, defer: false)
        p.isFloatingPanel = true
        p.level = .statusBar
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.hidesOnDeactivate = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        let host = NSHostingView(rootView: CaptureStripView(session: s) { [weak self] h in self?.resizeStrip(h) }.focusEffectDisabled())
        // We size the strip ourselves (resizeStrip). Left on, NSHostingView pins the panel's minimum
        // height to the text laid out at zero width (one letter per line, ~650pt), so the strip
        // balloons upward and covers the very thing being grabbed.
        host.sizingOptions = []
        host.frame = NSRect(x: 0, y: 0, width: width, height: height)
        host.autoresizingMask = [.width, .height]
        p.contentView = host
        p.orderFrontRegardless()
        p.makeKey()
        strip = p

        // Everything but the grab goes dark, with a purple edge around it, so it's clear what's being talked about.
        // It sits just under the strip and lets clicks through; the picture was already taken, so it isn't in it.
        // (Nothing was grabbed when it came from the Share menu: the card on the strip shows what's being saved.)
        if spotlight, let cover {
            cover.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue - 1)
            p.orderFrontRegardless()
            outline = cover
        } else if spotlight {
        let o = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        o.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue - 1)
        o.isOpaque = false
        o.backgroundColor = .clear
        o.ignoresMouseEvents = true
        o.hasShadow = false
        o.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        let hole = rect.offsetBy(dx: -screen.frame.minX, dy: -screen.frame.minY)
        o.contentView = GrabSpotlightView(frame: NSRect(origin: .zero, size: screen.frame.size), hole: hole)
        o.alphaValue = 0
        o.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.2
            o.animator().alphaValue = 1
        }
        p.orderFrontRegardless()
        outline = o
        }

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            let code = e.keyCode
            let mods = e.modifierFlags.intersection([.command, .shift, .option, .control])
            let handled = MainActor.assumeIsolated { () -> Bool in
                guard let self, let s = self.session, e.window === self.strip else { return false }
                switch (Int(code), mods) {
                case (53, _): self.cancel(); return true                                   // esc
                case (36, []), (76, []): self.finish(); return true                       // return
                case (48, []): if s.mode == .recording { self.switchToTyping() }; return true // tab
                case (9, []) where s.mode == .recording:                                    // v
                    self.toggleClip(); return true
                case (9, [.command]):                                                      // ⌘V
                    if self.pasteLink() { return true }
                    return s.mode == .recording
                default: return s.mode == .recording
                }
            }
            return handled ? nil : e
        }
        watchClicksOutside(keep: spotlight ? rect : nil)
    }

    /// A click anywhere outside the grabbed box and the strip means "done" (same as Return). The click still
    /// goes through to whatever was clicked. Clicks inside the box are left alone (pausing a video, say).
    private func watchClicksOutside(keep box: NSRect?) {
        let shown = Date()
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let m = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.clickedOutside(box: box, since: shown) }
        }) { clickMonitors.append(m) }
        // Clicks in Orca's own windows (the main window, say) don't reach a global monitor.
        if let m = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] e in
            MainActor.assumeIsolated { self?.clickedOutside(box: box, since: shown) }
            return e
        }) { clickMonitors.append(m) }
    }

    private func clickedOutside(box: NSRect?, since shown: Date) {
        guard let s = session, s.mode != .saving, Date().timeIntervalSince(shown) > 0.3 else { return }
        let p = NSEvent.mouseLocation
        if let f = strip?.frame, f.contains(p) { return }
        if let box, box.insetBy(dx: -2, dy: -2).contains(p) { return }
        finish()
    }

    /// Grows (or shrinks) the strip to fit what's been said, keeping the edge next to the grab still.
    private func resizeStrip(_ h: CGFloat) {
        guard let p = strip else { return }
        let h = ceil(max(110, h))
        guard abs(p.frame.height - h) > 0.5 else { return }
        var f = p.frame
        if stripGrowsDown { f.origin.y = f.maxY - h }
        f.size.height = h
        p.setFrame(f, display: true)
    }

    // MARK: Saved card (V4)

    private func showSaved(_ c: Capture, near frame: NSRect?) {
        hideSaved()
        let size = NSSize(width: 440, height: 112)
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
        let vis = screen?.visibleFrame ?? .zero
        var origin = NSPoint(x: vis.maxX - size.width - 16, y: vis.minY + 16)
        if let f = frame { origin = NSPoint(x: f.minX, y: f.maxY - size.height) }
        let p = CapturePanel(contentRect: NSRect(origin: origin, size: size), styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        p.level = .statusBar
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        let view = SavedCardView(captureID: c.id, undo: { [weak self] in
            if let c = CaptureLibrary.shared.capture(c.id) { CaptureLibrary.shared.delete(c, keep: false) }
            self?.hideSaved()
        }, addMore: { [weak self] in
            self?.addMore(to: c.id)
        }, open: { [weak self] in
            self?.hideSaved()
            AppState.shared.openMainWindow()
            AppState.shared.navigate(.capture(c.id))
        }, hover: { [weak self] inside in
            if inside { self?.savedTask?.cancel() } else { self?.scheduleSavedHide(after: 1.5) }
        })
        .environment(CaptureLibrary.shared)
        .focusEffectDisabled()
        p.contentView = NSHostingView(rootView: view)
        p.orderFrontRegardless()
        savedPanel = p
        // Long enough to read it and reach Undo or Add more; hovering keeps it up.
        scheduleSavedHide(after: 5)
    }

    private func scheduleSavedHide(after seconds: Double) {
        savedTask?.cancel()
        savedTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            if !Task.isCancelled { self?.hideSaved() }
        }
    }

    private func hideSaved() {
        savedTask?.cancel()
        savedPanel?.orderOut(nil)
        savedPanel = nil
    }
}

// MARK: - Views

/// V2 A: the dark strip under the grab. Recording starts on its own; no buttons.
struct CaptureStripView: View {
    @Bindable var session: CaptureSession
    /// Reports the strip's natural height so its window can grow with the words.
    var onHeight: (CGFloat) -> Void = { _ in }
    @FocusState private var typingFocused: Bool
    @State private var textHeight: CGFloat = 20

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let item = session.shared { SharedItemCard(item: item, image: session.image, app: session.context.appName) }
            strip
        }
        .fixedSize(horizontal: false, vertical: true)
        .background(GeometryReader { g in Color.clear.preference(key: StripHeight.self, value: g.size.height) })
        .onPreferenceChange(StripHeight.self) { onHeight($0) }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onChange(of: session.focusToken) { _, _ in
            DispatchQueue.main.async { typingFocused = true }
        }
    }

    private var strip: some View {
        let r = session.recorder
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                switch session.mode {
                case .recording:
                    Circle().fill(Color(hex: 0xFF453A)).frame(width: 7, height: 7)
                    Text(session.addingTo != nil ? "Adding more" : session.keepsClip ? "Recording clip" : "Recording")
                        .font(DS.caption).foregroundStyle(DS.onDark)
                    Text(Self.clock(r.elapsed)).font(DS.caption).foregroundStyle(DS.onDark2).monospacedDigit()
                    Waveform(levels: session.keepsClip ? Array(r.levels.suffix(16)) : r.levels)
                        .frame(width: session.keepsClip ? 76 : 130, height: 16)
                case .typing:
                    Image(systemName: "mic.slash").font(.system(size: 10)).foregroundStyle(DS.onDark2)
                    Text(session.message ?? "Mic off, typing").font(DS.caption).foregroundStyle(DS.onDark).lineLimit(1)
                case .saving:
                    ProgressView().controlSize(.mini)
                    Text("Saving…").font(DS.caption).foregroundStyle(DS.onDark)
                }
                Spacer(minLength: 6)
                if session.keepsClip && session.mode != .typing {
                    HStack(spacing: 5) {
                        Image(systemName: "film").font(.system(size: 9))
                        Text(session.clipChoice == true ? "Keeping video" : "Moving, keeping video").font(DS.caption).lineLimit(1)
                    }
                    .foregroundStyle(DS.onDark)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Capsule().fill(Color(hex: 0xFF453A).opacity(0.22)))
                    .transition(.opacity)
                }
                if session.keepsClip && session.mode != .typing, session.linkLabel != nil {
                    Image(systemName: "globe").font(.system(size: 10)).foregroundStyle(DS.onDark2)
                        .help(session.itemURL ?? session.pageURL ?? "")
                } else if let link = session.linkLabel {
                    HStack(spacing: 5) {
                        Image(systemName: "globe").font(.system(size: 9))
                        Text("\(link) attached").font(DS.caption).lineLimit(1)
                        if session.linkCount > 1 {
                            Text("+\(session.linkCount - 1)").font(DS.caption).foregroundStyle(DS.onDark2)
                        }
                    }
                    .foregroundStyle(DS.onDark)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Capsule().fill(Color.white.opacity(0.1)))
                }
            }
            if let earlier = session.addingTo?.note, !earlier.isEmpty {
                // What's already saved, dimmed, so it's clear the new words go on the end.
                Text("“\(earlier)”").font(DS.bodySM).foregroundStyle(DS.onDark2).lineLimit(2).truncationMode(.head)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Group {
                if session.mode == .typing {
                    TextField("", text: $session.typed, axis: .vertical)
                        .textFieldStyle(.plain)
                        .font(DS.px(15)).foregroundStyle(.white)
                        .lineLimit(1...12)
                        .focused($typingFocused)
                        .background(alignment: .topLeading) {
                            if session.typed.isEmpty {
                                Text(session.addingTo != nil ? "Add more about it…" : "Why are you saving this?").font(DS.px(15)).foregroundStyle(DS.onDark2).allowsHitTesting(false)
                            }
                        }
                } else if r.transcript.isEmpty {
                    Text(session.addingTo != nil ? "Say more about it…" : "Say why you’re saving this…").font(DS.px(15)).foregroundStyle(DS.onDark2)
                } else {
                    // Every word stays visible: the strip grows, and scrolls (pinned to the newest words)
                    // only once it reaches the edge of the screen.
                    ScrollViewReader { proxy in
                        ScrollView(.vertical) {
                            Text(r.transcript).font(DS.px(15)).foregroundStyle(.white)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(GeometryReader { g in Color.clear.preference(key: StripTextHeight.self, value: g.size.height) })
                                .id("words")
                        }
                        .scrollIndicators(.never)
                        .frame(height: min(max(textHeight, 20), session.stripMaxText))
                        .onChange(of: r.transcript) { _, _ in proxy.scrollTo("words", anchor: .bottom) }
                        .onChange(of: textHeight) { _, _ in proxy.scrollTo("words", anchor: .bottom) }
                    }
                    .onPreferenceChange(StripTextHeight.self) { textHeight = $0 }
                }
            }
            .frame(maxWidth: .infinity, minHeight: 40, alignment: .topLeading)
            ViewThatFits(in: .horizontal) {
                hints(compact: false)
                hints(compact: true)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color(hex: 0x1A1A1A).opacity(0.96)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.white.opacity(0.08)))
        .animation(.easeOut(duration: 0.2), value: session.keepsClip)
    }

    private func hints(compact: Bool) -> some View {
        HStack(spacing: 14) {
            if session.mode == .typing {
                hint("return", "save"); hint("⌘V", "attach link"); hint("esc", "cancel")
            } else {
                if !compact { hint(nil, "stop talking to save") }
                if session.clip != nil { hint("v", session.keepsClip ? "picture only" : "keep clip") }
                hint("return", "done")
                hint("tab", compact ? "type" : "type instead"); hint("esc", "cancel")
            }
            Spacer(minLength: 0)
        }
    }

    private func hint(_ key: String?, _ text: String) -> some View {
        HStack(spacing: 5) {
            if let key { Text(key.uppercased()).font(DS.label).foregroundStyle(DS.onDark) }
            Text(text.uppercased()).font(DS.label).foregroundStyle(DS.onDark2)
        }
        .tracking(0.5)
        .lineLimit(1)
        .fixedSize()
    }

    static func clock(_ t: TimeInterval) -> String { String(format: "%d:%02d", Int(t) / 60, Int(t) % 60) }
}

/// Sits on top of the strip when something came from the Share menu, so it's clear what's being saved.
struct SharedItemCard: View {
    let item: SharedItem
    let image: CGImage
    let app: String?

    var body: some View {
        HStack(spacing: 10) {
            Image(decorative: image, scale: 1).resizable().interpolation(.high).scaledToFill()
                .frame(width: 44, height: 44).clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(item.headline).font(.system(size: 12, weight: .medium)).foregroundStyle(.white).lineLimit(1)
                Text(item.detail(from: app)).font(DS.caption).foregroundStyle(DS.onDark2).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.leading, 10).padding(.trailing, 14).padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color(hex: 0x1A1A1A).opacity(0.96)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.white.opacity(0.08)))
    }
}

private struct StripHeight: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

private struct StripTextHeight: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

struct Waveform: View {
    let levels: [Float]
    var color = Color(hex: 0xA78BFA)
    var body: some View {
        HStack(alignment: .center, spacing: 2) {
            ForEach(levels.indices, id: \.self) { i in
                let v = CGFloat(min(1, max(0, levels[i])))
                Capsule().fill(v < 0.04 ? Color.white.opacity(0.25) : color)
                    .frame(width: 2.5, height: max(2.5, v * 16))
            }
        }
        .animation(.linear(duration: 0.1), value: levels)
    }
}

/// V4: "Saved to Newsletter" — gone after 5 seconds, Add more, Undo, click to open.
struct SavedCardView: View {
    @Environment(CaptureLibrary.self) private var library
    let captureID: String
    let undo: () -> Void
    /// Listen again and put what's said on the end of this capture.
    var addMore: () -> Void = {}
    let open: () -> Void
    let hover: (Bool) -> Void

    var body: some View {
        let c = library.capture(captureID)
        HStack(alignment: .top, spacing: 12) {
            CaptureThumb(id: captureID, maxPixel: 200)
                .frame(width: 64, height: 64).clipShape(RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Color(hex: 0x34C759)).font(.system(size: 12))
                    Text(savedTitle(c)).font(DS.body).foregroundStyle(.white).lineLimit(1)
                    Spacer(minLength: 4)
                    Button(action: addMore) {
                        HStack(spacing: 4) {
                            Image(systemName: "mic.fill").font(.system(size: 10))
                            Text("Add more")
                        }
                    }
                    .buttonStyle(.plainHand).font(DS.bodySM).foregroundStyle(.white).fixedSize()
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.15)))
                    .help("Say more about it")
                    Button("Undo", action: undo).buttonStyle(.plainHand).font(DS.bodySM).foregroundStyle(.white).fixedSize()
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.15)))
                }
                Text(c.map { $0.note.isEmpty ? "No note. Orca kept the link and the text it read." : "“\($0.note)”" } ?? "")
                    .font(DS.bodySM).foregroundStyle(DS.onDark).lineLimit(2)
                HStack(spacing: 6) {
                    if let s = c?.clipSeconds, s > 0 { tag("play.fill", CaptureStripView.clock(s)) }
                    if let c, !c.links.isEmpty { tag("globe", "link") }
                    if let d = c?.reminderDate { tag("bell", Capture.reminderShort(d)) }
                    if let c, !c.tagList.isEmpty { tag("number", c.tagList.prefix(2).joined(separator: " #")) }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color(hex: 0x1A1A1A).opacity(0.96)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.white.opacity(0.08)))
        .contentShape(Rectangle())
        .onTapGesture(perform: open)
        .onHover(perform: hover)
    }

    private func savedTitle(_ c: Capture?) -> String {
        let what = (c?.clipSeconds ?? 0) > 0 ? "Clip saved" : "Saved"
        return c?.collection.map { "\(what) to \($0)" } ?? what
    }

    private func tag(_ symbol: String, _ text: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol).font(.system(size: 9))
            Text(text).font(DS.caption).lineLimit(1)
        }
        .fixedSize()
        .foregroundStyle(DS.onDark)
        .padding(.horizontal, 7).padding(.vertical, 3)
        .background(Capsule().fill(Color.white.opacity(0.1)))
    }
}

/// Downscaled capture images, cached.
enum CaptureThumbs {
    static let cache = NSCache<NSString, NSImage>()

    static func image(_ id: String, maxPixel: Int) -> NSImage? {
        let key = "\(id)@\(maxPixel)" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        let url = CaptureStore.folder.appendingPathComponent("\(id).png")
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                     kCGImageSourceThumbnailMaxPixelSize: maxPixel,
                                     kCGImageSourceCreateThumbnailWithTransform: true]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        let img = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        cache.setObject(img, forKey: key)
        return img
    }
}

struct CaptureThumb: View {
    let id: String
    var maxPixel = 600
    var fit = false
    @State private var image: NSImage?

    var body: some View {
        // The picture never decides the size of its box: odd shapes (very wide, very tall) fill or fit
        // the box they're given instead of stretching it.
        DS.surface2
            .overlay {
                if let image {
                    if fit { fitted(image) }
                    else { Image(nsImage: image).resizable().interpolation(.high).scaledToFill() }
                }
            }
            .clipped()
        .task(id: id) {
            let id = id, px = maxPixel
            image = await Task.detached(priority: .userInitiated) { CaptureThumbs.image(id, maxPixel: px) }.value
        }
    }

    /// Shown whole, but never blown up past its own size into a blur. A tiny picture (an icon) is shown
    /// a little bigger with sharp pixels, so it's visible without going soft.
    private func fitted(_ image: NSImage) -> some View {
        let s = image.size
        let natural = max(s.width, s.height) < CGFloat(maxPixel)   // not shrunk on loading: this is its real size
        let tiny = max(s.width, s.height) < 100
        let limit: CGFloat = natural ? (tiny ? 4 : 1) : .infinity
        return Image(nsImage: image).resizable().interpolation(tiny ? .none : .high).scaledToFit()
            .frame(maxWidth: s.width * limit, maxHeight: s.height * limit)
    }
}

/// The dim around a grab while you talk: the screen darkens, the grabbed box stays clear with a purple edge.
final class GrabSpotlightView: NSView {
    let hole: NSRect
    init(frame: NSRect, hole: NSRect) { self.hole = hole; super.init(frame: frame) }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        let edge = hole.insetBy(dx: -2, dy: -2)
        let dim = NSBezierPath(rect: bounds)
        dim.append(NSBezierPath(roundedRect: edge, xRadius: 3, yRadius: 3))
        dim.windingRule = .evenOdd
        NSColor.black.withAlphaComponent(0.6).setFill()
        dim.fill()
        let border = NSBezierPath(roundedRect: edge.insetBy(dx: 1, dy: 1), xRadius: 3, yRadius: 3)
        border.lineWidth = 2
        NSColor(red: 0x8B / 255, green: 0x5C / 255, blue: 0xF6 / 255, alpha: 1).setStroke()
        border.stroke()
    }
}
