import AppKit
import SwiftUI
import Testing
@testable import OrcaFind

/// The Drop Shelf and the menu bar drop panel take drops themselves: a point over each target must map to that
/// target, notch or not.
@MainActor
@Suite("Drop Shelf and menu bar drop panel: where a drop lands", .serialized)
struct ShelfDropTests {
    func window<V: View>(_ view: V, zones: DropZones) async -> (NSWindow, DropHostingView<AnyView>) {
        let host = DropHostingView(rootView: AnyView(view.environment(AppState.shared).fixedSize().coordinateSpace(.named(DropZones.space))), zones: zones)
        let w = NSWindow(contentRect: NSRect(x: -5000, y: -5000, width: 600, height: 300), styleMask: [.borderless], backing: .buffered, defer: false)
        w.contentView = host
        w.setContentSize(host.fittingSize)
        w.orderFrontRegardless()
        for _ in 0..<20 { host.layoutSubtreeIfNeeded(); try? await Task.sleep(nanoseconds: 50_000_000) }
        return (w, host)
    }

    func shelf(notch: CGFloat) async -> (NSWindow, DropHostingView<AnyView>, DropZones) {
        let zones = DropZones { _, _ in }
        let (w, host) = await window(DropShelfView(notch: notch, drops: zones), zones: zones)
        return (w, host, zones)
    }

    /// The middle of each target, as a drag would report it (window coordinates, bottom-left origin), finds that target.
    func expectEachTargetFound(_ zones: DropZones, in host: DropHostingView<AnyView>) {
        #expect(host.registeredDraggedTypes.contains(.fileURL))
        for (t, r) in zones.frames {
            let p = NSPoint(x: r.midX, y: host.isFlipped ? r.midY : host.bounds.height - r.midY)
            #expect(host.target(windowPoint: host.convert(p, to: nil)) == t)
        }
    }

    @Test(arguments: [CGFloat(0), 32])
    func shelfFindsHoldingAndFolders(notch: CGFloat) async throws {
        // Like the real shelf: the previous one closes just as this one opens (it used to wipe this one's targets).
        let (old, _, _) = await shelf(notch: notch)
        let (w, host, zones) = await shelf(notch: notch)
        old.orderOut(nil); old.contentView = nil
        for _ in 0..<10 { try? await Task.sleep(nanoseconds: 50_000_000) }
        defer { w.orderOut(nil) }
        let holding = try #require(zones.frames[.holding])
        #expect(holding.minY > notch)  // under the notch, not hidden behind it
        expectEachTargetFound(zones, in: host)
    }

    @Test func menuDropPanelFindsCaptureAndFolders() async throws {
        let zones = DropZones { _, _ in }
        let (w, host) = await window(MenuDropPanel(drops: zones), zones: zones)
        defer { w.orderOut(nil) }
        if AppState.shared.prefs.capturesEnabled { #expect(zones.frames[.capture] != nil) }
        #expect(zones.frames.keys.contains { if case .folder = $0 { true } else { false } })
        expectEachTargetFound(zones, in: host)
    }
}
