import AppKit
import AVFoundation
import CoreText

/// Sample files for the editor screenshots (dev only, used by `--design`): the same three files the Paper
/// editor screens show (a landscape photo, a three-page report with real text, a short video), written into a
/// scratch folder so the fake home used by the stress check never changes. Dates are pinned to 1:36 AM today.
@MainActor
enum EditorSamples {
    struct Files { var photo: URL?; var pdf: URL?; var video: URL? }

    static func make() async -> Files {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("orca-editor-samples", isDirectory: true)
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var f = Files()
        f.photo = photo(dir.appendingPathComponent("sample-photo.jpg"))
        f.pdf = pdf(dir.appendingPathComponent("sample-report.pdf"))
        f.video = await video(dir.appendingPathComponent("sample-video.mp4"))
        let stamp = Calendar.current.date(bySettingHour: 1, minute: 36, second: 0, of: Date()) ?? Date()
        for url in [f.photo, f.pdf, f.video].compactMap({ $0 }) {
            try? FileManager.default.setAttributes([.modificationDate: stamp, .creationDate: stamp], ofItemAtPath: url.path)
        }
        return f
    }

    // MARK: Photo: sky, sun, two hills, water (1600 × 1100)

    private static func photo(_ url: URL) -> URL? {
        let w = 1600, h = 1100
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        let sky = CGGradient(colorsSpace: nil, colors: [NSColor(hex: 0xC9C6B8).cgColor, NSColor(hex: 0x86A8D8).cgColor] as CFArray, locations: [0, 1])!
        ctx.drawLinearGradient(sky, start: CGPoint(x: 0, y: 300), end: CGPoint(x: 0, y: CGFloat(h)), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        ctx.setFillColor(NSColor(hex: 0xFBEBBB).cgColor)
        ctx.fillEllipse(in: CGRect(x: 1150, y: 690, width: 200, height: 200))
        ctx.setFillColor(NSColor(hex: 0x4A7050).cgColor)
        ctx.addLines(between: [CGPoint(x: 0, y: 150), CGPoint(x: 0, y: 300), CGPoint(x: 500, y: 580), CGPoint(x: 900, y: 320),
                               CGPoint(x: 1300, y: 540), CGPoint(x: 1600, y: 340), CGPoint(x: 1600, y: 150)])
        ctx.fillPath()
        ctx.setFillColor(NSColor(hex: 0x324F88).cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: 150))
        guard let img = ctx.makeImage(), let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, img, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        return CGImageDestinationFinalize(dest) ? url : nil
    }

    // MARK: PDF: three Letter pages with selectable text

    private static func pdf(_ url: URL) -> URL? {
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let ctx = CGContext(url as CFURL, mediaBox: &box, nil) else { return nil }
        let pages: [[(String, CGFloat, NSFont.Weight)]] = [
            [("Quarterly pricing review", 20, .semibold), ("Summary", 12, .semibold),
             ("We tested three pricing pages this quarter. The annual toggle placed above the plans lifted conversion, and the savings badge was read by more visitors than the old footnote.", 10, .regular),
             ("What changed", 12, .semibold),
             ("1. Annual toggle moved above the plans.\n2. Savings shown as a badge, not a footnote.\n3. Free trial length changed from fourteen to thirty days.", 10, .regular),
             ("Next steps", 12, .semibold), ("Compare with our page on Monday and send the findings to the design team.", 10, .regular)],
            [("Results by page", 20, .semibold), ("Each page ran for two weeks with the same traffic split. Numbers are visitors who started a trial.", 10, .regular)],
            [("Appendix", 20, .semibold), ("How the test was set up, and what we would change next time.", 10, .regular)],
        ]
        for page in pages {
            ctx.beginPDFPage(nil)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
            var top: CGFloat = 72
            for (text, size, weight) in page {
                let para = NSMutableParagraphStyle(); para.lineSpacing = size * 0.45
                let s = NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: size, weight: weight),
                                                                       .foregroundColor: NSColor.black, .paragraphStyle: para])
                let r = s.boundingRect(with: NSSize(width: 468, height: 600), options: [.usesLineFragmentOrigin, .usesFontLeading])
                s.draw(with: NSRect(x: 72, y: 792 - top - ceil(r.height), width: 468, height: ceil(r.height)), options: [.usesLineFragmentOrigin, .usesFontLeading])
                top += ceil(r.height) + (size > 14 ? 18 : 10)
            }
            NSGraphicsContext.restoreGraphicsState()
            ctx.endPDFPage()
        }
        ctx.closePDF()
        return url
    }

    // MARK: Video: 6.8 s of drifting purple light (1280 × 720, 30 fps)

    private static func video(_ url: URL) async -> URL? {
        let w = 1280, h = 720, fps: Int32 = 30, frames = 204
        guard let writer = try? AVAssetWriter(outputURL: url, fileType: .mp4) else { return nil }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: w, AVVideoHeightKey: h])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: w, kCVPixelBufferHeightKey as String: h])
        writer.add(input)
        // A silent soundtrack, so the sound tools (mute, transcribe, save the sound) show as they do for most videos.
        let rate = 44_100
        let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate,
                                                                          AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64_000])
        audio.expectsMediaDataInRealTime = false
        writer.add(audio)
        var asbd = AudioStreamBasicDescription(mSampleRate: Double(rate), mFormatID: kAudioFormatLinearPCM,
                                               mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
                                               mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2, mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0)
        var pcm: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(allocator: nil, asbd: &asbd, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &pcm)
        var audioDone = 0
        let audioTotal = frames * rate / Int(fps)
        /// One chunk of silence; false once the writer can't take it.
        func silence() -> Bool {
            guard let pcm else { return false }
            let n = min(4096, audioTotal - audioDone)
            var block: CMBlockBuffer?
            CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: n * 2, blockAllocator: nil, customBlockSource: nil,
                                               offsetToData: 0, dataLength: n * 2, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
            guard let block else { return false }
            CMBlockBufferFillDataBytes(with: 0, blockBuffer: block, offsetIntoDestination: 0, dataLength: n * 2)
            var sample: CMSampleBuffer?
            CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block, formatDescription: pcm, sampleCount: n,
                                                                 presentationTimeStamp: CMTime(value: CMTimeValue(audioDone), timescale: CMTimeScale(rate)),
                                                                 packetDescriptions: nil, sampleBufferOut: &sample)
            guard let sample, audio.append(sample) else { return false }
            audioDone += n
            return true
        }
        guard writer.startWriting() else { return nil }
        writer.startSession(atSourceTime: .zero)
        let colors = [NSColor(hex: 0x2A1B6E).cgColor, NSColor(hex: 0x7B4BE0).cgColor, NSColor(hex: 0xE070F0).cgColor] as CFArray
        let grad = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors, locations: [0, 0.6, 1])!
        /// One frame; false once the writer can't take it.
        func frame(_ i: Int) -> Bool {
            guard let pool = adaptor.pixelBufferPool else { return false }
            var buf: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buf)
            guard let buf else { return false }
            CVPixelBufferLockBaseAddress(buf, [])
            if let ctx = CGContext(data: CVPixelBufferGetBaseAddress(buf), width: w, height: h, bitsPerComponent: 8,
                                   bytesPerRow: CVPixelBufferGetBytesPerRow(buf), space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                   bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) {
                let t = CGFloat(i) / CGFloat(frames)
                ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: CGFloat(h)), end: CGPoint(x: CGFloat(w) * (0.8 + 0.2 * t), y: 0), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
                for k in 0..<24 {
                    let x = CGFloat((k * 211) % w) + t * 60, y = CGFloat((k * 137) % h)
                    ctx.setFillColor(NSColor.white.withAlphaComponent(0.25 + CGFloat(k % 3) * 0.2).cgColor)
                    ctx.fillEllipse(in: CGRect(x: x, y: y, width: CGFloat(4 + k % 4), height: CGFloat(4 + k % 4)))
                }
            }
            CVPixelBufferUnlockBaseAddress(buf, [])
            return adaptor.append(buf, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: fps))
        }
        // The writer interleaves sound and picture, so feed whichever is ready; never append to one that isn't.
        var next = 0
        let deadline = Date().addingTimeInterval(30)
        while (next < frames || audioDone < audioTotal) && writer.status == .writing && Date() < deadline {
            var moved = false
            if next < frames && input.isReadyForMoreMediaData { guard frame(next) else { break }; next += 1; moved = true }
            if audioDone < audioTotal && audio.isReadyForMoreMediaData { guard silence() else { break }; moved = true }
            if !moved { try? await Task.sleep(nanoseconds: 2_000_000) }
        }
        input.markAsFinished()
        audio.markAsFinished()
        await writer.finishWriting()
        return writer.status == .completed ? url : nil
    }
}
