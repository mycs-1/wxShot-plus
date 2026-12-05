import AppKit
import ScreenCaptureKit
import Vision

final class ScrollCapturer {
    private struct ImageFormat {
        let bitsPerComponent: Int; let bitsPerPixel: Int; let bitmapInfo: CGBitmapInfo; let colorSpace: CGColorSpace
    }
    private struct CapturedFrame { let image: NSImage; let bitmap: BitmapData }

    var onPreviewUpdated: ((NSImage) -> Void)?
    var onScrollingTooFast: (() -> Void)?
    private var unmatchedFrames = 0
    private var lastTooFastNotice = Date.distantPast
    private let captureRect: CGRect
    private let screen: NSScreen
    private let excludedWindowNumbers: [CGWindowID]
    private let captureQueue = DispatchQueue(label: "wxshot.scroll-capture", qos: .userInitiated)
    private var frames: [CapturedFrame] = []
    private var overlaps: [Int] = []
    private var pendingFrame: CapturedFrame?
    private var shareableContent: SCShareableContent?
    private var scrollbarWidthPx = 0
    private var scrollbarDetected = false
    private var stickyHeaderPx = 0
    private var stickyHeaderDetectionDone = false
    private var stickyHeaderSamplesTaken = 0
    private var previewBitmap: BitmapData?
    private var previewHeightPixels = 0
    private var previewScale: CGFloat = 1
    private var previewPointWidth: CGFloat = 0

    init(rect: CGRect, screen: NSScreen, excludingWindowNumbers: [CGWindowID] = []) {
        self.captureRect = rect; self.screen = screen; self.excludedWindowNumbers = excludingWindowNumbers
        self.shareableContent = ScreenCapturer.prepareShareableContent()
        if let image = ScreenCapturer.capture(rect: rect, screen: screen, excludingWindowNumbers: excludedWindowNumbers,
                                              timeout: 3.0, preparedContent: shareableContent),
           let rep = image.bitmapImageRepPreservingBacking(), let bmp = BitmapData(rep: rep) {
            let first = CapturedFrame(image: image, bitmap: bmp)
            frames.append(first); initPreview(from: first)
        }
    }

    func stopAndStitch(completion: @escaping (NSImage?) -> Void) {
        captureQueue.async {
            self.captureManualFrame(); self.flushPendingFrame()
            let result: NSImage? = self.frames.isEmpty ? nil : (self.frames.count == 1 ? self.frames[0].image : self.stitchAcceptedFrames())
            DispatchQueue.main.async { completion(result) }
        }
    }

    func captureManualSynchronously() { captureQueue.sync { captureManualFrame() } }

    private func captureManualFrame() {
        guard frames.count < 100,
              let image = ScreenCapturer.capture(rect: captureRect, screen: screen, excludingWindowNumbers: excludedWindowNumbers,
                                                 timeout: 0.6, preparedContent: shareableContent),
              let rep = image.bitmapImageRepPreservingBacking(), let bmp = BitmapData(rep: rep) else { return }
        let cand = CapturedFrame(image: image, bitmap: bmp)
        if let seen = pendingFrame ?? frames.last, imagesNearlyIdentical(seen.bitmap, cand.bitmap) { return }
        placeManualFrame(cand, allowRetry: true)
    }

    private func placeManualFrame(_ cand: CapturedFrame, allowRetry: Bool) {
        guard let base = frames.last else { frames.append(cand); initPreview(from: cand); return }
        let h = cand.bitmap.height
        if let ov = verifiedOverlap(previous: base.bitmap, current: cand.bitmap) {
            let newRows = h - ov
            guard newRows >= max(8, h / 200) else { return }
            unmatchedFrames = 0
            if newRows * 100 >= h * 35 { commit(cand, overlap: ov); pendingFrame = nil }
            else { pendingFrame = cand }
            return
        }
        unmatchedFrames += 1
        if unmatchedFrames >= 4, Date().timeIntervalSince(lastTooFastNotice) > 4 {
            lastTooFastNotice = Date(); unmatchedFrames = 0
            DispatchQueue.main.async { [weak self] in self?.onScrollingTooFast?() }
        }
        guard allowRetry, pendingFrame != nil else { return }
        flushPendingFrame(); placeManualFrame(cand, allowRetry: false)
    }

    private func flushPendingFrame() {
        guard let pending = pendingFrame, let base = frames.last else { pendingFrame = nil; return }
        pendingFrame = nil
        if let ov = verifiedOverlap(previous: base.bitmap, current: pending.bitmap),
           pending.bitmap.height - ov >= max(8, pending.bitmap.height / 200) {
            commit(pending, overlap: ov)
        }
    }

    private func commit(_ frame: CapturedFrame, overlap: Int) {
        frames.append(frame); overlaps.append(overlap); appendToPreview(frame.bitmap, overlapPixels: overlap)
    }

    private func verifiedOverlap(previous: BitmapData, current: BitmapData) -> Int? {
        guard previous.width == current.width, previous.height == current.height else { return nil }
        let h = current.height, ov = findOverlap(previous: previous, current: current)
        guard ov < h, ov >= h / 8 else { return nil }
        let w = current.width - scrollbarWidthPx, top = min(stickyHeaderPx, ov / 2)
        guard w > 16, ov - top > 8 else { return ov }
        let cs = max(1, w / 48), rs = max(1, (ov - top) / 40)
        var matched = 0, total = 0, row = top
        while row < ov {
            let pr = previous.height - ov + row
            var col = 2
            while col < w - 2 {
                total += 1
                if pixelDiff(previous.pixel(x: col, y: pr), current.pixel(x: col, y: row)) <= 24 { matched += 1 }
                col += cs
            }
            row += rs
        }
        return (total == 0 || matched * 100 >= total * 70) ? ov : nil
    }

    private func initPreview(from frame: CapturedFrame) {
        previewScale = CGFloat(frame.bitmap.height) / max(frame.image.size.height, 1)
        previewPointWidth = frame.image.size.width
        guard let out = makeOutputBitmap(from: frame.bitmap, totalHeightPixels: frame.bitmap.height * 10) else { return }
        copyRows(from: frame.bitmap, srcRow: 0, count: frame.bitmap.height, to: out, dstRow: 0)
        previewBitmap = out; previewHeightPixels = frame.bitmap.height; emitPreviewImage()
    }

    private func appendToPreview(_ bmp: BitmapData, overlapPixels: Int) {
        guard var pb = previewBitmap else { return }
        let newRows = bmp.height - overlapPixels
        guard newRows > 0 else { return }
        let needed = previewHeightPixels + newRows
        if needed > pb.height {
            guard let grown = makeOutputBitmap(from: bmp, totalHeightPixels: needed + bmp.height * 5) else { return }
            copyRows(from: pb, srcRow: 0, count: previewHeightPixels, to: grown, dstRow: 0)
            previewBitmap = grown; pb = grown
        }
        copyRows(from: bmp, srcRow: overlapPixels, count: newRows, to: pb, dstRow: previewHeightPixels)
        previewHeightPixels += newRows; emitPreviewImage()
    }

    private func emitPreviewImage() {
        guard let pb = previewBitmap, previewHeightPixels > 0,
              let img = pb.makeImage(pointSize: NSSize(width: previewPointWidth, height: CGFloat(previewHeightPixels) / previewScale),
                                     pixelHeight: previewHeightPixels) else { return }
        DispatchQueue.main.async { [weak self] in self?.onPreviewUpdated?(img) }
    }

    private func stitchAcceptedFrames() -> NSImage? {
        guard let first = frames.first else { return nil }
        let bh = first.bitmap.height, scale = CGFloat(bh) / max(first.image.size.height, 1)
        let totalH = overlaps.reduce(bh) { $0 + (bh - $1) }
        guard let stitched = makeOutputBitmap(from: first.bitmap, totalHeightPixels: totalH) else { return first.image }
        var dstRow = 0
        for i in frames.indices {
            let srcStart = i == 0 ? 0 : overlaps[i - 1], rows = bh - srcStart
            copyRows(from: frames[i].bitmap, srcRow: srcStart, count: rows, to: stitched, dstRow: dstRow)
            dstRow += rows
        }
        return stitched.makeImage(pointSize: NSSize(width: first.image.size.width, height: CGFloat(totalH) / scale), pixelHeight: totalH)
    }

    private func findOverlap(previous: BitmapData, current: BitmapData) -> Int {
        let h = min(previous.height, current.height)
        guard h > 0 else { return 0 }
        if !scrollbarDetected { detectScrollbar(current: current, previous: previous) }
        guard let pCG = previous.makeCGImage(pixelHeight: previous.height),
              let cCG = current.makeCGImage(pixelHeight: current.height) else { return h }
        let cw = min(cCG.width, pCG.width), ch = min(cCG.height, pCG.height)
        let cropW = max(0, cw - scrollbarWidthPx), cropY = stickyHeaderDetectionDone ? min(stickyHeaderPx, ch / 5) : 0
        let cropH = ch - cropY
        let vPrev: CGImage, vCur: CGImage
        if cropW >= 50, cropH >= 50, scrollbarWidthPx > 0 || cropY > 0 {
            let r = CGRect(x: 0, y: cropY, width: cropW, height: cropH)
            vPrev = pCG.cropping(to: r) ?? pCG; vCur = cCG.cropping(to: r) ?? cCG
        } else { vPrev = pCG; vCur = cCG }
        let req = VNTranslationalImageRegistrationRequest(targetedCGImage: vPrev)
        guard (try? VNImageRequestHandler(cgImage: vCur, options: [:]).perform([req])) != nil,
              let obs = req.results?.first as? VNImageTranslationAlignmentObservation else { return h }
        let shift = Int(obs.alignmentTransform.ty.rounded())
        if shift > 5 && !stickyHeaderDetectionDone { detectStickyHeader(current: current, previous: previous) }
        guard shift > 0 else { return h }
        return max(0, min(h, h - shift))
    }

    private func detectScrollbar(current: BitmapData, previous: BitmapData) {
        defer { scrollbarDetected = true }
        let w = min(current.width, previous.width), h = min(current.height, previous.height)
        guard w > 80, h > 40 else { return }
        let s0 = h / 5, s1 = (h * 4) / 5, step = max(1, (s1 - s0) / 30)
        var detected = 0, quiet = false
        for off in 0..<min(50, w / 8) {
            let col = w - 1 - off; var diff = 0, n = 0, row = s0
            while row < s1 { diff += pixelDiff(current.pixel(x: col, y: row), previous.pixel(x: col, y: row)); n += 1; row += step }
            if n > 0, diff / n > 8 { detected = off + 1 }
            else if detected > 0 { quiet = true; break }
        }
        if quiet && detected >= 3 && detected <= 40 { scrollbarWidthPx = detected + 4 }
    }

    private func detectStickyHeader(current: BitmapData, previous: BitmapData) {
        let w = min(current.width, previous.width), h = min(current.height, previous.height)
        guard w > 80, h > 40 else { stickyHeaderDetectionDone = true; return }
        let sw = max(40, w - scrollbarWidthPx), c0 = w / 10, c1 = min(sw - 1, (sw * 9) / 10), cs = max(1, (c1 - c0) / 20)
        var firstMoving = -1
        for row in 0..<h {
            var diff = 0, n = 0, col = c0
            while col <= c1 { diff += pixelDiff(current.pixel(x: col, y: row), previous.pixel(x: col, y: row)); n += 1; col += cs }
            if n > 0, diff / n > 8 { firstMoving = row; break }
        }
        guard firstMoving >= 0 else { return }
        stickyHeaderSamplesTaken += 1
        if firstMoving < 10 || firstMoving > (h * 6) / 10 { stickyHeaderPx = 0; stickyHeaderDetectionDone = true; return }
        if stickyHeaderSamplesTaken == 1 { stickyHeaderPx = firstMoving }
        else if abs(firstMoving - stickyHeaderPx) <= 5 { stickyHeaderPx = min(stickyHeaderPx, firstMoving) }
        else { stickyHeaderPx = 0; stickyHeaderDetectionDone = true; return }
        if stickyHeaderSamplesTaken >= 2 { stickyHeaderDetectionDone = true }
    }

    private func imagesNearlyIdentical(_ a: BitmapData, _ b: BitmapData) -> Bool {
        guard a.width == b.width, a.height == b.height else { return false }
        let nc = min(32, max(16, a.width / 20)), nr = min(32, max(16, a.height / 20))
        let inset = min(max(4, a.width / 12), max(4, a.width / 4))
        let c0 = min(a.width - 1, inset), span = max(1, max(c0, a.width - inset - 1) - c0 + 1)
        var diff = 0, n = 0
        for ri in 0..<nr {
            let row = min(a.height - 1, a.height * (ri * 2 + 1) / max(1, nr * 2))
            for ci in 0..<nc {
                let col = c0 + min(span - 1, span * (ci * 2 + 1) / max(1, nc * 2))
                diff += pixelDiff(a.pixel(x: col, y: row), b.pixel(x: col, y: row)); n += 1
            }
        }
        return n > 0 && diff / n < 3
    }

    private func pixelDiff(_ a: (UInt8, UInt8, UInt8), _ b: (UInt8, UInt8, UInt8)) -> Int {
        abs(Int(a.0) - Int(b.0)) + abs(Int(a.1) - Int(b.1)) + abs(Int(a.2) - Int(b.2))
    }

    private func makeOutputBitmap(from s: BitmapData, totalHeightPixels: Int) -> BitmapData? {
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: s.width, pixelsHigh: totalHeightPixels,
                                         bitsPerSample: s.rep.bitsPerSample, samplesPerPixel: s.rep.samplesPerPixel,
                                         hasAlpha: s.rep.hasAlpha, isPlanar: false, colorSpaceName: s.rep.colorSpaceName,
                                         bitmapFormat: s.rep.bitmapFormat, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        return BitmapData(rep: rep, format: s.imageFormat)
    }

    private func copyRows(from src: BitmapData, srcRow: Int, count: Int, to dst: BitmapData, dstRow: Int) {
        guard count > 0 else { return }
        let bpr = min(src.width * src.bytesPerPixel, min(src.bytesPerRow, dst.bytesPerRow))
        for i in 0..<count {
            memcpy(dst.data.advanced(by: (dstRow + i) * dst.bytesPerRow),
                   src.data.advanced(by: (srcRow + i) * src.bytesPerRow), bpr)
        }
    }

    private final class BitmapData {
        let rep: NSBitmapImageRep; let data: UnsafeMutablePointer<UInt8>
        let bytesPerRow, width, height, bytesPerPixel: Int; let imageFormat: ImageFormat

        init?(rep: NSBitmapImageRep, format: ImageFormat? = nil) {
            guard let data = rep.bitmapData else { return nil }
            let fmt: ImageFormat
            if let format { fmt = format }
            else if let cg = rep.cgImage, let cs = cg.colorSpace {
                fmt = ImageFormat(bitsPerComponent: cg.bitsPerComponent, bitsPerPixel: cg.bitsPerPixel, bitmapInfo: cg.bitmapInfo, colorSpace: cs)
            } else { return nil }
            self.rep = rep; self.data = data; self.bytesPerRow = rep.bytesPerRow
            self.width = rep.pixelsWide; self.height = rep.pixelsHigh
            self.imageFormat = fmt; self.bytesPerPixel = max(1, rep.bitsPerPixel / 8)
        }

        func pixel(x: Int, y: Int) -> (UInt8, UInt8, UInt8) {
            guard x >= 0, x < width, y >= 0, y < height else { return (0, 0, 0) }
            let o = y * bytesPerRow + x * bytesPerPixel
            return (data[o], data[o + 1], data[o + 2])
        }

        func makeImage(pointSize: NSSize, pixelHeight: Int) -> NSImage? {
            makeCGImage(pixelHeight: pixelHeight).map { NSImage(cgImage: $0, size: pointSize) }
        }

        func makeCGImage(pixelHeight: Int) -> CGImage? {
            guard pixelHeight > 0, pixelHeight <= height else { return nil }
            let imgData = Data(buffer: UnsafeBufferPointer(start: data, count: pixelHeight * bytesPerRow))
            guard let provider = CGDataProvider(data: imgData as CFData) else { return nil }
            return CGImage(width: width, height: pixelHeight, bitsPerComponent: imageFormat.bitsPerComponent,
                           bitsPerPixel: imageFormat.bitsPerPixel, bytesPerRow: bytesPerRow, space: imageFormat.colorSpace,
                           bitmapInfo: imageFormat.bitmapInfo, provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        }
    }
}
