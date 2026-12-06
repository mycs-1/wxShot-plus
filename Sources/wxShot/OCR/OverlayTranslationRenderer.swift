import AppKit
import CoreGraphics
import CoreText

struct OverlayRGBA: Equatable, Sendable {
    let r: CGFloat
    let g: CGFloat
    let b: CGFloat
    let a: CGFloat

    init(r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat = 1.0) {
        self.r = min(1, max(0, r.isFinite ? r : 0))
        self.g = min(1, max(0, g.isFinite ? g : 0))
        self.b = min(1, max(0, b.isFinite ? b : 0))
        self.a = min(1, max(0, a.isFinite ? a : 1))
    }

    var cgColor: CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: a) }
    var nsColor: NSColor { NSColor(srgbRed: r, green: g, blue: b, alpha: a) }

    var relativeLuminance: CGFloat {
        @inline(__always) func lin(_ c: CGFloat) -> CGFloat {
            c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b)
    }

    func contrastRatio(with other: OverlayRGBA) -> CGFloat {
        let l1 = max(relativeLuminance, other.relativeLuminance)
        let l2 = min(relativeLuminance, other.relativeLuminance)
        return (l1 + 0.05) / (l2 + 0.05)
    }

    func colorDistance(to other: OverlayRGBA) -> CGFloat {
        let dr = r - other.r, dg = g - other.g, db = b - other.b
        return sqrt(dr * dr + dg * dg + db * db)
    }
}

struct MeasuredInkMetrics: Equatable, Sendable {
    let inkHeightNorm: CGFloat
    let inkMidYNorm: CGFloat
    let estimatedFontSizeNorm: CGFloat
}

struct TranslatedOverlayItem: Equatable, Sendable {
    let originalText: String
    let translatedText: String
    let boundingBox: CGRect
    let lineCount: Int
    let averageLineHeight: CGFloat
    let estimatedFontSizeNorm: CGFloat
    let opticalMidYNorm: CGFloat
    let safeMaxX: CGFloat
    let safeMinY: CGFloat
    let backgroundColor: OverlayRGBA
    let foregroundColor: OverlayRGBA

    init(
        originalText: String,
        translatedText: String,
        boundingBox: CGRect,
        lineCount: Int,
        averageLineHeight: CGFloat,
        estimatedFontSizeNorm: CGFloat? = nil,
        opticalMidYNorm: CGFloat? = nil,
        safeMaxX: CGFloat,
        safeMinY: CGFloat,
        backgroundColor: OverlayRGBA,
        foregroundColor: OverlayRGBA
    ) {
        self.originalText = originalText
        self.translatedText = translatedText
        self.boundingBox = boundingBox
        self.lineCount = lineCount
        self.averageLineHeight = averageLineHeight
        self.estimatedFontSizeNorm = estimatedFontSizeNorm ?? (averageLineHeight * 0.58)
        self.opticalMidYNorm = opticalMidYNorm ?? boundingBox.midY
        self.safeMaxX = safeMaxX
        self.safeMinY = safeMinY
        self.backgroundColor = backgroundColor
        self.foregroundColor = foregroundColor
    }
}

/// True zero-copy top-down 32bpp pixel buffer backed directly by CFDataGetBytePtr.
/// Falls back to sRGB CGContext rasterization only for non-32bpp exotic pixel formats.
struct OverlayPixelBuffer: Sendable {
    private final class Backing: @unchecked Sendable {
        let cfData: CFData?
        let fallback: Data?
        let bitmapRep: NSBitmapImageRep?
        let ptr: UnsafePointer<UInt8>
        let count: Int

        init?(cfData: CFData, requiredBytes: Int) {
            let len = CFDataGetLength(cfData)
            guard len >= requiredBytes, let p = CFDataGetBytePtr(cfData) else { return nil }
            self.cfData = cfData; self.fallback = nil; self.bitmapRep = nil; self.ptr = p; self.count = len
        }
        init?(data: Data) {
            guard !data.isEmpty else { return nil }
            let cf = data as CFData
            guard let p = CFDataGetBytePtr(cf) else { return nil }
            self.cfData = cf; self.fallback = data; self.bitmapRep = nil; self.ptr = p; self.count = data.count
        }
        init?(rep: NSBitmapImageRep) {
            guard let p = rep.bitmapData else { return nil }
            self.cfData = nil; self.fallback = nil; self.bitmapRep = rep
            self.ptr = UnsafePointer(p); self.count = rep.bytesPerRow * rep.pixelsHigh
        }
    }

    let width: Int
    let height: Int
    let bytesPerRow: Int
    let isBGRA: Bool
    let isPremultiplied: Bool
    let usedZeroCopyFastPath: Bool
    private let backing: Backing

    /// Compatibility accessor for tests inspecting raw RGBA bytes.
    var bytes: [UInt8] {
        var out = [UInt8](repeating: 0, count: width * height * 4)
        let src = backing.ptr
        if !isBGRA && bytesPerRow == width * 4 {
            out.withUnsafeMutableBytes { dst in
                if let base = dst.baseAddress { memcpy(base, src, width * height * 4) }
            }
            return out
        }
        for y in 0..<height {
            let rowOff = y * bytesPerRow, dstRow = y * width * 4
            for x in 0..<width {
                let s = rowOff + x * 4, d = dstRow + x * 4
                if isBGRA {
                    out[d] = src[s + 2]; out[d + 1] = src[s + 1]; out[d + 2] = src[s]; out[d + 3] = src[s + 3]
                } else {
                    out[d] = src[s]; out[d + 1] = src[s + 1]; out[d + 2] = src[s + 2]; out[d + 3] = src[s + 3]
                }
            }
        }
        return out
    }

    private init(width: Int, height: Int, bytesPerRow: Int, isBGRA: Bool, isPremultiplied: Bool, usedZeroCopyFastPath: Bool, backing: Backing) {
        self.width = width; self.height = height; self.bytesPerRow = bytesPerRow
        self.isBGRA = isBGRA; self.isPremultiplied = isPremultiplied
        self.usedZeroCopyFastPath = usedZeroCopyFastPath; self.backing = backing
    }

    /// True zero-copy initializer directly borrowing NSBitmapImageRep.bitmapData when available
    /// (0 bytes copied vs 14.7 MB CGContext.draw), falling back to CGImage path otherwise.
    init?(nsImage: NSImage) {
        if let rep = nsImage.representations.compactMap({ $0 as? NSBitmapImageRep }).first,
           rep.bitsPerSample == 8, rep.bitsPerPixel == 32, !rep.isPlanar,
           rep.pixelsWide > 0, rep.pixelsHigh > 0, rep.bytesPerRow >= rep.pixelsWide * 4,
           !rep.bitmapFormat.contains(.alphaFirst),
           let backing = Backing(rep: rep) {
            self.init(width: rep.pixelsWide, height: rep.pixelsHigh, bytesPerRow: rep.bytesPerRow,
                      isBGRA: false, isPremultiplied: !rep.bitmapFormat.contains(.alphaNonpremultiplied),
                      usedZeroCopyFastPath: true, backing: backing)
            return
        }
        guard let cg = nsImage.cgImagePreservingBacking() ?? nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        self.init(cgImage: cg)
    }

    init?(cgImage: CGImage) {
        let w = cgImage.width, h = cgImage.height
        guard w > 0, h > 0 else { return nil }

        let bpc = cgImage.bitsPerComponent, bpp = cgImage.bitsPerPixel, bpr = cgImage.bytesPerRow
        let alpha = cgImage.alphaInfo
        let order = cgImage.bitmapInfo.intersection(.byteOrderMask)
        let isLittle32 = order == .byteOrder32Little
        let isDefaultOrBig32 = order == [] || order == .byteOrder32Big
        let isRGBA = isDefaultOrBig32 && (alpha == .premultipliedLast || alpha == .last || alpha == .noneSkipLast)
        let isBGRA32 = isLittle32 && (alpha == .premultipliedFirst || alpha == .first || alpha == .noneSkipFirst)

        if bpc == 8, bpp == 32, bpr >= w * 4, (isRGBA || isBGRA32),
           let cfData = cgImage.dataProvider?.data,
           let fastBacking = Backing(cfData: cfData, requiredBytes: bpr * (h - 1) + w * 4) {
            self.width = w; self.height = h; self.bytesPerRow = bpr
            self.isBGRA = isBGRA32
            self.isPremultiplied = (alpha == .premultipliedFirst || alpha == .premultipliedLast)
            self.usedZeroCopyFastPath = true
            self.backing = fastBacking
            return
        }

        var raw = Data(count: w * h * 4)
        let ok: Bool = raw.withUnsafeMutableBytes { buf in
            guard let ptr = buf.baseAddress, let cs = CGColorSpace(name: CGColorSpace.sRGB),
                  let ctx = CGContext(data: ptr, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: w * 4, space: cs,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok, let fb = Backing(data: raw) else { return nil }
        self.width = w; self.height = h; self.bytesPerRow = w * 4
        self.isBGRA = false; self.isPremultiplied = true; self.usedZeroCopyFastPath = false
        self.backing = fb
    }

    @inline(__always)
    private static func readRGB(
        _ ptr: UnsafePointer<UInt8>,
        offset: Int,
        isBGRA: Bool,
        isPremultiplied: Bool
    ) -> (r: Int, g: Int, b: Int) {
        var r = Int(isBGRA ? ptr[offset + 2] : ptr[offset])
        var g = Int(ptr[offset + 1])
        var b = Int(isBGRA ? ptr[offset] : ptr[offset + 2])
        if isPremultiplied {
            let a = Int(ptr[offset + 3])
            if a > 2 && a < 255 {
                r = min(255, r * 255 / a)
                g = min(255, g * 255 / a)
                b = min(255, b * 255 / a)
            }
        }
        return (r, g, b)
    }

    /// Reads an sRGB pixel using top-left memory coordinates (row 0 = top of image).
    func pixel(x: Int, yTop: Int) -> OverlayRGBA {
        let cx = min(max(0, x), width - 1)
        let cy = min(max(0, yTop), height - 1)
        let rgb = Self.readRGB(backing.ptr, offset: cy * bytesPerRow + cx * 4, isBGRA: isBGRA, isPremultiplied: isPremultiplied)
        return OverlayRGBA(r: CGFloat(rgb.r) / 255, g: CGFloat(rgb.g) / 255, b: CGFloat(rgb.b) / 255)
    }

    /// Sanitizes any normalized Vision rect (guarding against NaN/Inf/out-of-range) into [0, 1]^2.
    static func sanitizeNormalized(_ box: CGRect) -> CGRect {
        @inline(__always) func clamp01(_ v: CGFloat) -> CGFloat { v.isFinite ? min(1, max(0, v)) : 0 }
        let x0 = clamp01(box.minX), x1 = clamp01(box.maxX)
        let y0 = clamp01(box.minY), y1 = clamp01(box.maxY)
        return CGRect(x: min(x0, x1), y: min(y0, y1), width: abs(x1 - x0), height: abs(y1 - y0))
    }

    /// Converts Vision bottom-left normalized rect to guaranteed in-bounds top-left pixel rect:
    /// Invariant I2: 0 <= x0 < x1 <= width and 0 <= y0 < y1 <= height for all finite/NaN inputs.
    func pixelRect(forNormalized rawBox: CGRect) -> (x0: Int, y0: Int, x1: Int, y1: Int) {
        let box = Self.sanitizeNormalized(rawBox)
        let x0 = min(max(0, Int(floor(box.minX * CGFloat(width)))), width - 1)
        let x1 = min(max(x0 + 1, Int(ceil(box.maxX * CGFloat(width)))), width)
        let y0 = min(max(0, Int(floor((1.0 - box.maxY) * CGFloat(height)))), height - 1)
        let y1 = min(max(y0 + 1, Int(ceil((1.0 - box.minY) * CGFloat(height)))), height)
        return (x0, y0, x1, y1)
    }

    /// Fast zero-heap-allocation integer perimeter-ring median background + top-contrast foreground ink sampling.
    func sampleColors(forNormalized box: CGRect) -> (background: OverlayRGBA, foreground: OverlayRGBA) {
        let rect = pixelRect(forNormalized: box)
        let boxW = max(1, rect.x1 - rect.x0), boxH = max(1, rect.y1 - rect.y0)
        // Keep perimeter ring tight (1px on <=23px pill badges, 2px on larger text) so small pill buttons sample their own fill instead of the outer card.
        let pad = max(1, min(2, boxH / 12))
        let stepX = max(1, boxW / 64), stepY = max(1, boxH / 20)
        let topY = max(0, rect.y0 - pad), bottomY = min(height - 1, rect.y1 - 1 + pad)
        let leftX = max(0, rect.x0 - pad), rightX = min(width - 1, rect.x1 - 1 + pad)
        let ptr = backing.ptr

        return withUnsafeTemporaryAllocation(of: Int32.self, capacity: 768) { hist in
            hist.initialize(repeating: 0)
            var ringCount = 0

            @inline(__always) func addRing(_ x: Int, _ y: Int) {
                let c = Self.readRGB(ptr, offset: y * bytesPerRow + x * 4, isBGRA: isBGRA, isPremultiplied: isPremultiplied)
                hist[c.r] += 1; hist[256 + c.g] += 1; hist[512 + c.b] += 1; ringCount += 1
            }

            var x = rect.x0
            while x < rect.x1 { addRing(x, topY); addRing(x, bottomY); x += stepX }
            var y = rect.y0
            while y < rect.y1 { addRing(leftX, y); addRing(rightX, y); y += stepY }

            let bgR = Self.histogramMedian(hist, base: 0, total: ringCount)
            let bgG = Self.histogramMedian(hist, base: 256, total: ringCount)
            let bgB = Self.histogramMedian(hist, base: 512, total: ringCount)
            let background = OverlayRGBA(r: CGFloat(bgR) / 255, g: CGFloat(bgG) / 255, b: CGFloat(bgB) / 255)

            var maxDistSq = 0
            y = rect.y0
            while y < rect.y1 {
                let rowOff = y * bytesPerRow
                var ix = rect.x0
                while ix < rect.x1 {
                    let c = Self.readRGB(ptr, offset: rowOff + ix * 4, isBGRA: isBGRA, isPremultiplied: isPremultiplied)
                    let dr = c.r - bgR, dg = c.g - bgG, db = c.b - bgB
                    let dSq = dr * dr + dg * dg + db * db
                    if dSq > maxDistSq { maxDistSq = dSq }
                    ix += stepX
                }
                y += stepY
            }

            var candidateInk: OverlayRGBA? = nil
            if maxDistSq >= 1275 {
                // Sample stroke core (>= 0.80 * maxDist) so anti-aliased gray edges never dilute dark ink.
                let cutoffSq = Int(Double(maxDistSq) * 0.64)
                hist.initialize(repeating: 0)
                var inkCount = 0
                y = rect.y0
                while y < rect.y1 {
                    let rowOff = y * bytesPerRow
                    var ix = rect.x0
                    while ix < rect.x1 {
                        let c = Self.readRGB(ptr, offset: rowOff + ix * 4, isBGRA: isBGRA, isPremultiplied: isPremultiplied)
                        let dr = c.r - bgR, dg = c.g - bgG, db = c.b - bgB
                        if dr * dr + dg * dg + db * db >= cutoffSq {
                            hist[c.r] += 1; hist[256 + c.g] += 1; hist[512 + c.b] += 1; inkCount += 1
                        }
                        ix += stepX
                    }
                    y += stepY
                }
                if inkCount > 0 {
                    candidateInk = OverlayRGBA(
                        r: CGFloat(Self.histogramMedian(hist, base: 0, total: inkCount)) / 255,
                        g: CGFloat(Self.histogramMedian(hist, base: 256, total: inkCount)) / 255,
                        b: CGFloat(Self.histogramMedian(hist, base: 512, total: inkCount)) / 255
                    )
                }
            }
            return (background, Self.resolveReadableForeground(candidate: candidateInk, background: background))
        }
    }

    @inline(__always)
    private static func histogramMedian(_ hist: UnsafeMutableBufferPointer<Int32>, base: Int, total: Int) -> Int {
        guard total > 0 else { return 255 }
        let target = Int32(total / 2)
        var acc: Int32 = 0
        for v in 0..<256 {
            acc += hist[base + v]
            if acc > target { return v }
        }
        return 255
    }

    struct HorizontalInkRun: Equatable {
        let x0Px: Int
        let x1Px: Int // inclusive
        var widthPx: Int { x1Px - x0Px + 1 }
    }

    /// Scale-invariant horizontal ink-run projection inside `rawBox`: merges columns separated by `< max(4, pxH / 4)`
    /// (so intra-word letters & tight spaces stay unified) while cleanly isolating separated UI icons and sibling controls.
    func horizontalInkRuns(forNormalized rawBox: CGRect, background: OverlayRGBA) -> (runs: [HorizontalInkRun], pxH: Int) {
        let box = Self.sanitizeNormalized(rawBox)
        let rect = pixelRect(forNormalized: box)
        let pxH = max(1, rect.y1 - rect.y0)
        guard rect.x1 > rect.x0 else { return ([], pxH) }
        let bgR = Int((background.r * 255).rounded())
        let bgG = Int((background.g * 255).rounded())
        let bgB = Int((background.b * 255).rounded())
        let ptr = backing.ptr
        let threshSq = 1200
        let mergeGapPx = max(4, pxH / 4)

        var runs: [HorizontalInkRun] = []
        var curStart = -1
        var lastInk = -1
        var emptyStreak = 0
        for x in rect.x0..<rect.x1 {
            var hasInk = false
            for y in rect.y0..<rect.y1 {
                let c = Self.readRGB(ptr, offset: y * bytesPerRow + x * 4, isBGRA: isBGRA, isPremultiplied: isPremultiplied)
                let dr = c.r - bgR, dg = c.g - bgG, db = c.b - bgB
                if dr * dr + dg * dg + db * db >= threshSq { hasInk = true; break }
            }
            if hasInk {
                if curStart < 0 { curStart = x }
                lastInk = x
                emptyStreak = 0
            } else if curStart >= 0 {
                emptyStreak += 1
                if emptyStreak >= mergeGapPx {
                    runs.append(HorizontalInkRun(x0Px: curStart, x1Px: lastInk))
                    curStart = -1; lastInk = -1; emptyStreak = 0
                }
            }
        }
        if curStart >= 0 && lastInk >= curStart {
            runs.append(HorizontalInkRun(x0Px: curStart, x1Px: lastInk))
        }
        return (runs, pxH)
    }

    /// Returns true if the horizontal pixel span `[x0Norm, x1Norm]` inside `[yMinNorm, yMaxNorm]`
    /// contains a pure background gap wide enough to separate independent UI controls (`>= max(10, pxH * 0.90)`).
    func hasWideControlGap(
        x0Norm: CGFloat, x1Norm: CGFloat, yMinNorm: CGFloat, yMaxNorm: CGFloat, background: OverlayRGBA
    ) -> Bool {
        guard x1Norm > x0Norm, yMaxNorm > yMinNorm else { return false }
        let spanBox = Self.sanitizeNormalized(CGRect(x: x0Norm, y: yMinNorm, width: x1Norm - x0Norm, height: yMaxNorm - yMinNorm))
        let rect = pixelRect(forNormalized: spanBox)
        let pxH = max(1, rect.y1 - rect.y0)
        let minGapPx = max(10, Int((CGFloat(pxH) * 0.90).rounded()))
        guard rect.x1 - rect.x0 >= minGapPx else { return false }
        let bgR = Int((background.r * 255).rounded())
        let bgG = Int((background.g * 255).rounded())
        let bgB = Int((background.b * 255).rounded())
        let ptr = backing.ptr
        let threshSq = 1200

        var emptyStreak = 0
        for x in rect.x0..<rect.x1 {
            var hasInk = false
            for y in rect.y0..<rect.y1 {
                let c = Self.readRGB(ptr, offset: y * bytesPerRow + x * 4, isBGRA: isBGRA, isPremultiplied: isPremultiplied)
                let dr = c.r - bgR, dg = c.g - bgG, db = c.b - bgB
                if dr * dr + dg * dg + db * db >= threshSq { hasInk = true; break }
            }
            if hasInk { emptyStreak = 0 }
            else {
                emptyStreak += 1
                if emptyStreak >= minGapPx { return true }
            }
        }
        return false
    }

    /// Trims empty horizontal background padding from `rawBox` so erase patches never bleed onto nearby UI icons.
    /// When `keepLeadingClusterOnly` is true (after stripping a glued trailing icon glyph like "Turbo、O"),
    /// stops at the first inter-element background gap so trailing icons stay 100% untouched.
    func tightenHorizontalBox(
        forNormalized rawBox: CGRect,
        background: OverlayRGBA,
        keepLeadingClusterOnly: Bool = false
    ) -> CGRect {
        let box = Self.sanitizeNormalized(rawBox)
        let rect = pixelRect(forNormalized: box)
        guard rect.x1 > rect.x0 + 2, rect.y1 > rect.y0 else { return box }
        let bgR = Int((background.r * 255).rounded())
        let bgG = Int((background.g * 255).rounded())
        let bgB = Int((background.b * 255).rounded())
        let ptr = backing.ptr
        let threshSq = 1200 // ~0.135 RGB Euclidean distance from background

        func colHasInk(_ x: Int) -> Bool {
            for y in rect.y0..<rect.y1 {
                let c = Self.readRGB(ptr, offset: y * bytesPerRow + x * 4, isBGRA: isBGRA, isPremultiplied: isPremultiplied)
                let dr = c.r - bgR, dg = c.g - bgG, db = c.b - bgB
                if dr * dr + dg * dg + db * db >= threshSq { return true }
            }
            return false
        }

        var firstInk = -1
        var lastInk = -1
        let gapThreshold = max(5, Int((CGFloat(rect.y1 - rect.y0) * 0.45).rounded()))
        var emptyStreak = 0
        for x in rect.x0..<rect.x1 {
            if colHasInk(x) {
                if firstInk < 0 { firstInk = x }
                lastInk = x
                emptyStreak = 0
            } else if firstInk >= 0 {
                emptyStreak += 1
                if keepLeadingClusterOnly && emptyStreak >= gapThreshold { break }
            }
        }
        guard firstInk >= 0, lastInk >= firstInk else { return box }
        let pad = 1
        let tightX0 = max(rect.x0, firstInk - pad)
        let tightX1 = min(rect.x1, lastInk + 1 + pad)
        guard tightX1 > tightX0 else { return box }
        let minX = CGFloat(tightX0) / CGFloat(width)
        let maxX = CGFloat(tightX1) / CGFloat(width)
        return CGRect(x: minX, y: box.minY, width: max(0.001, maxX - minX), height: box.height)
    }

    /// Single-pass zero-allocation integer ink-height measurement inside `box`.
    func measureInkMetrics(forNormalized rawBox: CGRect, background: OverlayRGBA, text: String) -> MeasuredInkMetrics {
        let box = Self.sanitizeNormalized(rawBox)
        let rect = pixelRect(forNormalized: box)
        let boxW = max(1, rect.x1 - rect.x0)
        let stepX = max(1, boxW / 80)
        let sampledCols = max(1, (boxW + stepX - 1) / stepX)
        let minInkCols = max(1, sampledCols / 45)
        let bgR = Int((background.r * 255).rounded())
        let bgG = Int((background.g * 255).rounded())
        let bgB = Int((background.b * 255).rounded())
        let ptr = backing.ptr

        var maxDistSq = 0
        for y in rect.y0..<rect.y1 {
            let rowOff = y * bytesPerRow
            var x = rect.x0
            while x < rect.x1 {
                let c = Self.readRGB(ptr, offset: rowOff + x * 4, isBGRA: isBGRA, isPremultiplied: isPremultiplied)
                let dr = c.r - bgR, dg = c.g - bgG, db = c.b - bgB
                let dSq = dr * dr + dg * dg + db * db
                if dSq > maxDistSq { maxDistSq = dSq }
                x += stepX
            }
        }
        guard maxDistSq >= 936 else {
            let fb = box.height * 0.65
            return MeasuredInkMetrics(inkHeightNorm: fb, inkMidYNorm: box.midY,
                                      estimatedFontSizeNorm: Self.estimateFontSizeNorm(inkHeightNorm: fb, boxHeightNorm: box.height, text: text))
        }
        let threshSq = max(163, maxDistSq / 25)
        var topY = -1, bottomY = -1
        for y in rect.y0..<rect.y1 {
            let rowOff = y * bytesPerRow
            var hits = 0
            var x = rect.x0
            while x < rect.x1 {
                let c = Self.readRGB(ptr, offset: rowOff + x * 4, isBGRA: isBGRA, isPremultiplied: isPremultiplied)
                let dr = c.r - bgR, dg = c.g - bgG, db = c.b - bgB
                if dr * dr + dg * dg + db * db >= threshSq {
                    hits += 1
                    if hits >= minInkCols { break }
                }
                x += stepX
            }
            if hits >= minInkCols {
                if topY < 0 { topY = y }
                bottomY = y
            }
        }
        guard topY >= 0, bottomY >= topY else {
            let fb = box.height * 0.65
            return MeasuredInkMetrics(inkHeightNorm: fb, inkMidYNorm: box.midY,
                                      estimatedFontSizeNorm: Self.estimateFontSizeNorm(inkHeightNorm: fb, boxHeightNorm: box.height, text: text))
        }
        let inkHeightNorm = CGFloat(bottomY - topY + 1) / CGFloat(height)
        var opticalMidYNorm = 1.0 - (CGFloat(topY) + CGFloat(bottomY) + 1.0) / (2.0 * CGFloat(height))
        let traits = Self.glyphTraits(of: text)
        if !traits.hasCJK && traits.hasAscender && traits.hasDescender {
            opticalMidYNorm += inkHeightNorm * 0.08
        }
        return MeasuredInkMetrics(
            inkHeightNorm: inkHeightNorm,
            inkMidYNorm: min(1, max(0, opticalMidYNorm)),
            estimatedFontSizeNorm: Self.estimateFontSizeNorm(inkHeightNorm: inkHeightNorm, boxHeightNorm: box.height, text: text)
        )
    }

    static func glyphTraits(of text: String) -> (hasCJK: Bool, hasAscender: Bool, hasDescender: Bool) {
        var hasCJK = false, hasAscender = false, hasDescender = false
        for s in text.unicodeScalars {
            switch s.value {
            case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x3040...0x30FF, 0xAC00...0xD7AF: hasCJK = true
            default: break
            }
        }
        for ch in text {
            if ch.isUppercase || "bdfhklt0123456789".contains(ch) { hasAscender = true }
            if "gjpqy".contains(ch) { hasDescender = true }
        }
        return (hasCJK, hasAscender, hasDescender)
    }

    static func estimateFontSizeNorm(inkHeightNorm: CGFloat, boxHeightNorm: CGFloat, text: String) -> CGFloat {
        let t = glyphTraits(of: text)
        let ratio: CGFloat = t.hasCJK ? 0.84 : (t.hasAscender && t.hasDescender ? 0.86 : (t.hasAscender ? 0.76 : (t.hasDescender ? 0.74 : 0.54)))
        let rawFont = inkHeightNorm / ratio
        return min(max(rawFont, boxHeightNorm * 0.50), boxHeightNorm * 0.96)
    }

    /// Probes rightward from `box.maxX` up to `limitMaxX` using integer pixel checks; stops before icons/dividers.
    /// Invariant I3: box.maxX <= result <= min(1.0, max(box.maxX, limitMaxX)) for all sanitized boxes.
    func measureSafeRightEdge(forNormalized rawBox: CGRect, background: OverlayRGBA, limitMaxX: CGFloat) -> CGFloat {
        let box = Self.sanitizeNormalized(rawBox)
        let safeLimit = limitMaxX.isFinite ? min(1.0, max(box.maxX, limitMaxX)) : box.maxX
        guard safeLimit > box.maxX else { return box.maxX }

        let rect = pixelRect(forNormalized: box)
        let maxPixelX = min(width - 1, Int(floor(safeLimit * CGFloat(width))))
        let stepX = max(1, width / 800)
        let insetY = max(0, (rect.y1 - rect.y0) / 8)
        let yStart = min(height - 1, rect.y0 + insetY)
        let yEnd = max(yStart, min(height - 1, rect.y1 - 1 - insetY))
        let stepY = max(1, (yEnd - yStart) / 14)
        let bgR = Int((background.r * 255).rounded())
        let bgG = Int((background.g * 255).rounded())
        let bgB = Int((background.b * 255).rounded())
        let mismatchDistSq = 520 // catches subtle light-blue '>' chevrons & dividers

        let ptr = backing.ptr
        var lastCleanX = rect.x1
        var hitObstacle = false
        var x = rect.x1 + stepX
        while x <= maxPixelX {
            var mismatch = 0
            var y = yStart
            while y <= yEnd {
                let c = Self.readRGB(ptr, offset: y * bytesPerRow + x * 4, isBGRA: isBGRA, isPremultiplied: isPremultiplied)
                let dr = c.r - bgR, dg = c.g - bgG, db = c.b - bgB
                if dr * dr + dg * dg + db * db > mismatchDistSq {
                    mismatch += 1
                    if mismatch >= 2 || yStart == yEnd { break }
                }
                y += stepY
            }
            if mismatch >= 2 || (yStart == yEnd && mismatch >= 1) {
                hitObstacle = true
                break
            }
            lastCleanX = x
            x += stepX
        }
        if hitObstacle {
            let guardMargin = max(4, min(14, (rect.y1 - rect.y0) / 4))
            lastCleanX = max(rect.x1, lastCleanX - guardMargin)
        }
        return min(safeLimit, max(box.maxX, CGFloat(lastCleanX) / CGFloat(width)))
    }

    /// Invariant I1: mathematically guarantees WCAG 2.1 AA normal-text contrast >= 4.5 (fallback >= sqrt(21) ≈ 4.58).
    /// When a valid sampled ink is slightly under 4.5, smoothly deepens it toward the readable pole instead of cliff-jumping.
    static func resolveReadableForeground(candidate: OverlayRGBA?, background: OverlayRGBA) -> OverlayRGBA {
        if let candidate {
            if candidate.contrastRatio(with: background) >= 4.5 { return candidate }
            // Smoothly adjust near-threshold ink in the same polarity to avoid jarring dark/gray jumps between rows.
            let black = OverlayRGBA(r: 0, g: 0, b: 0), white = OverlayRGBA(r: 1, g: 1, b: 1)
            let pole = black.contrastRatio(with: background) >= white.contrastRatio(with: background) ? black : white
            var lo: CGFloat = 0, hi: CGFloat = 1
            for _ in 0..<10 {
                let mid = (lo + hi) * 0.5
                let blended = OverlayRGBA(r: candidate.r + (pole.r - candidate.r) * mid,
                                          g: candidate.g + (pole.g - candidate.g) * mid,
                                          b: candidate.b + (pole.b - candidate.b) * mid)
                if blended.contrastRatio(with: background) >= 4.55 { hi = mid } else { lo = mid }
            }
            let adjusted = OverlayRGBA(r: candidate.r + (pole.r - candidate.r) * hi,
                                       g: candidate.g + (pole.g - candidate.g) * hi,
                                       b: candidate.b + (pole.b - candidate.b) * hi)
            if adjusted.contrastRatio(with: background) >= 4.5 { return adjusted }
        }
        let dark = OverlayRGBA(r: 0.08, g: 0.09, b: 0.10)
        let light = OverlayRGBA(r: 0.98, g: 0.98, b: 0.99)
        let preferred = dark.contrastRatio(with: background) >= light.contrastRatio(with: background) ? dark : light
        if preferred.contrastRatio(with: background) >= 4.5 { return preferred }
        let black = OverlayRGBA(r: 0, g: 0, b: 0), white = OverlayRGBA(r: 1, g: 1, b: 1)
        return black.contrastRatio(with: background) >= white.contrastRatio(with: background) ? black : white
    }

    static func medianColor(of colors: [OverlayRGBA]) -> OverlayRGBA? {
        guard !colors.isEmpty else { return nil }
        let mid = colors.count / 2
        return OverlayRGBA(r: colors.map(\.r).sorted()[mid], g: colors.map(\.g).sorted()[mid], b: colors.map(\.b).sorted()[mid])
    }
}

enum OverlayTranslationRenderer {
    private struct PreparedDraw {
        let patchRect: CGRect
        let backgroundColor: OverlayRGBA
        let drawForeground: (CGContext) -> Void
    }

    static func draw(items: [TranslatedOverlayItem], in context: CGContext, bounds: NSRect) {
        guard !items.isEmpty, bounds.width > 1, bounds.height > 1 else { return }
        let prepared = items.compactMap { prepareItem($0, bounds: bounds) }
        guard !prepared.isEmpty else { return }
        context.saveGState()
        context.setAllowsAntialiasing(true); context.setShouldAntialias(true)
        context.setAllowsFontSmoothing(true); context.setShouldSmoothFonts(true)
        // Two-pass rendering: fill all erase patches first, then draw all text on top so tightly stacked
        // lines can never have their bottom strokes clipped by the next line's background patch.
        for p in prepared { fillPatch(p.patchRect, color: p.backgroundColor, in: context) }
        for p in prepared { p.drawForeground(context) }
        context.restoreGState()
    }

    static func renderOntoImage(_ baseImage: NSImage, items: [TranslatedOverlayItem]) -> NSImage? {
        guard let cg = baseImage.cgImagePreservingBacking(),
              let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: cg.width, pixelsHigh: cg.height,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
              ) else { return nil }
        // Must set logical size BEFORE creating NSGraphicsContext so Retina scale transform is applied!
        rep.size = baseImage.size
        guard let gctx = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        let rect = NSRect(origin: .zero, size: baseImage.size)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = gctx
        gctx.cgContext.interpolationQuality = .none
        gctx.cgContext.draw(cg, in: rect)
        draw(items: items, in: gctx.cgContext, bounds: rect)
        gctx.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()
        let out = NSImage(size: baseImage.size)
        out.addRepresentation(rep)
        return out
    }

    private static func prepareItem(_ item: TranslatedOverlayItem, bounds: NSRect) -> PreparedDraw? {
        let box = OverlayPixelBuffer.sanitizeNormalized(item.boundingBox)
        guard box.width > 0, box.height > 0 else { return nil }
        let rawRect = CGRect(x: bounds.minX + box.minX * bounds.width, y: bounds.minY + box.minY * bounds.height,
                             width: box.width * bounds.width, height: box.height * bounds.height)
        let lineH = max(8, item.averageLineHeight * bounds.height)
        let eraseRect = rawRect.insetBy(dx: -min(5, max(1.5, lineH * 0.12)), dy: -min(4, max(1.0, lineH * 0.10))).intersection(bounds)
        guard eraseRect.width >= 2, eraseRect.height >= 2 else { return nil }

        let safeMaxX = bounds.minX + min(1, max(box.maxX, item.safeMaxX)) * bounds.width
        let safeMinY = bounds.minY + min(box.minY, max(0, item.safeMinY)) * bounds.height
        let maxExpandW = max(rawRect.width, safeMaxX - rawRect.minX)
        let baseFontSize = min(56, max(10.0, (item.estimatedFontSizeNorm * bounds.height * 2).rounded() / 2))
        let weight: NSFont.Weight = baseFontSize >= 24 ? .medium : .regular

        if item.lineCount <= 1 {
            return prepareSingleLine(item: item, rawRect: rawRect, eraseRect: eraseRect,
                                     opticalCenterY: bounds.minY + item.opticalMidYNorm * bounds.height,
                                     maxExpandW: maxExpandW, safeMaxX: safeMaxX, baseFontSize: baseFontSize, weight: weight, bounds: bounds)
        } else {
            return prepareMultiLine(item: item, rawRect: rawRect, eraseRect: eraseRect,
                                    maxExpandW: maxExpandW, safeMaxX: safeMaxX, safeMinY: safeMinY,
                                    baseFontSize: baseFontSize, weight: weight, bounds: bounds)
        }
    }

    private static func prepareSingleLine(
        item: TranslatedOverlayItem, rawRect: CGRect, eraseRect: CGRect, opticalCenterY: CGFloat,
        maxExpandW: CGFloat, safeMaxX: CGFloat, baseFontSize: CGFloat, weight: NSFont.Weight, bounds: NSRect
    ) -> PreparedDraw {
        let minFont = min(baseFontSize, max(8.5, baseFontSize * 0.72))
        var chosenSize = baseFontSize
        var width = measureLineWidth(item.translatedText, fontSize: chosenSize, weight: weight)
        if width > maxExpandW && chosenSize > minFont {
            chosenSize = max(minFont, floor(baseFontSize * (maxExpandW / max(1, width)) * 2) / 2)
            width = measureLineWidth(item.translatedText, fontSize: chosenSize, weight: weight)
        }

        let targetW = min(maxExpandW, max(rawRect.width, ceil(width) + 2))
        let patchRight = min(bounds.maxX, safeMaxX, max(eraseRect.maxX, rawRect.minX + targetW))
        let patchRect = CGRect(x: eraseRect.minX, y: eraseRect.minY,
                               width: patchRight - eraseRect.minX, height: eraseRect.height).intersection(bounds)

        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: chosenSize, weight: weight),
            .foregroundColor: item.foregroundColor.nsColor,
        ]
        let fullLine = CTLineCreateWithAttributedString(NSAttributedString(string: item.translatedText, attributes: attrs))
        let drawLine: CTLine = width > targetW + 1
            ? (CTLineCreateTruncatedLine(fullLine, Double(targetW), .end, CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: attrs))) ?? fullLine)
            : fullLine

        var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
        CTLineGetTypographicBounds(drawLine, &ascent, &descent, &leading)
        let centerY = min(max(opticalCenterY, eraseRect.minY + ascent * 0.45), eraseRect.maxY - ascent * 0.45)

        return PreparedDraw(patchRect: patchRect, backgroundColor: item.backgroundColor) { context in
            context.saveGState()
            context.clip(to: patchRect)
            context.textMatrix = .identity
            context.textPosition = CGPoint(x: rawRect.minX, y: centerY - (ascent - descent) * 0.5)
            CTLineDraw(drawLine, context)
            context.restoreGState()
        }
    }

    private static func prepareMultiLine(
        item: TranslatedOverlayItem, rawRect: CGRect, eraseRect: CGRect, maxExpandW: CGFloat,
        safeMaxX: CGFloat, safeMinY: CGFloat, baseFontSize: CGFloat, weight: NSFont.Weight, bounds: NSRect
    ) -> PreparedDraw? {
        let minFont = min(baseFontSize, max(8.5, baseFontSize * 0.68))
        let drawW = max(rawRect.width, min(maxExpandW, rawRect.width * 1.12))
        let maxH = max(rawRect.height * 1.08, rawRect.maxY - safeMinY)

        var chosen = baseFontSize
        var attr = makeParagraph(item.translatedText, fontSize: chosen, weight: weight, color: item.foregroundColor.nsColor)
        var size = measureParagraph(attr, maxWidth: drawW)
        while size.height > maxH && chosen > minFont {
            chosen = max(minFont, chosen - 0.5)
            attr = makeParagraph(item.translatedText, fontSize: chosen, weight: weight, color: item.foregroundColor.nsColor)
            size = measureParagraph(attr, maxWidth: drawW)
            if chosen == minFont { break }
        }

        let neededH = min(maxH, max(rawRect.height, ceil(size.height) + 4))
        let patchMinY = max(bounds.minY, min(eraseRect.minY, rawRect.maxY - neededH - 2))
        let patchRight = min(bounds.maxX, safeMaxX, max(eraseRect.maxX, rawRect.minX + drawW))
        let patchRect = CGRect(x: eraseRect.minX, y: patchMinY,
                               width: patchRight - eraseRect.minX,
                               height: max(eraseRect.height, eraseRect.maxY - patchMinY)).intersection(bounds)

        let textRect = CGRect(x: rawRect.minX, y: max(patchRect.minY, rawRect.maxY - neededH),
                              width: min(drawW, patchRect.maxX - rawRect.minX),
                              height: min(neededH, rawRect.maxY - patchRect.minY))
        guard textRect.width > 1, textRect.height > 1 else { return nil }
        let frame = CTFramesetterCreateFrame(CTFramesetterCreateWithAttributedString(attr), CFRange(location: 0, length: 0), CGPath(rect: textRect, transform: nil), nil)
        return PreparedDraw(patchRect: patchRect, backgroundColor: item.backgroundColor) { context in
            context.saveGState()
            context.clip(to: patchRect)
            context.textMatrix = .identity
            CTFrameDraw(frame, context)
            context.restoreGState()
        }
    }

    private static func fillPatch(_ rect: CGRect, color: OverlayRGBA, in context: CGContext) {
        let r = min(2.5, min(rect.width, rect.height) * 0.16)
        context.saveGState()
        context.setFillColor(color.cgColor)
        context.addPath(CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil))
        context.fillPath()
        context.restoreGState()
    }

    private static func measureLineWidth(_ text: String, fontSize: CGFloat, weight: NSFont.Weight) -> CGFloat {
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: fontSize, weight: weight)]))
        var a: CGFloat = 0, d: CGFloat = 0, l: CGFloat = 0
        return CGFloat(CTLineGetTypographicBounds(line, &a, &d, &l))
    }

    private static func makeParagraph(_ text: String, fontSize: CGFloat, weight: NSFont.Weight, color: NSColor) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byWordWrapping
        style.lineSpacing = max(1.5, fontSize * 0.18)
        return NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: fontSize, weight: weight),
            .foregroundColor: color,
            .paragraphStyle: style,
        ])
    }

    private static func measureParagraph(_ attr: NSAttributedString, maxWidth: CGFloat) -> CGSize {
        CTFramesetterSuggestFrameSizeWithConstraints(
            CTFramesetterCreateWithAttributedString(attr), CFRange(location: 0, length: 0), nil,
            CGSize(width: max(1, maxWidth), height: .greatestFiniteMagnitude), nil
        )
    }
}
