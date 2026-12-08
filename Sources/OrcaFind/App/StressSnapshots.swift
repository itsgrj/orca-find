import SwiftUI

/// Worst-case screens, for catching layouts that only break with real-life content (dev only).
/// Run through `tools/ui-check.sh`, which builds a throwaway copy of the app, a fake home full of nasty
/// file names and a scratch captures folder, then compares the pictures with the last approved set:
/// `ORCA_CAPTURES_DIR=<scratch> OrcaFind --snapshot <outdir> --root <fakehome> --stress [--only <prefix,…>]`
///
/// Every shot is taken at the normal window size and at the smallest size the window allows.
/// Names: st-<area>-<what>[-small][-dark].png
@MainActor
enum StressSnapshots {
    static let normal = NSSize(width: 1340, height: 900)
    /// The window's minimum size (OrcaFindApp: minWidth 1080, minHeight 720).
    static let smallest = NSSize(width: 1080, height: 720)

    static func run(_ outDir: URL) {
        guard ProcessInfo.processInfo.environment["ORCA_CAPTURES_DIR"] != nil else {
            print("Set ORCA_CAPTURES_DIR to a scratch folder first (samples are never written to your real captures)."); exit(1)
        }
        let state = AppState.shared
        let prefs = Preferences.shared
        prefs.onboarded = true
        state.inlineChrome = true
        if CaptureStore.shared.all().isEmpty { Snapshot.seedCaptures(); seedNastyCaptures() }
        CaptureLibrary.shared.reload()
        FileIndex.shared.onReady.append { TidyModel.shared.scan(); DuplicatesModel.shared.scan() }
        FileIndex.shared.start()
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: normal), styleMask: [.borderless], backing: .buffered, defer: false)
        window.setFrameOrigin(NSPoint(x: -4000, y: -4000))

        @MainActor func shot<V: View>(_ v: V, _ name: String, _ size: NSSize, dark: Bool = false, wait: Double = 2.0, scrollToEnd: Bool = false) async {
            let host = NSHostingView(rootView: v.environment(state).environment(CaptureLibrary.shared).frame(width: size.width, height: size.height))
            host.frame = NSRect(origin: .zero, size: size)
            host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.setContentSize(size)
            window.contentView = host
            window.orderFront(nil)
            try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            // Scrolled all the way down: what slides out of view at the top, and what the end looks like.
            if scrollToEnd {
                func scrollViews(_ v: NSView) -> [NSScrollView] { ((v as? NSScrollView).map { [$0] } ?? []) + v.subviews.flatMap(scrollViews) }
                for sv in scrollViews(host) {
                    guard let doc = sv.documentView else { continue }
                    // Bottom content inset included (the room kept under the last row for the update chip).
                    let maxY = max(0, doc.frame.height - sv.contentView.bounds.height + sv.contentInsets.bottom)
                    sv.contentView.scroll(to: NSPoint(x: 0, y: doc.isFlipped ? maxY : 0))
                    sv.reflectScrolledClipView(sv.contentView)
                }
                try? await Task.sleep(nanoseconds: 700_000_000)
            }
            host.layoutSubtreeIfNeeded()
            if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: outDir.appendingPathComponent(name + ".png"))
            }
        }
        func reset() {
            CaptureDetailScreen.renameOnAppear = nil
            state.searchText = ""; state.selection = []; state.showInspector = false; state.toast = nil
            state.filters = BrowserFilters(); prefs.viewMode = .grid
            state.capturesFolder = nil; state.capturesTag = nil; state.capturesQuery = ""
        }
        let only = CommandLine.arguments.firstIndex(of: "--only").map { CommandLine.arguments[$0 + 1].split(separator: ",").map(String.init) }
        // A name is wanted when it starts with a requested prefix, or (for a group such as "st-panel")
        // when a requested name falls inside it. The group may then take a few more shots than asked.
        func want(_ n: String) -> Bool { only.map { $0.contains { n.hasPrefix($0) || $0.hasPrefix(n) } } ?? true }
        func capture(_ title: String) -> Capture? { CaptureLibrary.shared.items.first { $0.title == title } }

        Task { @MainActor in
            var waited = 0
            while !FileIndex.shared.isReady && waited < 150 { try? await Task.sleep(nanoseconds: 100_000_000); waited += 1 }
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            seedNastyFolders()
            state.refreshStats()
            try? await Task.sleep(nanoseconds: 1_500_000_000)

            // Whole-window screens. Each one: normal size, smallest size; the ones marked dark also in dark mode.
            var screens: [(String, Bool, @MainActor () -> Void)] = [
                ("st-home", true, { state.navigate(.home) }),
                ("st-search-long-query", false, { state.navigate(.home); state.searchText = Nasty.longQuery }),
                ("st-search-no-results", false, { state.navigate(.home); state.searchText = Nasty.unbreakable }),
                ("st-library", true, { state.navigate(.library) }),
                ("st-images-grid", false, { state.navigate(.category(.images)) }),
                ("st-images-list", false, { prefs.viewMode = .list; state.navigate(.category(.images)) }),
                ("st-documents-list", true, { prefs.viewMode = .list; state.navigate(.category(.documents)) }),
                ("st-documents-grid", false, { state.navigate(.category(.documents)) }),
                ("st-documents-inspector", false, {
                    state.navigate(.category(.documents))
                    if let f = state.visibleItems.max(by: { $0.name.count < $1.name.count }) { state.selection = [f.id] }
                    state.showInspector = true
                }),
                ("st-documents-toast", false, { state.navigate(.category(.documents)); state.showToast(Nasty.toast, undo: {}) }),
                ("st-recents-list", false, { prefs.viewMode = .list; state.navigate(.recents) }),
                ("st-large-files", false, { state.navigate(.largeFiles) }),
                ("st-downloads", true, { state.navigate(.downloadedFrom(nil)) }),
                ("st-tidy", true, { state.navigate(.cleanUp) }),
                ("st-tidy-review-downloads", false, { state.navigate(.cleanUpReview(.forgottenDownloads)) }),
                ("st-duplicates", false, { state.navigate(.duplicates) }),
                ("st-smart-folder-long", false, { if let f = state.smartFolders.first(where: { $0.name == Nasty.folderName }) { state.navigate(.smartFolder(f.id)) } }),
                ("st-smart-folder-empty", false, { if let f = state.smartFolders.first(where: { $0.name == Nasty.emptyFolderName }) { state.navigate(.smartFolder(f.id)) } }),
                ("st-captures", true, { state.navigate(.captures) }),
                ("st-captures-collection-long", false, { state.capturesFolder = .collection(Nasty.collection); state.navigate(.captures) }),
                ("st-captures-tag-long", false, { state.capturesTag = Nasty.longTag; state.navigate(.captures) }),
                ("st-captures-search-none", false, { state.navigate(.captures); state.capturesQuery = Nasty.unbreakable }),
                // Renaming the title: the box grows with the words.
                ("st-capture-renaming", false, {
                    if let c = capture(Nasty.longTitle) { CaptureDetailScreen.renameOnAppear = c.id; state.navigate(.capture(c.id)) }
                }),
            ]
            // A detail page for every nasty capture.
            for (slug, title) in Nasty.captureTitles {
                screens.append(("st-capture-\(slug)", slug == "long-everything", { if let c = capture(title) { state.navigate(.capture(c.id)) } }))
            }
            for (name, dark, setup) in screens where want(name) {
                for size in [normal, smallest] {
                    let small = size == smallest
                    for d in (dark && !small ? [false, true] : [false]) {
                        reset(); setup()
                        await shot(MainView(), name + (small ? "-small" : "") + (d ? "-dark" : ""), size, dark: d, wait: 2.2)
                    }
                }
            }
            reset()

            // The same screens scrolled to the very end (a title sliding under the top edge, a cut-off last row).
            let scrolled: [(String, @MainActor () -> Void)] = [
                ("st-scrolled-capture-long-everything", { if let c = capture(Nasty.longTitle) { state.navigate(.capture(c.id)) } }),
                ("st-scrolled-capture-many-tags", { if let c = capture("Forty tags") { state.navigate(.capture(c.id)) } }),
                ("st-scrolled-capture-unbreakable", { if let c = capture(Nasty.unbreakable) { state.navigate(.capture(c.id)) } }),
                ("st-scrolled-captures-collection", { state.capturesFolder = .collection(Nasty.collection); state.navigate(.captures) }),
                ("st-scrolled-documents-list", { prefs.viewMode = .list; state.navigate(.category(.documents)) }),
                ("st-scrolled-home", { state.navigate(.home) }),
                ("st-scrolled-tidy", { state.navigate(.cleanUp) }),
            ]
            for (name, setup) in scrolled where want(name) {
                for size in [normal, smallest] {
                    reset(); setup()
                    await shot(MainView(), name + (size == smallest ? "-small" : ""), size, wait: 2.2, scrollToEnd: true)
                }
            }
            reset()

            // "A new version is ready": the bottom-left chip and the menu bar footer chip (Paper: Proposal · Update ready).
            if want("st-update") {
                let up = Updater.shared
                let shots: [(String, Updater.Phase, String, Bool, Bool, @MainActor () -> Void)] = [
                    // name, phase, version, dark too, scrolled to the end, screen
                    ("st-update-library", .ready, "1.3.4", true, false, { state.navigate(.library) }),
                    ("st-update-downloading", .downloading(0.42), "1.3.4", false, false, { state.navigate(.library) }),
                    ("st-update-restarting", .installing, "1.3.4", false, false, { state.navigate(.library) }),
                    ("st-update-long-version", .ready, "12.10.3", false, false, { state.navigate(.cleanUp) }),
                    ("st-update-scrolled-home", .ready, "1.3.4", false, true, { state.navigate(.home) }),
                    ("st-update-scrolled-documents-list", .ready, "1.3.4", false, true, { prefs.viewMode = .list; state.navigate(.category(.documents)) }),
                ]
                for (name, phase, version, dark, scroll, setup) in shots where want(name) {
                    for size in [normal, smallest] {
                        for d in (dark && size == normal ? [false, true] : [false]) {
                            reset(); up.debugSet(phase: phase, version: version); setup()
                            await shot(MainView(), name + (size == smallest ? "-small" : "") + (d ? "-dark" : ""), size, dark: d, wait: 2.2, scrollToEnd: scroll)
                        }
                    }
                }
                up.debugSet(phase: .ready, version: "1.3.4")
                await shot(MenuBarView().fixedSize().background(Color(white: 0.92)), "st-update-menubar", NSSize(width: 460, height: 640))
                await shot(MenuBarView().fixedSize().background(Color(white: 0.12)), "st-update-menubar-dark", NSSize(width: 460, height: 640), dark: true)
                up.debugSet(phase: .downloading(0.42), version: "1.3.4")
                await shot(MenuBarView().fixedSize().background(Color(white: 0.92)), "st-update-menubar-downloading", NSSize(width: 460, height: 640))
                up.debugSet(phase: .idle, version: "")
                reset()
            }

            // Panels and popovers with nasty content.
            if want("st-panel") {
                if let c = capture(Nasty.captureTitles[0].1) {
                    await shot(SavedCardView(captureID: c.id, undo: {}, open: {}, hover: { _ in }).padding(20).background(Color(hex: 0xDADDE2)),
                               "st-panel-saved-card-long", NSSize(width: 480, height: 152))
                    let img = NSImage(contentsOf: c.imageURL)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
                    if let img {
                        for (slug, words) in [("unbreakable", Nasty.unbreakable), ("emoji", Nasty.emojiNote), ("long", Nasty.longNote)] {
                            let s = CaptureSession(image: img, pointSize: CGSize(width: 599, height: 412), context: CaptureContext())
                            s.pageURL = Nasty.longURL
                            s.recorder.transcript = words
                            s.recorder.elapsed = 7
                            s.recorder.levels = (0..<28).map { i in i < 20 ? Float(0.2 + Double(i % 5) * 0.15) : 0 }
                            await shot(CaptureStripView(session: s).padding(20).background(Color(hex: 0xDADDE2)), "st-panel-strip-\(slug)", NSSize(width: 640, height: 330))
                        }
                    }
                }
                await shot(AddTagPopover(existing: CaptureLibrary.shared.tagNames, have: Array(Nasty.tags.prefix(3))) { _ in }, "st-panel-add-tag", NSSize(width: 300, height: 270))
                await shot(NewCollectionPopover(existing: [Nasty.collection, "Recipes", Nasty.unbreakable]) { _ in }, "st-panel-new-collection", NSSize(width: 300, height: 230))
                let qm = QuickSearchModel()
                qm.query = Nasty.longQuery
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                await shot(QuickSearchView(model: qm), "st-panel-quick-search-long", NSSize(width: 700, height: 480))
                await shot(MenuBarView().fixedSize().background(Color(white: 0.92)), "st-panel-menubar", NSSize(width: 460, height: 640))
                await shot(MenuBarView().fixedSize().background(Color(white: 0.12)), "st-panel-menubar-dark", NSSize(width: 460, height: 640), dark: true)
                MenuUI.shared.toast = MenuToastInfo(message: Nasty.toast, undo: {})
                await shot(MenuToastView().fixedSize().background(Color(white: 0.92)), "st-panel-menu-toast", NSSize(width: 400, height: 80))
                MenuUI.shared.toast = nil
                state.navigate(.category(.documents))
                if let f = state.visibleItems.max(by: { $0.name.count < $1.name.count }) {
                    await shot(InspectorPanel(item: f).background(DS.surface), "st-panel-inspector-long-name", NSSize(width: 300, height: 860))
                }
                var draft = FolderDraft(folder: SmartFolder(name: Nasty.folderName, rules: Nasty.manyRules), isNew: false)
                draft.description = Nasty.longNote
                await shot(SmartFolderSheet(draft: draft), "st-panel-rules-sheet-long", NSSize(width: 840, height: 590))
                await shot(SmartFolderSheet(draft: draft), "st-panel-rules-sheet-long-dark", NSSize(width: 840, height: 590), dark: true)
            }
            // Menu bar search narrowed by file type (the user's case, 7 Dec: "rocketlane", then just the PDFs).
            if want("st-menusearch") {
                let ms = MenuBarController.shared.search
                let files = state.index.items.filter { !$0.isFolder }
                func some(_ exts: Set<String>, _ n: Int) -> [FileItem] {
                    Array(files.filter { exts.contains($0.ext.lowercased()) }.sorted { $0.name.count > $1.name.count }.prefix(n))
                }
                var mixed: [FileItem] = some(["pdf"], 4)
                mixed += some(["md"], 3)
                mixed += some(["png", "jpg", "jpeg"], 2)
                mixed += some(["docx", "doc"], 2)
                mixed += some(["xlsx", "csv", "numbers"], 2)
                mixed += some(["mp4", "mov"], 1)
                mixed += some(["zip"], 1)
                let pdfType = MenuSearchType.order[0]
                // Last number: how many of the shown files are picked (⌘-click) to drag out together (8 Dec).
                let cases: [(String, [FileItem], MenuSearchType?, Bool, Int)] = [
                    ("st-menusearch-all", mixed, nil, false, 0),
                    ("st-menusearch-pdfs", mixed, pdfType, false, 0),
                    ("st-menusearch-pdfs-dark", mixed, pdfType, true, 0),
                    ("st-menusearch-one-type", some(["pdf"], 5), nil, false, 0),
                    ("st-menusearch-one-result", some(["pdf"], 1), nil, false, 0),
                    ("st-menusearch-picked-all", mixed, pdfType, false, 4),
                    ("st-menusearch-picked-dark", mixed, pdfType, true, 4),
                    ("st-menusearch-picked-one", mixed, nil, false, 1),
                ]
                for (name, items, type, dark, picks) in cases where want(name) {
                    ms.query = "rocketlane"
                    try? await Task.sleep(nanoseconds: 1_200_000_000)
                    ms.results = items
                    MenuUI.shared.searchType = type
                    let shown = MenuSearchType.narrow(items, to: type)
                    MenuUI.shared.picked = Set(shown.prefix(picks).map(\.id))
                    await shot(MenuBarView().fixedSize().background(Color(white: dark ? 0.12 : 0.92)), name, NSSize(width: 460, height: 640), dark: dark)
                }
                ms.query = ""; ms.results = []; MenuUI.shared.searchType = nil
                // The downloads list with three files picked, one of them further down.
                if want("st-menusearch-picked-downloads") {
                    let recent = state.homeStats.recentDownloads
                    MenuUI.shared.picked = Set([0, 1, 4].compactMap { recent.indices.contains($0) ? recent[$0].id : nil })
                    await shot(MenuBarView().fixedSize().background(Color(white: 0.92)), "st-menusearch-picked-downloads", NSSize(width: 460, height: 640))
                }
                MenuUI.shared.clearPicks()
                // The row tooltip with the pointer at the far right and at the very bottom (user's screenshot, 8 Dec:
                // it ran off the right edge and a row's folder tag drew over it).
                for (name, at) in [("st-menusearch-tip-right", CGPoint(x: 412, y: 230)), ("st-menusearch-tip-bottom", CGPoint(x: 300, y: 5000))] where want(name) {
                    MenuUI.shared.tip = ("stress", at)
                    await shot(MenuBarView().fixedSize().background(Color(white: 0.92)), name, NSSize(width: 460, height: 640))
                }
                MenuUI.shared.tip = nil
            }
            // Copy with details cards: the picture with what was said written underneath (chat apps drop text pasted with a picture).
            if want("st-aicard") {
                for (slug, title) in Nasty.captureTitles {
                    if let c = capture(title), let png = AICard.png(for: c) { try? png.write(to: outDir.appendingPathComponent("st-aicard-\(slug).png")) }
                }
                // The case from the user's screenshot (2 Dec): a small dashboard grab, a spoken question, one link.
                var c = Capture(id: "stress-aicard-small", created: reference)
                c.title = "WORK: Academy Website Analytics"
                c.note = "What exactly do we mean by catalog views and what's the rationale behind the need for tracking catalog views?"
                c.pageURL = "https://claude.ai/artifact/2f6c1e8a-9b3d-4c2e-8f1a-3jRDQbhNGTLVA#top"; c.sourceApp = "Dia"
                c.collection = "User Academy SEO dashboard"; c.addTag("academy", origin: "orca"); c.addTag("seo", origin: "orca")
                let ctx = CGContext(data: nil, width: 608, height: 412, bitsPerComponent: 8, bytesPerRow: 0,
                                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                ctx.setFillColor(NSColor(hex: 0x262626).cgColor); ctx.fill(CGRect(x: 0, y: 0, width: 608, height: 412))
                if let img = ctx.makeImage(), let png = AICard.render(c, picture: img)?.representation(using: .png, properties: [:]) {
                    try? png.write(to: outDir.appendingPathComponent("st-aicard-small-screenshot.png"))
                }
            }
            print("stress snapshots written to \(outDir.path)")
            exit(0)
        }
    }

    // MARK: - Nasty data

    enum Nasty {
        static let longTitle = "The complete and unabridged guide to pricing pages, onboarding flows, and every single thing we learned while rebuilding the checkout for the third time this year"
        static let unbreakable = "Screenshot_2026-11-26_at_09.45.12_FINAL_v3_really-final_copy_copy(2)_DO-NOT-DELETE_backup"
        static let longNote = "Okay so this is the one I was talking about in the standup, the pricing page where they moved the annual toggle above the plans and the conversion apparently went up a lot, I want to compare it with ours on Monday and also send it to the design team because the way they show the savings badge is much clearer than what we have, and remind me to check whether they also changed the free trial length because I think it was fourteen days before and now it says thirty, tag it pricing and design and put it in the competitor research collection please, oh and the font they use for the numbers is really nice too, find out what it is."
        static let emojiNote = "🔥🔥🔥 この価格ページ最高 · மிக அருமையான வடிவமைப்பு · رائع جدا 👏 Ünïcödé çhàràctérs everywhere 🎉👀✨"
        static let longURL = "https://www.example-very-long-domain-name-for-testing.com/blog/2026/11/26/the-complete-guide-to-pricing-pages-and-onboarding?utm_source=newsletter&utm_medium=email&utm_campaign=black_friday_2026&ref=abcdefghijklmnopqrstuvwxyz0123456789"
        static let longQuery = "all the pdf invoices from acme corporation and the screenshots of the pricing page that I downloaded last month from gmail or chrome"
        static let collection = "Competitor research for the Q1 2027 pricing and packaging overhaul"
        static let longTag = "competitor-pricing-q1-27" // 24 letters, the longest a tag may be
        static let tags = ["pricing", "design", "competitor-pricing-q1-27", "onboarding", "checkout", "copywriting", "conversion",
                           "free-trial", "typography", "annual-billing", "savings-badge", "landing-pages", "ab-tests", "growth"]
        static let toast = "Moved 248 items to the Trash · 3.4 GB · including \(unbreakable).pdf"
        static let folderName = "Every invoice, receipt and statement from Acme Corporation and its subsidiaries since 2019"
        static let emptyFolderName = "Nothing matches this one"
        static let manyRules: [SmartRule] = [
            SmartRule(field: .kind, value: "pdfs"), SmartRule(field: .text, value: "acme corporation invoice receipt statement"),
            SmartRule(field: .date, value: "this year"), SmartRule(field: .text, value: unbreakable),
        ]
        static let ocr = String(repeating: "Starter $0 · Pro $12 per seat per month billed annually · Team $29 · Enterprise: talk to sales. Every plan includes unlimited projects, priority support and SSO on Team and above. ", count: 12)
        /// (file-name-safe slug, title) for every nasty capture; the detail page of each one is shot.
        static let captureTitles: [(String, String)] = [
            ("long-everything", longTitle),
            ("unbreakable", unbreakable),
            ("emoji", "🎉 価格ページ · விலை பக்கம் · صفحة الأسعار 🔥"),
            ("empty", ""),
            ("one-letter", "A"),
            ("tall-picture", "Very tall screenshot of a whole page"),
            ("wide-picture", "Very wide banner"),
            ("tiny-picture", "Tiny icon"),
            ("many-tags", "Forty tags"),
            // The user's screenshot (2 Dec): a voice note, one link, a collection of a few.
            ("academy", "WORK: Academy Website Analytics"),
        ]
    }

    /// 2 AM six days ago (the fake files use 2 AM today too), so every run on the same day draws the same dates.
    static let reference = Calendar.current.date(byAdding: .day, value: -6, to: Calendar.current.startOfDay(for: Date()))!.addingTimeInterval(2 * 3600)

    static func seedNastyCaptures() {
        func picture(_ w: Int, _ h: Int, _ hex: UInt32) -> CGImage {
            let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.setFillColor(NSColor(hex: hex).cgColor); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.setFillColor(NSColor.white.withAlphaComponent(0.5).cgColor)
            for i in stride(from: 0, to: max(w, h), by: 40) { ctx.fill(CGRect(x: i % max(w, 1), y: i % max(h, 1), width: 20, height: 20)) }
            return ctx.makeImage()!
        }
        for (i, (slug, title)) in Nasty.captureTitles.enumerated() {
            var c = Capture(id: "stress-\(slug)", created: reference.addingTimeInterval(Double(-i) * 3600))
            c.title = title
            var size = (w: 900, h: 600)
            switch slug {
            case "long-everything":
                c.note = Nasty.longNote; c.ocr = Nasty.ocr; c.sourceApp = "Google Chrome"
                c.pageURL = Nasty.longURL; c.itemURL = Nasty.longURL + "&item=1"
                c.pastedLinks = [Nasty.longURL + "&pasted=1", "https://docs.google.com/document/d/1aBcDeFgHiJkLmNoPqRsTuVwXyZ0123456789/edit"]
                c.collection = Nasty.collection; c.collectionPhrase = "put it in the competitor research collection"
                c.reminderDate = reference.addingTimeInterval(3 * 86_400); c.reminderPhrase = "remind me to check whether they also changed the free trial length"
                for t in Nasty.tags { c.addTag(t, origin: t.count % 2 == 0 ? "orca" : "said") }
                c.audioSeconds = 167   // a voice note: the player shows (an empty file stands in for the recording)
                FileManager.default.createFile(atPath: c.audioURL.path, contents: Data())
            case "unbreakable":
                c.note = Nasty.unbreakable; c.ocr = Nasty.unbreakable; c.sourceApp = Nasty.unbreakable
                c.pageURL = Nasty.longURL; c.collection = Nasty.unbreakable
                c.addTag(Nasty.unbreakable.lowercased(), origin: "you")
            case "emoji":
                c.note = Nasty.emojiNote; c.ocr = Nasty.emojiNote; c.sourceApp = "Safari"
                c.addTag("日本語", origin: "you"); c.addTag("தமிழ்", origin: "said"); c.addTag("🔥", origin: "you")
            case "one-letter":
                c.note = "k"; c.ocr = "A"; c.sourceApp = "X"; c.addTag("a", origin: "you")
            case "tall-picture": size = (w: 400, h: 6000); c.note = "The whole page, top to bottom."
            case "wide-picture": size = (w: 6000, h: 220); c.note = "Banner."
            case "tiny-picture": size = (w: 12, h: 12); c.note = "Favicon."
            case "academy":
                size = (w: 608, h: 412)
                c.note = "What exactly do we mean by catalog views and what's the rationale behind the need for tracking catalog views?"
                c.pageURL = "https://claude.ai/artifact/2f6c1e8a-9b3d-4c2e-8f1a-3jRDQbhNGTLVA#top"; c.sourceApp = "Dia"
                c.collection = "User Academy SEO dashboard"
                c.addTag("academy", origin: "orca"); c.addTag("seo", origin: "orca")
                c.audioSeconds = 33
                FileManager.default.createFile(atPath: c.audioURL.path, contents: Data())
            case "many-tags":
                c.note = "Lots of tags."
                for n in 0..<40 { c.addTag(n % 3 == 0 ? "tag-number-\(n)-with-words" : "t\(n)", origin: n % 2 == 0 ? "orca" : "you") }
            default: break // "empty": nothing at all
            }
            c.width = size.w; c.height = size.h
            _ = CaptureStore.writePNG(picture(size.w, size.h, [0x1E3A8A, 0x7C3AED, 0x0E7490, 0xC2410C][i % 4]), to: c.imageURL)
            CaptureStore.shared.save(c)
        }
        // Enough plain ones that the grid fills up and has to scroll.
        for n in 0..<36 {
            var c = Capture(id: "stress-filler-\(n)", created: reference.addingTimeInterval(Double(-n - 20) * 7200))
            c.title = n % 4 == 0 ? Nasty.longTitle : "Filler capture \(n)"
            c.note = n % 3 == 0 ? Nasty.longNote : "Short note \(n)."
            c.width = 900; c.height = n % 2 == 0 ? 600 : 1400
            if n % 5 == 0 { c.collection = Nasty.collection }
            else if n % 7 == 1 { c.collection = "User Academy SEO dashboard" }   // so its stack has a few pictures
            _ = CaptureStore.writePNG(picture(c.width, c.height, [0x334155, 0x166534, 0x9D174D][n % 3]), to: c.imageURL)
            CaptureStore.shared.save(c)
        }
    }

    static func seedNastyFolders() {
        let state = AppState.shared
        guard !state.smartFolders.contains(where: { $0.name == Nasty.folderName }) else { return }
        state.smartFolders += [
            SmartFolder(name: Nasty.folderName, rules: Nasty.manyRules, matchAll: false, showOnHome: true),
            SmartFolder(name: Nasty.emptyFolderName, rules: [SmartRule(field: .text, value: Nasty.unbreakable)]),
            SmartFolder(name: Nasty.unbreakable, rules: [SmartRule(field: .kind, value: "pdfs")], showOnHome: true),
        ]
        state.refreshStats()
    }
}
