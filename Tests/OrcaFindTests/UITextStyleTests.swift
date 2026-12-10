import Foundation
import Testing
@testable import OrcaFind

/// House style for on-screen text: no middle dots as separators, and no piece of a line starting lowercase.
/// Fmt.list joins plain facts with commas; Fmt.sentences makes each thought its own capitalised sentence.
@Suite("UI text style")
struct UITextStyleTests {
    @Test func listJoinsWithCommas() {
        #expect(Fmt.list(["2.4 MB", nil, "", "Downloads"]) == "2.4 MB, Downloads")
    }

    @Test func sentencesCapitaliseAndEnd() {
        #expect(Fmt.sentences(["applies to every screen", "dark mode uses Deep sea"]) == "Applies to every screen. Dark mode uses Deep sea.")
        #expect(Fmt.sentences(["Moved 2 files.", nil, "at 9:00"]) == "Moved 2 files. At 9:00.")
        #expect(Fmt.sentences(["3 groups", "iCloud-only files skipped"]) == "3 groups. iCloud-only files skipped.")
        #expect(Fmt.sentences(["macOS asks first"]) == "macOS asks first.")
    }

    @Test func todayStaysLowercaseMidLine() {
        #expect(Capture.shortDateInline(Date()) == "today")
        let old = Calendar.current.date(byAdding: .day, value: -20, to: Date())!
        #expect(Capture.shortDateInline(old).first?.isUppercase == false)   // "19 Nov": starts with a digit, month keeps its capital
        #expect(Capture.shortDateInline(old) == Capture.shortDate(old))
    }

    /// Scans the app's source for a middle dot inside a string literal. Comments, logs, debug tools
    /// and fake sample data are allowed; anything a person sees is not.
    @Test func noMiddleDotsInUIText() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/OrcaFind")
        let allowedFiles: Set<String> = ["DebugCLI.swift", "PDFSelfTest.swift", "CaptureSnapshots.swift", "StressSnapshots.swift",
                                         "TextExtractor.swift", "CaptureTags.swift", "Snapshot.swift"]
        var offenders: [String] = []
        let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)!
        for case let url as URL in files where url.pathExtension == "swift" && !allowedFiles.contains(url.lastPathComponent) {
            let lines = try String(contentsOf: url, encoding: .utf8).components(separatedBy: "\n")
            for (i, line) in lines.enumerated() {
                let code = line.components(separatedBy: "//").first ?? ""
                guard code.contains("·"), code.contains("\"") else { continue }
                if line.contains("CaptureLog.log") || line.contains("Self.log(") { continue }
                offenders.append("\(url.lastPathComponent):\(i + 1)")
            }
        }
        #expect(offenders.isEmpty, "Middle dot in UI text: \(offenders.joined(separator: ", "))")
    }

    /// Same scan for long dashes inside sentences. A lone "—" for a missing value is fine, and so are ranges ("1 – 100 MB").
    @Test func noLongDashesInUIText() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/OrcaFind")
        let allowedFiles: Set<String> = ["DebugCLI.swift", "PDFSelfTest.swift", "CaptureSnapshots.swift", "StressSnapshots.swift",
                                         "CaptureTags.swift", "CaptureContext.swift", "Updater.swift", "MediaSelfTest.swift"]
        var offenders: [String] = []
        let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)!
        for case let url as URL in files where url.pathExtension == "swift" && !allowedFiles.contains(url.lastPathComponent) {
            let lines = try String(contentsOf: url, encoding: .utf8).components(separatedBy: "\n")
            for (i, line) in lines.enumerated() {
                let code = line.components(separatedBy: "//").first ?? ""
                // A dash with a letter on either side of the spaces: " — word", "word — ".
                if code.range(of: #"[\p{L}”)] ?— ?[\p{L}“]"#, options: .regularExpression) != nil, code.contains("\"") {
                    offenders.append("\(url.lastPathComponent):\(i + 1)")
                }
            }
        }
        #expect(offenders.isEmpty, "Long dash in UI text: \(offenders.joined(separator: ", "))")
    }
}
