import AppKit

@MainActor
enum FileActions {
    static func open(_ items: [FileItem]) {
        for item in items { NSWorkspace.shared.open(item.url) }
    }

    /// "Open in Preview": the menu label for handing a file to the app macOS would use for it.
    static func openElsewhereLabel(_ item: FileItem) -> String {
        guard let app = NSWorkspace.shared.urlForApplication(toOpen: item.url),
              app.standardizedFileURL != Bundle.main.bundleURL.standardizedFileURL else { return "Open in Default App" }
        let name = FileManager.default.displayName(atPath: app.path)
        return "Open in \(name.hasSuffix(".app") ? String(name.dropLast(4)) : name)"
    }

    static func revealInFinder(_ items: [FileItem]) {
        guard !items.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(items.map(\.url))
    }

    /// Puts the files themselves on the clipboard (paste into Finder, Mail, Slack…).
    static func copy(_ items: [FileItem]) {
        guard !items.isEmpty else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects(items.map { $0.url as NSURL })
    }

    static func copyPath(_ items: [FileItem]) {
        guard !items.isEmpty else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(items.map(\.path).joined(separator: "\n"), forType: .string)
    }

    static func copyText(_ text: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
    }
}
