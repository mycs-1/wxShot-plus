import AppKit
import CoreML
import CoreText
import Darwin
import NaturalLanguage
@preconcurrency import Vision

struct RecognizedTextToken: Equatable {
    let text: String
    let boundingBox: CGRect
}

struct RecognizedTextLine: Equatable {
    let text: String
    let boundingBox: CGRect
    let tokens: [RecognizedTextToken]
    let trimmedTrailingIcon: Bool
    let confidence: Float

    init(text: String, boundingBox: CGRect, tokens: [RecognizedTextToken] = [], trimmedTrailingIcon: Bool = false, confidence: Float = 1.0) {
        self.text = text; self.boundingBox = boundingBox; self.tokens = tokens
        self.trimmedTrailingIcon = trimmedTrailingIcon; self.confidence = confidence
    }
}

/// On-device Apple Vision OCR locked to Revision 2 (.accurate) to avoid macOS 27's
/// Revision 3 cross-resolution E5RT Code 13 stall (FB25403069), isolated in a short-lived
/// self-healing `--ocr-worker` subprocess so macOS `aneuserd` model-cache GC can never
/// permanently poison the long-lived menu-bar app process with E5RT Code 13.
enum OCRService {
    static let workerArg = "--ocr-worker"
    static let warmCacheArg = "--warm-ocr-cache"
    static var workerExecutableURL: URL?

    private static let rev3Languages = [
        "zh-Hans", "zh-Hant", "en-US", "ko-KR", "ja-JP",
        "fr-FR", "de-DE", "es-ES", "it-IT", "pt-BR",
        "ru-RU", "ar-SA", "th-TH", "vi-VT",
    ]
    private static let preferredLanguages = ["zh-Hans", "zh-Hant", "en-US", "fr-FR", "de-DE", "es-ES", "it-IT", "pt-BR"]
    private static let overlayLanguages = ["zh-Hans", "en-US", "fr-FR", "de-DE", "es-ES", "it-IT", "pt-BR"]
    private static let ocrQueue = DispatchQueue(label: "wxshot.ocr.serial", qos: .userInitiated)
    private static let supervisor = WorkerSupervisor()
    private static let commonChineseLeadWords: Set<String> = [
        "的", "在", "用", "从", "到", "与", "和", "或", "请", "按", "点", "开", "关", "看", "找", "选", "查",
        "写", "读", "删", "改", "加", "减", "新", "旧", "已", "未", "无", "有", "不", "很", "最", "更", "全",
        "总", "共", "第", "每", "各", "此", "该", "这", "那", "将", "把", "为", "对", "向", "以", "给",
    ]

    /// Universal Unicode-category symbol check (replaces hardcoded icon character lists forever):
    /// covers all 6,500+ Unicode symbols, arrows, geometric shapes, dingbats, enclosed/circled numbers, and math operators.
    static func isUniversalIconSymbol(_ ch: Character) -> Bool {
        if "•·口|*⋯…『』「」".contains(ch) { return true }
        return ch.unicodeScalars.allSatisfy { s in
            switch s.properties.generalCategory {
            case .otherSymbol, .otherNumber, .mathSymbol: return true
            default: return false
            }
        }
    }

    static func recognize(image: NSImage) async -> String {
        let lines = await recognizeLines(image: image)
        guard !Task.isCancelled, !lines.isEmpty else { return "" }
        return lines.map(\.text).joined(separator: "\n")
    }

    static func recognizeLines(image: NSImage) async -> [RecognizedTextLine] {
        await runRecognition(image: image, mergeRows: true)
    }

    static func recognizeRawFragments(image: NSImage) async -> [RecognizedTextLine] {
        await runRecognition(image: image, mergeRows: false)
    }

    static func prewarm() {
        ocrQueue.async {
            if let exe = workerExecutableURL {
                supervisor.prewarmIfIdle(executableURL: exe)
            } else if let cg = makePrewarmCGImage() {
                let req = makeRequest(languages: overlayLanguages)
                _ = try? VNImageRequestHandler(cgImage: cg, options: [:]).perform([req])
            }
        }
    }

    static func shutdownWorker() {
        supervisor.shutdown()
    }

    /// Computes a build stamp from the executable's size and mtime (zero user/device data)
    /// so one-time Rev 3 CPU disk-cache warmup runs exactly once per app build.
    private static func currentBuildStamp(for url: URL) -> String? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? NSNumber,
              let mtime = attrs[.modificationDate] as? Date else { return nil }
        return "\(size.int64Value)-\(Int64(mtime.timeIntervalSince1970))"
    }

    /// Spawns a single low-priority background subprocess once per app build to compile Apple Vision Rev 3 CPU
    /// per-script models into macOS's persistent system cache, then exits immediately (0 MB retained RAM).
    static func warmRev3CacheInBackgroundIfNeeded() {
        guard let exe = workerExecutableURL, let stamp = currentBuildStamp(for: exe),
              Defaults.rev3CacheWarmedBuild != stamp else { return }
        supervisor.startOneTimeWarmupIfNeeded(executableURL: exe)
    }

    /// Entry point for `--warm-ocr-cache`: compiles Rev 3 CPU models for short/medium/long Korean/Arabic/Thai/Latin/Russian
    /// line-width buckets into macOS's persistent disk cache, records the build stamp, and exits immediately.
    static func runWarmRev3CacheMain() {
        // Also warm Rev 2 once (~0.2s) so the very first 0ms English/Chinese capture after install hits warm OS cache.
        if let prewarmCG = makePrewarmCGImage() {
            _ = autoreleasepool { performDirect(cgImage: prewarmCG, languages: overlayLanguages, mergeRows: false) }
        }
        guard let cg = makeRev3WarmupImage() else { return }
        let req = makeRev3CPURequest()
        do {
            try autoreleasepool {
                try VNImageRequestHandler(cgImage: cg, options: [:]).perform([req])
            }
            if let exe = Bundle.main.executableURL, let stamp = currentBuildStamp(for: exe) {
                Defaults.rev3CacheWarmedBuild = stamp
            }
        } catch {
            fputs("[wxShot OCR] Rev3 warmup error: \(error)\n", stderr)
        }
    }

    /// Compact multi-script, multi-font-size bucket-coverage image (12pt body + 18pt heading + 24/32pt short/long Korean)
    /// so macOS caches all common Vision Rev 3 CPU sequence-width buckets once (~0.2-0.7s forever after).
    static func makeRev3WarmupImage() -> CGImage? {
        let w = 1600, h = 760
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) else { return nil }
        rep.size = NSSize(width: w / 2, height: h / 2)
        guard let gc = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = gc
        gc.cgContext.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        gc.cgContext.fill(CGRect(x: 0, y: 0, width: w / 2, height: h / 2))
        let rows: [(CGFloat, CGFloat, String)] = [
            (32, 330, "더 자세한 내용이"),
            (24, 294, "궁금하면 AI가 답변해드립니다."),
            (26, 254, "가족관계교육이 궁금하거나 가족센터서비스를 이용하고 싶을 때"),
            (18, 220, "프로젝트 설정 Settings & Permissions 자주 찾는 서비스 확인합니다"),
            (12, 190, "한글   안내   한국어 테스트   자주 찾는 서비스 및 민원 신청 안내입니다   대한민국 공식 전자정부 누리집에서 다양한 행정서비스를 편리하게 이용할 수 있습니다."),
            (12, 160, "Hi   Hello World   项目设置 Order Summary and Shipping Details for your package delivery today"),
            (12, 130, "注文履歴と配送状況の確認 カスタマーサービスへのお問い合わせ Bestellübersicht Résumé de commande"),
            (12, 100, "مرحب   ملخص الطلب وتفاصيل الشحن والتسليم المتوقع غدا بعد الظهر في جميع المناطق"),
            (12, 70, "สวัสดี   สรุปคำสั่งซื้อและรายละเอียดการจัดส่งคาดว่าจะถึงวันพรุ่งนี้"),
            (12, 40, "Привет   Сводка заказа и детали доставки в реальном времени Tóm tắt đơn hàng"),
        ]
        for (size, y, line) in rows {
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: size),
                .foregroundColor: NSColor.black,
            ]
            (line as NSString).draw(at: NSPoint(x: 16, y: y), withAttributes: attrs)
        }
        gc.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()
        return rep.cgImage
    }

    /// Routes every Vision Rev 3 compute stage to `.cpu` via the macOS 14+ API, completely bypassing
    /// macOS 27's ANE E5RT Code 13 cross-resolution bug while preserving 33-language native accuracy.
    static func applyCPUComputeDevice(_ req: VNRecognizeTextRequest) {
        guard let supported = try? req.supportedComputeStageDevices else { return }
        for (stage, devices) in supported {
            if let cpu = devices.first(where: { if case .cpu = $0 { return true }; return false }) {
                req.setComputeDevice(cpu, for: stage)
            }
        }
    }

    static func makeRev3CPURequest() -> VNRecognizeTextRequest {
        let req = VNRecognizeTextRequest()
        req.revision = 3
        req.recognitionLevel = .accurate
        req.usesLanguageCorrection = true
        req.automaticallyDetectsLanguage = true
        req.recognitionLanguages = rev3Languages
        applyCPUComputeDevice(req)
        return req
    }

    /// Entry point for `--ocr-worker` child process (runs before NSApplication; zero WindowServer/Dock footprint).
    static func runWorkerMain() {
        _ = Darwin.signal(SIGPIPE, SIG_IGN)
        let inFD = STDIN_FILENO
        let outFD = STDOUT_FILENO
        // Exit cleanly after 20s idle so Vision CoreML/ANE RAM (~150-350 MB) returns to macOS promptly
        // (and well before aneuserd modelCacheGC can poison in-process E5RT; fresh respawn takes ~230ms).
        while OCRWorkerWire.waitReadable(fd: inFD, timeoutMs: 20_000) {
            guard let header = OCRWorkerWire.readRequestHeader(fd: inFD) else { break }
            let isPrewarm = (header.flags & 2) != 0
            let mergeRows = (header.flags & 1) != 0
            let useRev3 = (header.flags & 4) != 0
            if header.width == 0 && header.height == 0 {
                if !isPrewarm { break }
                let ok: Bool = autoreleasepool {
                    guard let cg = makePrewarmCGImage() else { return false }
                    return performDirect(cgImage: cg, languages: overlayLanguages, mergeRows: false) != nil
                }
                if !OCRWorkerWire.writeResponse(fd: outFD, status: ok ? 0 : 1, lines: []) { break }
                continue
            }
            let byteCount = Int(header.width) * Int(header.height) * 4
            guard header.width <= 16_384, header.height <= 16_384, byteCount > 0, byteCount <= 128 * 1024 * 1024 else {
                _ = OCRWorkerWire.writeResponse(fd: outFD, status: 1, lines: [])
                break
            }
            var pixels = Data(count: byteCount)
            let readOK = pixels.withUnsafeMutableBytes { buf -> Bool in
                guard let base = buf.baseAddress else { return false }
                return OCRWorkerWire.readExact(fd: inFD, buffer: base, count: byteCount)
            }
            guard readOK else { break }
            let result: (status: UInt32, lines: [RecognizedTextLine]) = autoreleasepool {
                guard let cg = makeCGImage(rgbaData: pixels, width: Int(header.width), height: Int(header.height)) else {
                    return (1, [])
                }
                // Stage 1 (warm reused worker) uses Rev 2 (~90ms, zero ANE compile stalls on EN/ZH/JA/EU);
                // Stage 2 (one-shot isolated worker, useRev3=true) uses Rev 3 CPU and exits immediately (zero cross-res E5RT Code 13).
                return useRev3
                    ? recognizeRev3InWorker(cgImage: cg, mergeRows: mergeRows)
                    : recognizeInWorker(cgImage: cg, mergeRows: mergeRows)
            }
            if !OCRWorkerWire.writeResponse(fd: outFD, status: result.status, lines: result.lines) { break }
            if useRev3 || result.status != 0 { break }
        }
    }

    private static func recognizeInWorker(cgImage: CGImage, mergeRows: Bool) -> (status: UInt32, lines: [RecognizedTextLine]) {
        let primaryLangs = mergeRows ? preferredLanguages : overlayLanguages
        guard let lines = performDirect(cgImage: cgImage, languages: primaryLangs, mergeRows: mergeRows) else {
            return (1, [])
        }
        if !lines.isEmpty || primaryLangs == overlayLanguages {
            return (0, lines)
        }
        guard let retry = performDirect(cgImage: cgImage, languages: overlayLanguages, mergeRows: mergeRows) else {
            return (1, [])
        }
        return (0, retry)
    }

    private static func recognizeRev3InWorker(cgImage: CGImage, mergeRows: Bool) -> (status: UInt32, lines: [RecognizedTextLine]) {
        let req = makeRev3CPURequest()
        do {
            try VNImageRequestHandler(cgImage: cgImage, options: [:]).perform([req])
            return (0, assembleLines(req.results ?? [], mergeRows: mergeRows))
        } catch {
            fputs("[wxShot OCR] Vision Rev3 error: \(error)\n", stderr)
            return (1, [])
        }
    }

    /// Fast strided check (~0.2ms) confirming an RGBA image has visible visual contrast (not a blank solid-color rect)
    /// before spending time on a one-shot Rev 3 multilingual fallback.
    static func hasVisibleInkContrast(rgbaData: Data, width: Int, height: Int) -> Bool {
        guard width >= 8, height >= 8, rgbaData.count >= width * height * 4 else { return false }
        let stepX = max(1, width / 40), stepY = max(1, height / 24)
        return rgbaData.withUnsafeBytes { buf -> Bool in
            guard let ptr = buf.bindMemory(to: UInt8.self).baseAddress else { return false }
            let refR = Int(ptr[0]), refG = Int(ptr[1]), refB = Int(ptr[2])
            var diffPixels = 0
            var y = 0
            while y < height {
                let row = y * width * 4
                var x = 0
                while x < width {
                    let off = row + x * 4
                    let dr = Int(ptr[off]) - refR, dg = Int(ptr[off + 1]) - refG, db = Int(ptr[off + 2]) - refB
                    if dr * dr + dg * dg + db * db > 1600 {
                        diffPixels += 1
                        if diffPixels >= 6 { return true }
                    }
                    x += stepX
                }
                y += stepY
            }
            return false
        }
    }

    /// Decides whether Stage-1 Rev 2 output should escalate to Stage-2 multilingual OCR:
    /// triggers on empty results, low-confidence hallucinations, OR high-confidence Rev 2 CJK gibberish
    /// (e.g. crisp 2x Retina Korean misread as spaced single-char Hanzi with glued ASCII letters like "A叫亼量").
    static func shouldEscalateToRev3(_ lines: [RecognizedTextLine], gibberish: Bool? = nil) -> Bool {
        if lines.isEmpty { return true }
        let avgConf = lines.reduce(Float(0)) { $0 + $1.confidence } / Float(lines.count)
        let lowCount = lines.filter { $0.confidence <= 0.55 }.count
        let lowRatio = Float(lowCount) / Float(lines.count)
        if avgConf < 0.72 || lowRatio >= 0.45 { return true }
        return gibberish ?? isRev2GibberishHallucination(lines)
    }

    /// Detects crisp-Retina Rev 2 hallucinations where Korean/non-Rev2 text is misread as high-confidence
    /// nonsense Hanzi (95%+ single-char CJK words in NLTokenizer + spaces between Hanzi + single ASCII glued to Hanzi).
    static func isRev2GibberishHallucination(_ lines: [RecognizedTextLine]) -> Bool {
        guard !lines.isEmpty else { return false }
        func isHanzi(_ s: UnicodeScalar) -> Bool {
            (0x3400...0x4DBF).contains(s.value) || (0x4E00...0x9FFF).contains(s.value) || (0xF900...0xFAFF).contains(s.value)
        }
        func isLatin(_ s: UnicodeScalar) -> Bool {
            (0x41...0x5A).contains(s.value) || (0x61...0x7A).contains(s.value)
        }
        var interCJKSpaceLines = 0, asciiGluedLines = 0
        var singleCJKWords = 0, totalCJKWords = 0, totalCJK = 0
        let tok = NLTokenizer(unit: .word)
        for line in lines {
            let text = line.text
            let chars = Array(text)
            var hasInterSpace = false, hasGluedASCII = false
            for i in chars.indices {
                if chars[i].unicodeScalars.contains(where: isHanzi) { totalCJK += 1 }
                if chars[i] == " ", i > 0, i + 1 < chars.count,
                   chars[i - 1].unicodeScalars.contains(where: isHanzi),
                   chars[i + 1].unicodeScalars.contains(where: isHanzi) {
                    hasInterSpace = true
                }
                if chars[i].unicodeScalars.allSatisfy(isLatin) {
                    let prevH = i > 0 && chars[i - 1].unicodeScalars.contains(where: isHanzi)
                    let nextH = i + 1 < chars.count && chars[i + 1].unicodeScalars.contains(where: isHanzi)
                    let prevL = i > 0 && chars[i - 1].unicodeScalars.allSatisfy(isLatin)
                    let nextL = i + 1 < chars.count && chars[i + 1].unicodeScalars.allSatisfy(isLatin)
                    if (prevH || nextH) && !prevL && !nextL { hasGluedASCII = true }
                }
            }
            if hasInterSpace { interCJKSpaceLines += 1 }
            if hasGluedASCII { asciiGluedLines += 1 }
            tok.string = text
            tok.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
                let hc = text[range].unicodeScalars.filter(isHanzi).count
                if hc > 0 {
                    totalCJKWords += 1
                    if hc == 1 { singleCJKWords += 1 }
                }
                return true
            }
        }
        // Short 1-4 line crops (e.g. Korean banner misread as "[1.00] 山号O" + "[1.00] AI"):
        if lines.count <= 4 && totalCJK >= 2 {
            let shortSingleRatio = totalCJKWords > 0 ? Double(singleCJKWords) / Double(totalCJKWords) : 1.0
            let hasCommonZhLetterTerm = lines.contains { line in
                ["A级", "B级", "C级", "B端", "C端", "X光", "T恤", "B超", "K歌", "U盘"].contains { line.text.contains($0) }
            }
            if !hasCommonZhLetterTerm && ((asciiGluedLines >= 1 && (totalCJK <= 6 || shortSingleRatio >= 0.50))
                || (interCJKSpaceLines >= 1 && shortSingleRatio >= 0.75)) {
                return true
            }
        }
        guard totalCJK >= 8, totalCJKWords >= 6 else { return false }
        let singleRatio = Double(singleCJKWords) / Double(totalCJKWords)
        let lowRatio = Double(lines.filter { $0.confidence <= 0.55 }.count) / Double(lines.count)
        return singleRatio >= 0.65 && (interCJKSpaceLines >= 2 || asciiGluedLines >= 2 || lowRatio >= 0.20)
    }

    /// Detects severe Stage-1 Rev 2 under-detection (e.g. Rev 2 hallucinates a single 2-char CJK token "州品"
    /// or a few confident English rows above unrecognized Korean text).
    static func hasSignificantUncoveredInk(lines: [RecognizedTextLine], rgbaData: Data, width: Int, height: Int) -> Bool {
        guard !lines.isEmpty, width >= 32, height >= 32, rgbaData.count >= width * height * 4 else { return false }
        let sparseResult = lines.count <= 2
            && lines.reduce(0) { $0 + $1.text.lazy.filter { !$0.isWhitespace }.count } <= 6
        guard sparseResult || lines.contains(where: { line in
            line.text.utf8.lazy.filter { (65...90).contains($0) || (97...122).contains($0) }.prefix(3).count == 3
        }) else { return false }
        let stepX = max(1, width / 120)
        return rgbaData.withUnsafeBytes { buf -> Bool in
            guard let ptr = buf.bindMemory(to: UInt8.self).baseAddress else { return false }
            var totalActive = 0, coveredActive = 0, uncoveredRuns = 0
            var previousWasUncovered = false
            for band in 0..<20 {
                let y = min(height - 1, Int((Double(band) + 0.5) * Double(height) / 20.0))
                let rowOff = y * width * 4
                var prevLum = Int(ptr[rowOff]) * 3 + Int(ptr[rowOff + 1]) * 6 + Int(ptr[rowOff + 2])
                var transitions = 0
                var x = stepX
                while x < width {
                    let off = rowOff + x * 4
                    let lum = Int(ptr[off]) * 3 + Int(ptr[off + 1]) * 6 + Int(ptr[off + 2])
                    if abs(lum - prevLum) > 450 { transitions += 1 }
                    prevLum = lum
                    x += stepX
                }
                guard transitions >= 6 else { previousWasUncovered = false; continue }
                totalActive += 1
                let normY = 1.0 - (CGFloat(y) + 0.5) / CGFloat(height)
                let covered = lines.contains { normY >= $0.boundingBox.minY - 0.025 && normY <= $0.boundingBox.maxY + 0.025 }
                if covered {
                    coveredActive += 1
                } else if !previousWasUncovered {
                    uncoveredRuns += 1
                }
                previousWasUncovered = !covered
            }
            let uncovered = totalActive - coveredActive
            if sparseResult { return uncovered >= 4 && coveredActive * 3 < totalActive }
            return uncovered >= 4 && uncoveredRuns >= 2 && coveredActive >= 2 && uncovered >= coveredActive
        }
    }

    /// Detects accent-stripped Vietnamese output from Rev 2 (which drops Vietnamese diacritics) so a single ~250ms
    /// `vie+eng` Tesseract pass can restore accurate diacritics for translation.
    static func needsVietnameseDiacriticsPass(_ lines: [RecognizedTextLine]) -> Bool {
        guard !lines.isEmpty else { return false }
        let joined = lines.map(\.text).joined(separator: " ")
        var latin = 0
        for s in joined.unicodeScalars {
            if (0x1EA0...0x1EFF).contains(s.value) { return false } // Already has Vietnamese diacritics.
            if (0x41...0x5A).contains(s.value) || (0x61...0x7A).contains(s.value) { latin += 1 }
        }
        guard latin >= 12 else { return false }
        let rec = NLLanguageRecognizer()
        rec.processString(joined)
        return rec.dominantLanguage == .vietnamese && (rec.languageHypotheses(withMaximum: 1)[.vietnamese] ?? 0) >= 0.45
    }

    private static func makePrewarmCGImage() -> CGImage? {
        let w = 480, h = 80
        guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        let font = CTFontCreateWithName("Helvetica" as CFString, 22, nil)
        let attrs: [CFString: Any] = [
            kCTFontAttributeName: font,
            kCTForegroundColorAttributeName: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1),
        ]
        let astr = CFAttributedStringCreate(nil, "Hello World 123" as CFString, attrs as CFDictionary)!
        let line = CTLineCreateWithAttributedString(astr)
        ctx.textPosition = CGPoint(x: 20, y: 28)
        CTLineDraw(line, ctx)
        return ctx.makeImage()
    }

    private static func makeRequest(languages: [String]) -> VNRecognizeTextRequest {
        let req = VNRecognizeTextRequest()
        req.revision = 2
        req.recognitionLevel = .accurate
        req.usesLanguageCorrection = true
        req.recognitionLanguages = languages
        return req
    }

    private static func performDirect(cgImage: CGImage, languages: [String], mergeRows: Bool) -> [RecognizedTextLine]? {
        let req = makeRequest(languages: languages)
        do {
            try VNImageRequestHandler(cgImage: cgImage, options: [:]).perform([req])
            return assembleLines(req.results ?? [], mergeRows: mergeRows)
        } catch {
            fputs("[wxShot OCR] Vision error: \(error)\n", stderr)
            return nil
        }
    }

    /// Rasterizes a CGImage to sRGB RGBA for OCR only (screenshots & exports remain 100% lossless full Retina).
    /// Caps longest side to `maxSide` (default 2400px) so small 2x Retina badges remain crisp while 4K/5K captures stay fast.
    static func rasterizeSRGBRGBA(_ cg: CGImage, maxSide: Int = 2400) -> (width: Int, height: Int, data: Data)? {
        let srcW = cg.width, srcH = cg.height
        guard srcW > 0, srcH > 0, srcW <= 16_384, srcH <= 16_384 else { return nil }
        let longest = max(srcW, srcH)
        let w: Int, h: Int
        if maxSide > 0 && longest > maxSide {
            let scale = Double(maxSide) / Double(longest)
            w = max(1, Int((Double(srcW) * scale).rounded()))
            h = max(1, Int((Double(srcH) * scale).rounded()))
        } else {
            w = srcW; h = srcH
        }
        let byteCount = w * h * 4
        guard byteCount > 0, byteCount <= 128 * 1024 * 1024,
              let cs = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        var data = Data(count: byteCount)
        let ok = data.withUnsafeMutableBytes { buf -> Bool in
            guard let base = buf.baseAddress,
                  let ctx = CGContext(data: base, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.interpolationQuality = (w == srcW && h == srcH) ? .none : .high
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return ok ? (w, h, data) : nil
    }

    private static func makeCGImage(rgbaData: Data, width: Int, height: Int) -> CGImage? {
        guard width > 0, height > 0, rgbaData.count == width * height * 4,
              let cs = CGColorSpace(name: CGColorSpace.sRGB),
              let provider = CGDataProvider(data: rgbaData as CFData) else { return nil }
        return CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: width * 4, space: cs,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        )
    }

    private static func materializeSRGB(_ cg: CGImage) -> CGImage? {
        guard let raw = rasterizeSRGBRGBA(cg) else { return nil }
        return makeCGImage(rgbaData: raw.data, width: raw.width, height: raw.height)
    }

    private static func runRecognition(image: NSImage, mergeRows: Bool) async -> [RecognizedTextLine] {
        guard !Task.isCancelled else { return [] }
        // Extract thread-safe CGImage on the caller's thread (MainActor) BEFORE dispatching to ocrQueue,
        // avoiding concurrent NSImage access with NSImageView rendering in TextRecognitionPanel.
        guard let cg = image.cgImagePreservingBacking() ?? image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return []
        }
        if let exe = workerExecutableURL {
            guard let raw = rasterizeSRGBRGBA(cg) else { return [] }
            let token = supervisor.beginRealRequest()
            return (try? await AsyncDeadline.run(seconds: 45) {
                await withTaskCancellationHandler {
                    await withCheckedContinuation { cont in
                        ocrQueue.async {
                            defer { supervisor.endRealRequest() }
                            guard var lines = supervisor.recognize(
                                executableURL: exe, width: raw.width, height: raw.height,
                                rgbaData: raw.data, mergeRows: mergeRows, cancelToken: token
                            ), !token.isCancelled else { cont.resume(returning: []); return }
                            // Stage 2: Fast Rev 2 handles EN/ZH/JA/EU in ~90ms with zero ANE compile stalls;
                            // escalate to one-shot isolated Rev 3 CPU (exits immediately -> zero cross-res E5RT Code 13)
                            // only for Korean/Russian/Arabic/Thai/Vietnamese or Rev 2 gibberish/under-detection.
                            let gibberish = isRev2GibberishHallucination(lines)
                            let underDetected = !gibberish && hasSignificantUncoveredInk(lines: lines, rgbaData: raw.data, width: raw.width, height: raw.height)
                            let vietStripped = !gibberish && !underDetected && needsVietnameseDiacriticsPass(lines)
                            let escalate = (shouldEscalateToRev3(lines, gibberish: gibberish) || underDetected)
                                && hasVisibleInkContrast(rgbaData: raw.data, width: raw.width, height: raw.height)
                            if (escalate || vietStripped) && !token.isCancelled {
                                if let rev3 = supervisor.recognizeOneShotRev3(
                                    executableURL: exe, width: raw.width, height: raw.height,
                                    rgbaData: raw.data, mergeRows: mergeRows, cancelToken: token
                                ), !rev3.isEmpty {
                                    let rev2Avg = lines.isEmpty ? Float(0) : lines.reduce(Float(0)) { $0 + $1.confidence } / Float(lines.count)
                                    let rev3Avg = rev3.reduce(Float(0)) { $0 + $1.confidence } / Float(rev3.count)
                                    if lines.isEmpty || gibberish || vietStripped || underDetected || rev3Avg >= rev2Avg || rev3.count > lines.count {
                                        lines = rev3
                                    }
                                }
                            }
                            cont.resume(returning: token.isCancelled ? [] : lines)
                        }
                    }
                } onCancel: { supervisor.cancel(token: token) }
            }) ?? []
        }

        let work = RecognitionWork()
        return (try? await AsyncDeadline.run(seconds: 25) {
            await withTaskCancellationHandler {
                await withCheckedContinuation { cont in
                    ocrQueue.async {
                        cont.resume(returning: autoreleasepool { work.recognize(cgImage: cg, mergeRows: mergeRows) })
                    }
                }
            } onCancel: { work.cancel() }
        }) ?? []
    }

    /// Supervises a single short-lived `--ocr-worker` subprocess with automatic self-healing:
    /// - Reuses a warm worker within its idle and lifetime limits.
    /// - If a reused worker returns an error, breaks its pipe, OR returns empty results
    ///   (covering macOS 27 E5RT Code 13 both when Vision throws and when Vision silently returns []),
    ///   replaces the failed worker within a bounded retry budget.
    final class WorkerSupervisor: @unchecked Sendable {
        enum RoundTripOutcome {
            case ok([RecognizedTextLine])
            case workerFailed
        }

        final class CancelToken: @unchecked Sendable {
            let generation: Int
            private let lock = NSLock()
            private var _cancelled = false
            init(generation: Int) { self.generation = generation }
            var isCancelled: Bool { lock.withLock { _cancelled } }
            func markCancelled() { lock.withLock { _cancelled = true } }
        }

        private final class LiveWorker {
            let process: Process
            let stdinPipe: Pipe
            let stdoutPipe: Pipe
            let spawnedAt: CFAbsoluteTime
            var lastUsedAt: CFAbsoluteTime
            var hasRunVision: Bool

            init(process: Process, stdinPipe: Pipe, stdoutPipe: Pipe, spawnedAt: CFAbsoluteTime) {
                self.process = process
                self.stdinPipe = stdinPipe
                self.stdoutPipe = stdoutPipe
                self.spawnedAt = spawnedAt
                self.lastUsedAt = spawnedAt
                self.hasRunVision = false
            }

            deinit {
                try? stdinPipe.fileHandleForWriting.close()
                try? stdoutPipe.fileHandleForReading.close()
            }
        }

        private let lock = NSLock()
        private var worker: LiveWorker?
        private var activeRequest: (token: CancelToken, worker: LiveWorker)?
        private var warmProcess: Process?
        private var warmupDeferred = false
        private var pendingRealRequests = 0
        private var generation = 0
        private let idleTTL: TimeInterval = 18
        private let maxAge: TimeInterval = 90

        init() { _ = Darwin.signal(SIGPIPE, SIG_IGN) }

        func beginRealRequest() -> CancelToken {
            let (token, interrupted) = lock.withLock {
                pendingRealRequests += 1
                let process = warmProcess
                if process != nil { warmupDeferred = true; warmProcess = nil }
                return (CancelToken(generation: generation), process)
            }
            if let interrupted, interrupted.isRunning { interrupted.terminate() }
            return token
        }

        func endRealRequest() {
            let resumeWarmup = lock.withLock {
                pendingRealRequests -= 1
                guard pendingRealRequests == 0, warmupDeferred else { return false }
                warmupDeferred = false
                return true
            }
            if resumeWarmup {
                ocrQueue.asyncAfter(deadline: .now() + 2) { OCRService.warmRev3CacheInBackgroundIfNeeded() }
            }
        }

        func cancel(token: CancelToken) {
            let active = lock.withLock { () -> LiveWorker? in
                token.markCancelled()
                guard let request = activeRequest, request.token === token else { return nil }
                activeRequest = nil
                if worker === request.worker { worker = nil }
                return request.worker
            }
            if let active { terminate(active) }
        }

        private func beginUsing(_ active: LiveWorker, token: CancelToken) -> Bool {
            lock.withLock {
                guard token.generation == generation, !token.isCancelled else { return false }
                activeRequest = (token, active)
                return true
            }
        }

        func isExecuting(_ token: CancelToken) -> Bool {
            lock.withLock { activeRequest?.token === token }
        }

        private func finishUsing(_ token: CancelToken) -> Bool {
            lock.withLock {
                guard activeRequest?.token === token else { return false }
                activeRequest = nil
                return true
            }
        }

        func shutdown() {
            let (idleWorker, activeWorker, warmup) = lock.withLock {
                generation += 1
                warmupDeferred = false
                let result = (worker, activeRequest?.worker, warmProcess)
                activeRequest?.token.markCancelled()
                worker = nil; activeRequest = nil; warmProcess = nil
                return result
            }
            if let idleWorker { terminate(idleWorker) }
            if let activeWorker, activeWorker !== idleWorker { terminate(activeWorker) }
            if let warmup, warmup.isRunning { warmup.terminate() }
        }

        func startOneTimeWarmupIfNeeded(executableURL: URL) {
            let proc = Process()
            proc.executableURL = executableURL
            proc.arguments = [OCRService.warmCacheArg]
            proc.qualityOfService = .background
            proc.standardInput = FileHandle.nullDevice
            proc.standardOutput = FileHandle.nullDevice
            proc.standardError = FileHandle.nullDevice
            proc.terminationHandler = { [weak self, weak proc] _ in
                guard let self, let proc else { return }
                self.lock.withLock { if self.warmProcess === proc { self.warmProcess = nil } }
            }
            let started = lock.withLock {
                guard warmProcess == nil else { return false }
                guard pendingRealRequests == 0 else { warmupDeferred = true; return false }
                guard (try? proc.run()) != nil else { return false }
                warmProcess = proc
                return true
            }
            if started {
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 15) { [weak self, weak proc] in
                    guard let self, let proc else { return }
                    let timedOut = self.lock.withLock {
                        guard self.warmProcess === proc else { return false }
                        self.warmProcess = nil
                        return true
                    }
                    if timedOut, proc.isRunning { proc.terminate() }
                }
            }
        }

        func prewarmIfIdle(executableURL: URL) {
            let now = CFAbsoluteTimeGetCurrent()
            let version: Int? = lock.withLock {
                if pendingRealRequests > 0 { return nil }
                if let w = worker, w.process.isRunning,
                   now - w.lastUsedAt < idleTTL - 5, now - w.spawnedAt < maxAge - 30 {
                    return nil
                }
                return generation
            }
            guard let version else { return }
            killCurrentWorker()
            guard let fresh = spawnWorker(executableURL: executableURL) else { return }
            let ok = sendPrewarm(to: fresh)
            if ok {
                fresh.lastUsedAt = CFAbsoluteTimeGetCurrent()
                fresh.hasRunVision = true
                let keep = lock.withLock {
                    guard generation == version else { return false }
                    worker = fresh
                    return true
                }
                if !keep { terminate(fresh) }
            } else {
                terminate(fresh)
            }
        }

        /// Pure self-healing retry policy, factored out so property tests can exhaustively verify it.
        /// - Healthy or genuinely-empty fresh worker: 1 attempt.
        /// - Reused worker returning silent empty: at most 1 fresh respawn.
        /// - Worker error (e.g. reused E5RT Code 13 + fresh post-ANECompilerService E5RT Code 13): up to 2 fresh respawns.
        static func executeWithSelfHealing(
            runAttempt: (_ forceFresh: Bool) -> (wasReused: Bool, outcome: RoundTripOutcome)
        ) -> [RecognizedTextLine]? {
            var forceFresh = false
            var freshRetriesRemaining = 2
            var retriedSilentEmpty = false

            while true {
                let attempt = runAttempt(forceFresh)
                switch attempt.outcome {
                case .ok(let lines):
                    if !lines.isEmpty || !attempt.wasReused || retriedSilentEmpty {
                        return lines
                    }
                    // Reused worker returned empty (possible silent E5RT Code 13): retry once on a fresh process.
                    retriedSilentEmpty = true
                    forceFresh = true
                case .workerFailed:
                    guard freshRetriesRemaining > 0 else { return nil }
                    freshRetriesRemaining -= 1
                    forceFresh = true
                }
            }
        }

        func recognize(
            executableURL: URL, width: Int, height: Int, rgbaData: Data,
            mergeRows: Bool, cancelToken: CancelToken
        ) -> [RecognizedTextLine]? {
            Self.executeWithSelfHealing { forceFresh in
                guard !cancelToken.isCancelled else { return (false, .ok([])) }
                if forceFresh { killCurrentWorker() }
                let (active, wasReused) = acquireWorker(executableURL: executableURL, generation: cancelToken.generation)
                guard let active else { return (wasReused, .workerFailed) }
                guard beginUsing(active, token: cancelToken) else { return (false, .ok([])) }
                let outcome = sendRecognize(to: active, width: width, height: height, rgbaData: rgbaData,
                                            flags: mergeRows ? 1 : 0, deadline: .now() + 3)
                guard finishUsing(cancelToken) else { return (false, .ok([])) }
                switch outcome {
                case .ok(let lines):
                    active.lastUsedAt = CFAbsoluteTimeGetCurrent()
                    active.hasRunVision = true
                    if lines.isEmpty && wasReused {
                        // Do not keep a potentially poisoned reused worker before the retry spawns fresh.
                        killIfMatches(active.process)
                    }
                    return (wasReused, .ok(lines))
                case .workerFailed:
                    killIfMatches(active.process)
                    return (wasReused, .workerFailed)
                }
            }
        }

        /// One-shot isolated Vision Rev 3 CPU pass (never touches warm Rev 2 worker; retries once if macOS
        /// ANECompilerService throws post-compile E5RT Code 13 on the first freshly compiled bucket).
        func recognizeOneShotRev3(
            executableURL: URL, width: Int, height: Int, rgbaData: Data,
            mergeRows: Bool, cancelToken: CancelToken
        ) -> [RecognizedTextLine]? {
            for _ in 0..<2 {
                guard !cancelToken.isCancelled, let w = spawnWorker(executableURL: executableURL) else { return nil }
                guard beginUsing(w, token: cancelToken) else { terminate(w); return nil }
                let outcome = sendRecognize(to: w, width: width, height: height, rgbaData: rgbaData,
                                            flags: (mergeRows ? 1 : 0) | 4, deadline: .now() + 5)
                guard finishUsing(cancelToken) else { return nil }
                terminate(w)
                if case .ok(let lines) = outcome { return lines }
            }
            return nil
        }

        private func acquireWorker(executableURL: URL, generation version: Int) -> (LiveWorker?, Bool) {
            let now = CFAbsoluteTimeGetCurrent()
            let existing: LiveWorker? = lock.withLock {
                guard generation == version, let w = worker else { return nil }
                if w.process.isRunning && (now - w.lastUsedAt) < idleTTL && (now - w.spawnedAt) < maxAge {
                    return w
                }
                worker = nil
                DispatchQueue.global(qos: .utility).async { Self.terminateStatic(w) }
                return nil
            }
            if let existing { return (existing, existing.hasRunVision) }
            guard lock.withLock({ generation == version }),
                  let fresh = spawnWorker(executableURL: executableURL) else { return (nil, false) }
            let keep = lock.withLock {
                guard generation == version else { return false }
                worker = fresh
                return true
            }
            if !keep { terminate(fresh); return (nil, false) }
            return (fresh, false)
        }

        private func spawnWorker(executableURL: URL) -> LiveWorker? {
            let proc = Process()
            proc.executableURL = executableURL
            proc.arguments = [OCRService.workerArg]
            let inPipe = Pipe(), outPipe = Pipe()
            proc.standardInput = inPipe
            proc.standardOutput = outPipe
            proc.standardError = FileHandle.nullDevice
            do {
                proc.terminationHandler = { [weak self, weak proc] _ in
                    guard let self, let proc else { return }
                    self.lock.withLock { if self.worker?.process === proc { self.worker = nil } }
                }
                try proc.run()
                // Close child-side pipe ends in parent immediately so child death yields immediate EOF.
                try? inPipe.fileHandleForReading.close()
                try? outPipe.fileHandleForWriting.close()
                let w = LiveWorker(process: proc, stdinPipe: inPipe, stdoutPipe: outPipe, spawnedAt: CFAbsoluteTimeGetCurrent())
                guard fcntl(inPipe.fileHandleForWriting.fileDescriptor, F_SETFL, O_NONBLOCK) != -1,
                      fcntl(outPipe.fileHandleForReading.fileDescriptor, F_SETFL, O_NONBLOCK) != -1 else {
                    terminate(w)
                    return nil
                }
                return w
            } catch {
                return nil
            }
        }

        private func sendPrewarm(to w: LiveWorker) -> Bool {
            let inFD = w.stdinPipe.fileHandleForWriting.fileDescriptor
            let outFD = w.stdoutPipe.fileHandleForReading.fileDescriptor
            let deadline = DispatchTime.now() + 2
            guard OCRWorkerWire.writeRequestHeader(fd: inFD, width: 0, height: 0, flags: 2, deadline: deadline),
                  let resp = OCRWorkerWire.readResponse(fd: outFD, deadline: deadline) else { return false }
            return resp.status == 0
        }

        private func sendRecognize(
            to w: LiveWorker, width: Int, height: Int, rgbaData: Data, flags: UInt32, deadline: DispatchTime
        ) -> RoundTripOutcome {
            let inFD = w.stdinPipe.fileHandleForWriting.fileDescriptor
            let outFD = w.stdoutPipe.fileHandleForReading.fileDescriptor
            guard OCRWorkerWire.writeRequestHeader(fd: inFD, width: UInt32(width), height: UInt32(height), flags: flags, deadline: deadline) else {
                return .workerFailed
            }
            let wrotePixels = rgbaData.withUnsafeBytes { buf -> Bool in
                guard let base = buf.baseAddress else { return false }
                return OCRWorkerWire.writeAll(fd: inFD, bytes: base, count: rgbaData.count, deadline: deadline)
            }
            guard wrotePixels, let resp = OCRWorkerWire.readResponse(fd: outFD, deadline: deadline), resp.status == 0 else {
                return .workerFailed
            }
            return .ok(resp.lines)
        }

        private func killCurrentWorker() {
            let old = lock.withLock { () -> LiveWorker? in let w = worker; worker = nil; return w }
            if let old { terminate(old) }
        }

        private func killIfMatches(_ proc: Process) {
            let old = lock.withLock { () -> LiveWorker? in
                guard worker?.process === proc else { return nil }
                let w = worker; worker = nil; return w
            }
            if let old { terminate(old) }
        }

        private func terminate(_ w: LiveWorker) { Self.terminateStatic(w) }

        private static func terminateStatic(_ w: LiveWorker) {
            // The I/O owner keeps the pipe descriptors alive until its round trip ends.
            if w.process.isRunning { w.process.terminate() }
        }
    }

    private final class RecognitionWork: @unchecked Sendable {
        private let lock = NSLock()
        private var request: VNRecognizeTextRequest?
        private var cancelled = false

        func recognize(cgImage: CGImage, mergeRows: Bool) -> [RecognizedTextLine] {
            let primaryLangs = mergeRows ? OCRService.preferredLanguages : OCRService.overlayLanguages
            if let lines = perform(cgImage: cgImage, languages: primaryLangs, mergeRows: mergeRows), !lines.isEmpty {
                return lines
            }
            // Retry once on a clean sRGB 32bpp rasterized CGImage (strips IOSurface/P3/sub-crop quirks).
            if let cleanCG = OCRService.materializeSRGB(cgImage),
               let retry = perform(cgImage: cleanCG, languages: OCRService.overlayLanguages, mergeRows: mergeRows) {
                return retry
            }
            return []
        }

        private func perform(cgImage: CGImage, languages: [String], mergeRows: Bool) -> [RecognizedTextLine]? {
            let req = OCRService.makeRequest(languages: languages)
            lock.lock()
            guard !cancelled else { lock.unlock(); return nil }
            request = req
            lock.unlock()
            do {
                try VNImageRequestHandler(cgImage: cgImage, options: [:]).perform([req])
                return OCRService.assembleLines(req.results ?? [], mergeRows: mergeRows)
            } catch {
                fputs("[wxShot OCR] Vision error: \(error)\n", stderr)
                return nil
            }
        }

        func cancel() {
            lock.lock(); cancelled = true; let req = request; lock.unlock()
            req?.cancel()
        }
    }

    private static func assembleLines(_ observations: [VNRecognizedTextObservation], mergeRows: Bool) -> [RecognizedTextLine] {
        let fragments: [RecognizedTextLine] = observations.compactMap { obs in
            guard let cand = obs.topCandidates(1).first else { return nil }
            let raw = cand.string
            guard let first = raw.firstIndex(where: { !$0.isWhitespace }),
                  let last = raw.lastIndex(where: { !$0.isWhitespace }) else { return nil }
            let range = first..<raw.index(after: last)
            let text = String(raw[range]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            return RecognizedTextLine(text: text, boundingBox: obs.boundingBox,
                                      tokens: tokens(in: raw, range: range, candidate: cand),
                                      confidence: cand.confidence)
        }
        return mergeRows ? readingOrderLines(fragments) : splitAndCleanOverlayFragments(fragments)
    }

    static func splitAndCleanOverlayFragments(_ fragments: [RecognizedTextLine]) -> [RecognizedTextLine] {
        var out: [RecognizedTextLine] = []
        out.reserveCapacity(fragments.count)
        for frag in fragments {
            guard !frag.tokens.isEmpty else {
                if !isIconHallucinationToken(frag.text) { out.append(frag) }
                continue
            }
            let lineH = max(frag.boundingBox.height, 0.005)
            // 1. Split token stream on wide column gaps OR icon-separator tokens (e.g. "v•" between controls).
            var groups: [[(token: RecognizedTextToken, trimmedRight: Bool)]] = []
            for (index, rawTok) in frag.tokens.enumerated() {
                let nextIndex = index + 1
                let isVerticalIcon = rawTok.text == "I"
                    && (nextIndex == frag.tokens.count || frag.tokens[nextIndex].text.first?.isLowercase != true)
                guard !isVerticalIcon, let cleaned = cleanGluedToken(rawTok) else {
                    // Explicit icon separator splits left/right UI controls into independent text boxes.
                    if let last = groups.last, !last.isEmpty { groups.append([]) }
                    continue
                }
                let tok = cleaned.token
                if var last = groups.last, let prevEntry = last.last {
                    let prev = prevEntry.token
                    let charW = max(prev.boundingBox.width / CGFloat(max(prev.text.count, 1)),
                                    tok.boundingBox.width / CGFloat(max(tok.text.count, 1)))
                    if tok.boundingBox.minX - prev.boundingBox.maxX > max(charW * 2.6, lineH * 1.35) {
                        groups.append([cleaned])
                    } else {
                        last.append(cleaned); groups[groups.count - 1] = last
                    }
                } else if groups.isEmpty {
                    groups.append([cleaned])
                } else {
                    groups[groups.count - 1].append(cleaned)
                }
            }
            // 2. Strip leading/trailing icon-hallucination tokens and shrink bounding box strictly to real text.
            for rawGroup in groups where !rawGroup.isEmpty {
                var trimmed = rawGroup
                while let first = trimmed.first, isLeadingIconNoise(first.token, in: trimmed, lineH: lineH) {
                    trimmed.removeFirst()
                }
                while let last = trimmed.last, isTrailingIconNoise(last.token, in: trimmed) {
                    trimmed.removeLast()
                }
                guard !trimmed.isEmpty else { continue }
                // Restore logical RTL reading order for Arabic/Hebrew lines whose tokens arrived in visual LTR order (e.g. Tesseract TSV).
                let isRTL = trimmed.contains { $0.token.text.unicodeScalars.contains { (0x0590...0x06FF).contains($0.value) || (0x0750...0x077F).contains($0.value) } }
                let ordered = (isRTL && trimmed.count >= 2 && trimmed[0].token.boundingBox.minX < trimmed[trimmed.count - 1].token.boundingBox.minX)
                    ? Array(trimmed.reversed()) : trimmed
                var text = ordered[0].token.text, box = ordered[0].token.boundingBox
                for entry in ordered.dropFirst() {
                    let tok = entry.token
                    let sep = (text.last?.isSpacelessCJK == true || tok.text.first?.isSpacelessCJK == true) ? "" : " "
                    text += sep + tok.text; box = box.union(tok.boundingBox)
                }
                let hadTrailingTrim = trimmed.last?.trimmedRight == true
                let refined = CGRect(x: box.minX, y: min(box.minY, frag.boundingBox.minY),
                                     width: box.width, height: max(box.height, frag.boundingBox.height))
                out.append(RecognizedTextLine(text: text, boundingBox: refined,
                                              tokens: ordered.map(\.token), trimmedTrailingIcon: hadTrailingTrim,
                                              confidence: frag.confidence))
            }
        }
        return out
    }

    private static func cleanGluedToken(_ tok: RecognizedTextToken) -> (token: RecognizedTextToken, trimmedRight: Bool)? {
        let raw = tok.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty, !isIconHallucinationToken(raw) else { return nil }
        // Short 1–3 char tokens containing an explicit Unicode symbol (e.g. "v•", "•e", "♥·", "①") are icon separators.
        if raw.count <= 3 && raw.contains(where: { isUniversalIconSymbol($0) && $0 != "…" && $0 != "『" && $0 != "』" && $0 != "「" && $0 != "」" }) { return nil }
        var s = raw
        var trimmedRight = false
        while let f = s.first, isUniversalIconSymbol(f) { s.removeFirst() }
        while let l = s.last, isUniversalIconSymbol(l) && l != "…" { s.removeLast(); trimmedRight = true }
        // Split glued CJK-comma/bullet icon tails such as "Turbo、O" or "Turbo,O".
        if let sepIdx = s.firstIndex(where: { $0 == "、" || $0 == "，" || $0 == "•" || $0 == "·" }) {
            let head = String(s[..<sepIdx]).trimmingCharacters(in: .whitespaces)
            let tail = String(s[s.index(after: sepIdx)...]).trimmingCharacters(in: .whitespaces)
            let headASCII = head.unicodeScalars.filter { (0x41...0x5A).contains($0.value) || (0x61...0x7A).contains($0.value) }.count
            if headASCII >= 2 && tail.count <= 2 && !tail.contains(where: { $0.isCJKLike }) {
                s = head; trimmedRight = true
            }
        }
        // Strip single stray icon letter glued right after a percentage (e.g. "56.7%G").
        if s.count >= 3, let pctIdx = s.firstIndex(of: "%") {
            let afterPct = s[s.index(after: pctIdx)...]
            if afterPct.count == 1, let ch = afterPct.first, ch.isASCII && ch.isLetter {
                s = String(s[...pctIdx]); trimmedRight = true
            }
        }
        s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, !isIconHallucinationToken(s) else { return nil }
        return (RecognizedTextToken(text: s, boundingBox: tok.boundingBox), trimmedRight)
    }

    private static func isLeadingIconNoise(
        _ tok: RecognizedTextToken,
        in group: [(token: RecognizedTextToken, trimmedRight: Bool)],
        lineH: CGFloat
    ) -> Bool {
        let t = tok.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if isIconHallucinationToken(t) { return true }
        guard group.count >= 2 else { return false }
        let rest = group.dropFirst().map(\.token.text)
        let restHasCJK = rest.contains { $0.contains(where: { $0.isCJKLike }) }
        // 1. Single isolated CJK ideograph glued in front of pure Latin text (e.g. "菲 Powertools", "日 4 3mago").
        //    Do NOT strip Japanese Kana or Korean Hangul single-char words (e.g. "の Settings", "새 Window").
        if t.count == 1, t.first?.isCJKIdeographChar == true, !restHasCJK, !commonChineseLeadWords.contains(t) {
            return true
        }
        // 2. Single isolated ASCII icon char before a real word (e.g. "Q Turbo", "0 Turbo", "G 172.6"),
        //    or an anomalously wide 1–2 char token spanning multiple icon buttons (e.g. "『4", "4B", "4").
        if t.count <= 2 && t.allSatisfy({ $0.isASCII && ($0.isNumber || $0.isLetter || ".,·•…".contains($0)) }) {
            let avgCharW = tok.boundingBox.width / CGFloat(max(t.count, 1))
            if avgCharW > lineH * 1.15 { return true }
        }
        if t.count == 1, let ch = t.first, ch.isASCII {
            let nextText = group[1].token.text
            if ch.isNumber {
                return tok.boundingBox.width > lineH * 1.15 || t == "0"
            }
            if ch.isLetter {
                let isRealEnglishLead = (t == "I" || t == "A" || t == "a") && (nextText.first?.isLowercase == true)
                return !isRealEnglishLead
            }
        }
        return false
    }

    private static func isTrailingIconNoise(
        _ tok: RecognizedTextToken,
        in group: [(token: RecognizedTextToken, trimmedRight: Bool)]
    ) -> Bool {
        let t = tok.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if isIconHallucinationToken(t) { return true }
        guard group.count >= 2 else { return false }
        // Single isolated lowercase letter at the very end (e.g. mic icon misread as "e" in "Q Turbo、O e").
        if t.count == 1, let ch = t.first, ch.isASCII, ch.isLowercase {
            return true
        }
        return false
    }

    private static func isIconHallucinationToken(_ raw: String) -> Bool {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return true }
        return t.allSatisfy(isUniversalIconSymbol)
    }

    fileprivate static func readingOrderLines(_ fragments: [RecognizedTextLine]) -> [RecognizedTextLine] {
        let sorted = fragments.sorted {
            $0.boundingBox.midY != $1.boundingBox.midY ? $0.boundingBox.midY > $1.boundingBox.midY : $0.boundingBox.minX < $1.boundingBox.minX
        }
        var rows: [[RecognizedTextLine]] = []
        for frag in sorted {
            let b = frag.boundingBox
            var bestIdx: Int?
            var bestDist = CGFloat.greatestFiniteMagnitude
            for idx in stride(from: rows.count - 1, through: 0, by: -1) {
                let ref = rows[idx][0].boundingBox
                let h = min(b.height, ref.height)
                if ref.midY - b.midY > max(b.height, ref.height) * 2 { break }
                let overlap = min(b.maxY, ref.maxY) - max(b.minY, ref.minY)
                let dist = abs(b.midY - ref.midY)
                if h > 0, overlap >= h * 0.5, dist <= h * 0.5, dist < bestDist { bestDist = dist; bestIdx = idx }
            }
            if let bestIdx { rows[bestIdx].append(frag) } else { rows.append([frag]) }
        }
        return rows.map { row in
            let ord = row.sorted { $0.boundingBox.minX < $1.boundingBox.minX }
            var text = ord[0].text, box = ord[0].boundingBox
            for i in ord.indices.dropFirst() {
                let prev = ord[i - 1], cur = ord[i]
                let cw = max(prev.boundingBox.width / CGFloat(max(prev.text.count, 1)), cur.boundingBox.width / CGFloat(max(cur.text.count, 1)))
                text += (cur.boundingBox.minX - prev.boundingBox.maxX > cw * 3 ? "\t" : " ") + cur.text
                box = box.union(cur.boundingBox)
            }
            let minConf = ord.map(\.confidence).min() ?? 1.0
            return RecognizedTextLine(text: text, boundingBox: box, tokens: ord.flatMap(\.tokens), confidence: minConf)
        }
    }

    private static func tokens(in raw: String, range: Range<String.Index>, candidate: VNRecognizedText) -> [RecognizedTextToken] {
        var out: [RecognizedTextToken] = []
        var i = range.lowerBound
        while i < range.upperBound {
            if raw[i].isWhitespace { i = raw.index(after: i); continue }
            let start = i
            if raw[i].isSpacelessCJK { i = raw.index(after: i) }
            else {
                repeat { i = raw.index(after: i) } while i < range.upperBound && !raw[i].isWhitespace && !raw[i].isSpacelessCJK
            }
            guard let obs = try? candidate.boundingBox(for: start..<i) else { continue }
            let t = String(raw[start..<i]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty { out.append(RecognizedTextToken(text: t, boundingBox: obs.boundingBox)) }
        }
        return out
    }
}

private extension Character {
    /// Chinese/Japanese/Thai scripts without inter-word spaces (Korean Hangul uses spaces between words).
    var isSpacelessCJK: Bool {
        unicodeScalars.contains { s in
            switch s.value {
            case 0x0E00...0x0E7F, 0x3040...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF: return true
            default: return false
            }
        }
    }

    var isThaiChar: Bool {
        unicodeScalars.contains { (0x0E00...0x0E7F).contains($0.value) }
    }

    var isCJKLike: Bool {
        unicodeScalars.contains { s in
            switch s.value {
            case 0x3040...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xAC00...0xD7AF, 0xF900...0xFAFF: return true
            default: return false
            }
        }
    }

    var isCJKIdeographChar: Bool {
        unicodeScalars.contains { s in
            switch s.value {
            case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF: return true
            default: return false
            }
        }
    }
}

/// Zero-dependency, reflection-free binary IPC protocol for `--ocr-worker` over anonymous pipes.
enum OCRWorkerWire {
    static let requestMagic: UInt32 = 0x5758_4F31   // "WXO1"
    static let responseMagic: UInt32 = 0x5758_5231  // "WXR1"

    struct RequestHeader {
        let width: UInt32
        let height: UInt32
        let flags: UInt32
    }

    static func waitReadable(fd: Int32, timeoutMs: Int32) -> Bool {
        waitReadable(fd: fd, deadline: .now() + .milliseconds(Int(timeoutMs)))
    }

    static func waitReadable(fd: Int32, deadline: DispatchTime) -> Bool {
        wait(fd: fd, events: Int16(POLLIN), deadline: deadline)
    }

    private static func wait(fd: Int32, events: Int16, deadline: DispatchTime) -> Bool {
        while true {
            let now = DispatchTime.now().uptimeNanoseconds
            guard now < deadline.uptimeNanoseconds else { return false }
            let remaining = deadline.uptimeNanoseconds - now
            let ms = Int32(clamping: remaining / 1_000_000 + 1)
            var pfd = pollfd(fd: fd, events: events, revents: 0)
            let rc = Darwin.poll(&pfd, 1, ms)
            if rc > 0 { return (pfd.revents & events) != 0 }
            if rc == 0 || errno != EINTR { return false }
        }
    }

    static func writeAll(fd: Int32, bytes: UnsafeRawPointer, count: Int, deadline: DispatchTime? = nil) -> Bool {
        var offset = 0
        while offset < count {
            if let deadline, !wait(fd: fd, events: Int16(POLLOUT), deadline: deadline) { return false }
            let n = Darwin.write(fd, bytes.advanced(by: offset), count - offset)
            if n > 0 { offset += n; continue }
            if n < 0 && (errno == EINTR || (deadline != nil && errno == EAGAIN)) { continue }
            return false
        }
        return true
    }

    static func readExact(fd: Int32, buffer: UnsafeMutableRawPointer, count: Int, deadline: DispatchTime? = nil) -> Bool {
        var offset = 0
        while offset < count {
            if let deadline, !waitReadable(fd: fd, deadline: deadline) { return false }
            let n = Darwin.read(fd, buffer.advanced(by: offset), count - offset)
            if n > 0 { offset += n; continue }
            if n < 0 && (errno == EINTR || (deadline != nil && errno == EAGAIN)) { continue }
            return false
        }
        return true
    }

    static func writeRequestHeader(fd: Int32, width: UInt32, height: UInt32, flags: UInt32, deadline: DispatchTime? = nil) -> Bool {
        let hdr = [requestMagic.littleEndian, width.littleEndian, height.littleEndian, flags.littleEndian]
        return hdr.withUnsafeBytes { buf in
            guard let base = buf.baseAddress else { return false }
            return writeAll(fd: fd, bytes: base, count: 16, deadline: deadline)
        }
    }

    static func readRequestHeader(fd: Int32) -> RequestHeader? {
        var hdr = [UInt32](repeating: 0, count: 4)
        let ok = hdr.withUnsafeMutableBytes { buf -> Bool in
            guard let base = buf.baseAddress else { return false }
            return readExact(fd: fd, buffer: base, count: 16)
        }
        guard ok, UInt32(littleEndian: hdr[0]) == requestMagic else { return nil }
        return RequestHeader(width: UInt32(littleEndian: hdr[1]),
                             height: UInt32(littleEndian: hdr[2]),
                             flags: UInt32(littleEndian: hdr[3]))
    }

    static func writeResponse(fd: Int32, status: UInt32, lines: [RecognizedTextLine]) -> Bool {
        let payload = encodeLines(lines)
        let hdr = [responseMagic.littleEndian, status.littleEndian, UInt32(payload.count).littleEndian]
        let wroteHdr = hdr.withUnsafeBytes { buf -> Bool in
            guard let base = buf.baseAddress else { return false }
            return writeAll(fd: fd, bytes: base, count: 12)
        }
        guard wroteHdr else { return false }
        if payload.isEmpty { return true }
        return payload.withUnsafeBytes { buf -> Bool in
            guard let base = buf.baseAddress else { return false }
            return writeAll(fd: fd, bytes: base, count: payload.count)
        }
    }

    static func readResponse(fd: Int32, deadline: DispatchTime? = nil) -> (status: UInt32, lines: [RecognizedTextLine])? {
        var hdr = [UInt32](repeating: 0, count: 3)
        let ok = hdr.withUnsafeMutableBytes { buf -> Bool in
            guard let base = buf.baseAddress else { return false }
            return readExact(fd: fd, buffer: base, count: 12, deadline: deadline)
        }
        guard ok, UInt32(littleEndian: hdr[0]) == responseMagic else { return nil }
        let status = UInt32(littleEndian: hdr[1])
        let len = Int(UInt32(littleEndian: hdr[2]))
        guard len >= 0, len <= 32 * 1024 * 1024 else { return nil }
        var payload = Data(count: len)
        if len > 0 {
            let readOK = payload.withUnsafeMutableBytes { buf -> Bool in
                guard let base = buf.baseAddress else { return false }
                return readExact(fd: fd, buffer: base, count: len, deadline: deadline)
            }
            guard readOK else { return nil }
        }
        guard let lines = decodeLines(payload) else { return nil }
        return (status, lines)
    }

    static func encodeLines(_ lines: [RecognizedTextLine]) -> Data {
        var out = Data()
        appendUInt32(&out, UInt32(lines.count))
        for line in lines {
            appendString(&out, line.text)
            appendRect(&out, line.boundingBox)
            out.append(line.trimmedTrailingIcon ? 1 : 0)
            appendUInt32(&out, line.confidence.bitPattern)
            appendUInt32(&out, UInt32(line.tokens.count))
            for tok in line.tokens {
                appendString(&out, tok.text)
                appendRect(&out, tok.boundingBox)
            }
        }
        return out
    }

    static func decodeLines(_ data: Data) -> [RecognizedTextLine]? {
        if data.isEmpty { return [] }
        var cursor = 0
        guard let lineCount = readUInt32(data, &cursor) else { return nil }
        var lines: [RecognizedTextLine] = []
        lines.reserveCapacity(Int(min(lineCount, 4096)))
        for _ in 0..<lineCount {
            guard let text = readString(data, &cursor),
                  let box = readRect(data, &cursor),
                  cursor < data.count else { return nil }
            let trimmedRight = data[cursor] != 0
            cursor += 1
            guard let confBits = readUInt32(data, &cursor),
                  let tokCount = readUInt32(data, &cursor) else { return nil }
            let conf = Float(bitPattern: confBits)
            var tokens: [RecognizedTextToken] = []
            tokens.reserveCapacity(Int(min(tokCount, 2048)))
            for _ in 0..<tokCount {
                guard let tText = readString(data, &cursor),
                      let tBox = readRect(data, &cursor) else { return nil }
                tokens.append(RecognizedTextToken(text: tText, boundingBox: tBox))
            }
            lines.append(RecognizedTextLine(text: text, boundingBox: box, tokens: tokens, trimmedTrailingIcon: trimmedRight, confidence: conf))
        }
        return cursor == data.count ? lines : nil
    }

    private static func appendUInt32(_ d: inout Data, _ v: UInt32) {
        var le = v.littleEndian
        withUnsafeBytes(of: &le) { d.append(contentsOf: $0) }
    }

    private static func appendDouble(_ d: inout Data, _ v: Double) {
        var bits = v.bitPattern.littleEndian
        withUnsafeBytes(of: &bits) { d.append(contentsOf: $0) }
    }

    private static func appendRect(_ d: inout Data, _ r: CGRect) {
        appendDouble(&d, Double(r.origin.x)); appendDouble(&d, Double(r.origin.y))
        appendDouble(&d, Double(r.size.width)); appendDouble(&d, Double(r.size.height))
    }

    private static func appendString(_ d: inout Data, _ s: String) {
        let utf8 = Array(s.utf8)
        appendUInt32(&d, UInt32(utf8.count))
        d.append(contentsOf: utf8)
    }

    private static func readUInt32(_ d: Data, _ c: inout Int) -> UInt32? {
        guard c + 4 <= d.count else { return nil }
        var v: UInt32 = 0
        _ = withUnsafeMutableBytes(of: &v) { dst in d.copyBytes(to: dst, from: c..<(c + 4)) }
        c += 4
        return UInt32(littleEndian: v)
    }

    private static func readDouble(_ d: Data, _ c: inout Int) -> Double? {
        guard c + 8 <= d.count else { return nil }
        var bits: UInt64 = 0
        _ = withUnsafeMutableBytes(of: &bits) { dst in d.copyBytes(to: dst, from: c..<(c + 8)) }
        c += 8
        return Double(bitPattern: UInt64(littleEndian: bits))
    }

    private static func readRect(_ d: Data, _ c: inout Int) -> CGRect? {
        guard let x = readDouble(d, &c), let y = readDouble(d, &c),
              let w = readDouble(d, &c), let h = readDouble(d, &c) else { return nil }
        return CGRect(x: x, y: y, width: w, height: h)
    }

    private static func readString(_ d: Data, _ c: inout Int) -> String? {
        guard let len = readUInt32(d, &c), c + Int(len) <= d.count else { return nil }
        let slice = d[c..<(c + Int(len))]
        c += Int(len)
        return String(data: slice, encoding: .utf8)
    }
}
