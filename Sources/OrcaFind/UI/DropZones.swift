import AppKit
import SwiftUI

/// The drop targets in one floating panel (the Drop Shelf, the menu bar icon's drop panel) and what a drop on each does.
///
/// These panels take file drops themselves, in AppKit, rather than with SwiftUI's `.onDrop`: under Liquid Glass
/// (macOS 26) `.onDrop` never hears the drag at all, so files dropped on them were silently ignored. Each panel owns
/// its own `DropZones`, so one panel closing can never wipe out another panel's targets.
@MainActor @Observable
final class DropZones {
    enum Target: Hashable { case holding, capture, folder(URL) }
    static let space = "orcafind.dropzones"

    /// What the drag is over right now (lights it up).
    var over: Target?
    /// Each target's frame in the panel's own coordinates (top-left origin), kept current by `dropArea`.
    @ObservationIgnored var frames: [Target: CGRect] = [:]
    @ObservationIgnored private let perform: @MainActor ([URL], Target) -> Void

    init(perform: @escaping @MainActor ([URL], Target) -> Void) { self.perform = perform }

    func target(at point: CGPoint) -> Target? {
        // Folders first: they grow a little when hovered and sit beside the other targets, never inside them.
        frames.first { if case .folder = $0.key { $0.value.contains(point) } else { false } }?.key
            ?? frames.first { $0.value.contains(point) }?.key
    }

    func drop(_ urls: [URL], on target: Target) {
        guard !urls.isEmpty else { return }
        perform(urls, target)
    }
}

private struct DropArea: ViewModifier {
    let target: DropZones.Target
    let zones: DropZones?
    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(DropZones.space)) } action: { zones?.frames[target] = $0 }
            .onDisappear { zones?.frames[target] = nil }
    }
}

extension View {
    /// Marks this view as a drop target in `zones` by reporting where it is. The panel's root view must set
    /// `.coordinateSpace(.named(DropZones.space))`.
    func dropArea(_ target: DropZones.Target, in zones: DropZones?) -> some View {
        modifier(DropArea(target: target, zones: zones))
    }
}

/// A panel's hosting view that takes the first click and takes file drops for its `zones`.
final class DropHostingView<V: View>: NSHostingView<V> {
    private(set) var zones: DropZones?

    convenience init(rootView: V, zones: DropZones) {
        self.init(rootView: rootView)
        self.zones = zones
        registerForDraggedTypes([.fileURL])
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func target(_ info: any NSDraggingInfo) -> DropZones.Target? { target(windowPoint: info.draggingLocation) }
    func target(windowPoint: NSPoint) -> DropZones.Target? {
        let p = convert(windowPoint, from: nil)
        return zones?.target(at: CGPoint(x: p.x, y: isFlipped ? p.y : bounds.height - p.y))
    }
    private func urls(_ info: any NSDraggingInfo) -> [URL] {
        info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }
    private func track(_ info: any NSDraggingInfo) -> NSDragOperation {
        let t = urls(info).isEmpty ? nil : target(info)
        if zones?.over != t { zones?.over = t }
        // Always "copy" to the app the drag came from, so it never removes anything itself: OrcaFind does any moving.
        return t == nil ? [] : .copy
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { track(sender) }
    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation { track(sender) }
    override func draggingExited(_ sender: (any NSDraggingInfo)?) { zones?.over = nil }
    override func draggingEnded(_ sender: any NSDraggingInfo) { zones?.over = nil }
    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        defer { zones?.over = nil }
        guard let zones, let t = target(sender) else { return false }
        let files = urls(sender)
        // After the drag has finished, so Finder isn't kept waiting while files move.
        DispatchQueue.main.async { zones.drop(files, on: t) }
        return !files.isEmpty
    }
}
