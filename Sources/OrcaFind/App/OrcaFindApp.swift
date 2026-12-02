import SwiftUI
import Quartz

@main
struct OrcaFindApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var state = AppState.shared

    init() {
        MCPServer.runIfRequested()
        DebugCLI.runIfRequested()
        EditDebug.runIfRequested()
        UpdateDebug.runIfRequested()
        // Before any window exists, so every switch, segmented picker and pop-up shows the hand.
        MainActor.assumeIsolated { NativeControlCursor.install() }
    }

    var body: some Scene {
        Window("OrcaFind", id: "main") {
            MainView()
                .environment(state)
                .environment(CaptureLibrary.shared)
                .focusEffectDisabled()
                .frame(minWidth: 1080, minHeight: 720)
                .onOpenURL { URLRouter.handle($0) }
        }
        .defaultSize(width: 1340, height: 900)
        .windowToolbarStyle(.unified(showsTitle: false))
        .commands { AppCommands(state: state) }

        Settings {
            SettingsView()
                .environment(state)
                .focusEffectDisabled()
        }

        // The menu bar icon is our own status item (UI/MenuBar.swift), so files can be dropped on it.
    }
}

/// The orca silhouette from the app icon as an 18pt template image (tools/icon/make_icon.py).
enum MenuBarGlyph {
    static let image: NSImage = {
        let img = Bundle.main.image(forResource: "MenuBarIcon")
            ?? NSImage(systemSymbolName: "magnifyingglass.circle", accessibilityDescription: "OrcaFind")!
        img.size = NSSize(width: 18, height: 18)
        img.isTemplate = true
        return img
    }()
}

struct AppCommands: Commands {
    let state: AppState

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("Open") { state.openSelection() }
                .keyboardShortcut("o")
            Button("Show in Finder") { FileActions.revealInFinder(state.selectedItems) }
                .keyboardShortcut("r", modifiers: [.command, .option])
            Button("Pin Folder to Sidebar") { if let i = state.selectedItems.first { state.pin(i) } }
                .keyboardShortcut("p", modifiers: [.command, .control])
            Divider()
            Button("Copy Path") { FileActions.copyPath(state.selectedItems) }
                .keyboardShortcut("c", modifiers: [.command, .option])
            Button("Move to Trash") { state.trashSelection() }
        }

        CommandMenu("Find") {
            Button("Quick Search (\(state.prefs.quickSearchHotKey.display))") { QuickSearchController.shared.toggle() }
            Button("Capture Part of the Screen (\(state.prefs.captureHotKey.display))") { CaptureController.shared.start() }
            Button("Search") { state.focusSearch() }
                .keyboardShortcut("f")
            Button("Search by Voice") { state.focusSearch(); state.startVoiceSearch() }
                .keyboardShortcut("f", modifiers: [.command, .option])
            Button("Save as Smart Folder…") { state.showSaveFolder = true }
                .keyboardShortcut("s", modifiers: [.command, .option])
                .disabled(state.searchText.isEmpty || state.section != .search)
            Button("New Smart Folder…") { state.openMainWindow(); state.newFolderSheet() }
                .keyboardShortcut("n", modifiers: [.command, .shift])
            Divider()
            Button("Downloaded From") { state.navigate(.downloadedFrom(nil)) }
                .keyboardShortcut("j", modifiers: [.command, .shift])
            Button("Copy Text from Images") { state.copyTextFromSelection() }
                .keyboardShortcut("c", modifiers: [.command, .shift])
            Button("Inspector") { state.showInspector.toggle() }
                .keyboardShortcut("i")
            Button("Search (⌘K)") { state.focusSearch() }
                .keyboardShortcut("k")
        }

        CommandGroup(before: .toolbar) {
            Button("as Grid") { state.prefs.viewMode = .grid }
                .keyboardShortcut("1")
            Button("as List") { state.prefs.viewMode = .list }
                .keyboardShortcut("2")
            Divider()
            Button("Bigger Cards") { state.biggerCards() }
                .keyboardShortcut("+")
            Button("Bigger Cards") { state.biggerCards() }
                .keyboardShortcut("=")
            Button("Smaller Cards") { state.smallerCards() }
                .keyboardShortcut("-")
            Divider()
            Button("Quick Look (Space)") { state.toggleQuickLook() }
            Button("Light / Dark") { state.prefs.toggleDark() }
                .keyboardShortcut("t", modifiers: [.command, .control])
            Divider()
        }

        CommandMenu("Go") {
            Button("Home") { state.navigate(.home) }
                .keyboardShortcut("h", modifiers: [.command, .shift])
            Button("Context Capture") { state.navigate(.captures) }
                .keyboardShortcut("c", modifiers: [.command, .shift, .option])
            Button("Library") { state.navigate(.library) }
                .keyboardShortcut("l", modifiers: [.command, .shift])
            Button("Recents") { state.navigate(.recents) }
            ForEach(FileCategory.library) { c in
                Button(c.title) { state.navigate(.category(c)) }
            }
            Divider()
            Button("Screenshots") { state.navigate(.screenshots) }
            Button("Large Files") { state.navigate(.largeFiles) }
            Divider()
            Button("Duplicates") { state.navigate(.duplicates) }
                .keyboardShortcut("d", modifiers: [.command, .shift])
            Button("Clean Up") { state.navigate(.cleanUp) }
                .keyboardShortcut("k", modifiers: [.command, .shift])
        }

        CommandMenu("Music") {
            Button(state.player.isPlaying ? "Pause" : "Play") { state.player.toggle() }
                .keyboardShortcut(.space, modifiers: .command)
                .disabled(state.player.current == nil)
            Button("Next Song (⌘→)") { state.player.next() }
                .disabled(state.player.current == nil)
            Button("Previous Song (⌘←)") { state.player.previous() }
                .disabled(state.player.current == nil)
            Divider()
            Button("Stop") { state.player.stop() }
                .disabled(state.player.current == nil)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var keyMonitor: Any?

    func applicationDidFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated {
            FontLoader.register()
            if Snapshot.requested {
                NSApp.windows.forEach { $0.orderOut(nil) }
                Snapshot.run()
                return
            }
            BackgroundCursor.enable()
            let prefs = Preferences.shared
            NSApp.appearance = prefs.appearance.nsAppearance
            HotKeyCenter.shared.handler = { QuickSearchController.shared.toggle() }
            HotKeyCenter.shared.register(prefs.quickSearchHotKey)
            HotKeyCenter.shared.setHandler(.capture) { CaptureController.shared.start() }
            CaptureLog.log("OrcaFind started · Accessibility \(PageInspector.isAllowed ? "allowed" : "NOT allowed") · Screen Recording \(ScreenGrab.hasPermission ? "allowed" : "NOT allowed")")
            // A permission granted to an older, differently signed copy looks switched on in System Settings
            // but doesn't count. Ask once per version, so the switch ends up on for this copy.
            let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
            if !PageInspector.isAllowed, UserDefaults.standard.string(forKey: "askedPageAccessBuild") != build {
                UserDefaults.standard.set(build, forKey: "askedPageAccessBuild")
                PageInspector.askForAccess()
            }
            ShareMenu.enableOnce()
            if prefs.capturesEnabled { HotKeyCenter.shared.register(prefs.captureHotKey, slot: .capture) }
            HotKeyCenter.shared.setHandler(.shelf) { DropShelfController.shared.toggle() }
            if prefs.shelfEnabled { HotKeyCenter.shared.register(prefs.shelfHotKey, slot: .shelf) }
            _ = AppState.shared
            MenuBarController.shared.sync()
            DropShelfController.shared.sync()
            OrcaServices.register()
            SpotlightIndex.start()
            Updater.shared.start()
            FileIndex.shared.onReady.append {
                TidyModel.shared.scan()
            }
            FileIndex.shared.start()
            // Load MobileCLIP in the background so the first description search is instant.
            if prefs.smartPictures { MobileCLIP.warmUp() }
            AutoCleanup.shared.start()
            // Once: re-listen to older voice notes so ones that lost words get them back.
            NoteTranscriber.startupPass()
            installKeyMonitor()
            MenuProbe.runIfRequested()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { MainActor.assumeIsolated { AppState.shared.openMainWindow() } }
        return true
    }

    func application(_ application: NSApplication, continue userActivity: NSUserActivity,
                     restorationHandler: @escaping ([any NSUserActivityRestoring]) -> Void) -> Bool {
        MainActor.assumeIsolated { SpotlightIndex.open(userActivity) }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        MainActor.assumeIsolated { urls.forEach(URLRouter.handle) }
    }

    // Quick Look panel control lives at the end of the responder chain.
    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }
    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            panel.dataSource = QuickLookCoordinator.shared
            panel.delegate = QuickLookCoordinator.shared
        }
    }
    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {}

    private func installKeyMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            MainActor.assumeIsolated { KeyRouter.handle(event) } ? nil : event
        }
    }
}

/// Finder-style keys for the main window: Space = Quick Look, arrows move the selection,
/// Return opens, ⌘⌫ trashes, ⌘C copies files, ⌘←/⌘→ skip songs. Text fields keep their keys.
@MainActor
enum KeyRouter {
    static func handle(_ e: NSEvent) -> Bool {
        let state = AppState.shared
        let mods = e.modifierFlags.intersection([.command, .shift, .option, .control])
        let code = Int(e.keyCode)
        let arrow: MoveDirection? = [123: .left, 124: .right, 125: .down, 126: .up][code]

        // Keys while the Quick Look panel is in front.
        if let w = e.window, w is QLPreviewPanel {
            if code == 49 && mods.isEmpty { QuickLookCoordinator.shared.close(); return true }
            if let arrow, mods.isEmpty { state.quickLookMove(arrow); return true }
            return false
        }

        guard let window = e.window, window === state.mainWindow, window.attachedSheet == nil else { return false }
        let typing = window.firstResponder is NSTextView

        if typing {
            // ↓ from the search field jumps into the results.
            if code == 125 && mods.isEmpty && state.section.isBrowser && !state.visibleItems.isEmpty
                && state.prefs.viewMode == .grid && state.section == .search {
                window.makeFirstResponder(nil)
                state.moveSelection(.right)
                return true
            }
            return false
        }

        let inTable = window.firstResponder is NSTableView

        switch (code, mods) {
        case (49, []):
            state.toggleQuickLook(); return true
        case (_, []) where arrow != nil:
            guard state.section.isBrowser || isReview(state.section) else { return false }
            if inTable || state.prefs.viewMode == .list { return false }
            state.moveSelection(arrow!); return true
        case (36, []), (76, []):
            guard !state.selection.isEmpty else { return false }
            state.openSelection(); return true
        case (51, [.command]):
            guard !state.selection.isEmpty else { return false }
            state.trashSelection(); return true
        case (8, [.command]):
            guard !state.selection.isEmpty else { return false }
            FileActions.copy(state.selectedItems)
            state.showToast("Copied \(Fmt.plural(state.selection.count, "file"))")
            return true
        case (0, [.command]):
            guard state.section.isBrowser else { return false }
            state.selectAll(); return true
        case (123, [.command]):
            guard state.player.current != nil else { return false }
            state.player.previous(); return true
        case (124, [.command]):
            guard state.player.current != nil else { return false }
            state.player.next(); return true
        case (53, []):
            if !state.selection.isEmpty { state.selection = []; return true }
            return false
        default:
            return false
        }
    }

    private static func isReview(_ s: AppSection) -> Bool {
        if case .cleanUpReview = s { return true }
        return false
    }
}
