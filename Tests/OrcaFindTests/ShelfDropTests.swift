import AppKit
import SwiftUI
import Testing
@testable import OrcaFind

/// The shelf takes drops itself: a point over Holding or a folder must map to that target, notch or not.
@MainActor
@Suite("Drop Shelf: where a drop lands", .serialized)
struct ShelfDropTests {
    func shelf(notch: CGFloat) async -> (NSWindow, ShelfHostingView<AnyView>) {
        let host = ShelfHostingView(rootView: AnyView(DropShelfView(notch: notch).environment(AppState.shared).fixedSize()))
        let w = NSWindow(contentRect: NSRect(x: -5000, y: -5000, width: 600, height: 300), styleMask: [.borderless], backing: .buffered, defer: false)
        w.contentView = host
        w.setContentSize(host.fittingSize)
        w.orderFrontRegardless()
        for _ in 0..<20 { host.layoutSubtreeIfNeeded(); try? await Task.sleep(nanoseconds: 50_000_000) }
        return (w, host)
    }

    @Test(arguments: [CGFloat(0), 32])
    func holdingAndFoldersAreFound(notch: CGFloat) async throws {
        // Like the real shelf: the previous one closes just as this one opens (it used to wipe this one's targets).
        let (old, _) = await shelf(notch: notch)
        ShelfDrop.shared.frames = [:]
        let (w, host) = await shelf(notch: notch)
        old.orderOut(nil); old.contentView = nil
        for _ in 0..<10 { try? await Task.sleep(nanoseconds: 50_000_000) }
        defer { w.orderOut(nil) }
        #expect(host.registeredDraggedTypes.contains(.fileURL))
        let holding = try #require(ShelfDrop.shared.frames[.holding])
        #expect(holding.minY > notch)  // under the notch, not hidden behind it
        // The middle of Holding, as a drag would report it: in window coordinates (bottom-left origin).
        let inHost = NSPoint(x: holding.midX, y: host.isFlipped ? holding.midY : host.bounds.height - holding.midY)
        #expect(host.target(windowPoint: host.convert(inHost, to: nil)) == .holding)
        for (t, r) in ShelfDrop.shared.frames {
            guard case .folder = t else { continue }
            let p = NSPoint(x: r.midX, y: host.isFlipped ? r.midY : host.bounds.height - r.midY)
            #expect(host.target(windowPoint: host.convert(p, to: nil)) == t)
        }
    }
}
