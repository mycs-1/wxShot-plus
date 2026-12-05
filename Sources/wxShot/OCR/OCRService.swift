import AppKit
import CoreText
import Darwin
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

    init(text: String, boundingBox: CGRect, tokens: [RecognizedTextToken] = [], trimmedTrailingIcon: Bool = false) {
        self.text = text; self.boundingBox = boundingBox; self.tokens = tokens; self.trimmedTrailingIcon = trimmedTrailingIcon
    }
}

/// On-device Apple Vision OCR locked to Revision 2 (.accurate) to avoid macOS 27's
/// Revision 3 cross-resolution E5RT Code 13 stall (FB25403069), isolated in a short-lived
/// self-healing `--ocr-worker` subprocess so macOS `aneuserd` model-cache GC can never
/// permanently poison the long-lived menu-bar app process with E5RT Code 13.
enum OCRService {
    static let workerArg = "--ocr-worker"
    static var workerExecutableURL: URL?

    // Revision 2 officially supports zh-Hans, zh-Hant, en-US (ja-JP / ko-KR are Rev 3 only).
    private static let preferredLanguages = ["zh-Hans", "zh-Hant", "en-US"]
    private static let overlayLanguages = ["zh-Hans", "en-US"]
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

    /// Entry point for `--ocr-worker` child process (runs before NSApplication; zero WindowServer/Dock footprint).
    static func runWorkerMain() {
        _ = Darwin.signal(SIGPIPE, SIG_IGN)
        let inFD = STDIN_FILENO
        let outFD = STDOUT_FILENO
        // Exit cleanly after 45s idle (well before macOS aneuserd modelCacheGC poisons in-process E5RT).
        while OCRWorkerWire.waitReadable(fd: inFD, timeoutMs: 45_000) {
            guard let header = OCRWorkerWire.readRequestHeader(fd: inFD) else { break }
            let isPrewarm = (header.flags & 2) != 0
            let mergeRows = (header.flags & 1) != 0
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
                return recognizeInWorker(cgImage: cg, mergeRows: mergeRows)
            }
            if !OCRWorkerWire.writeResponse(fd: outFD, status: result.status, lines: result.lines) { break }
            // If Vision/E5RT returned an error, exit immediately so the next request gets a clean process.
            if result.status != 0 { break }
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

    static func rasterizeSRGBRGBA(_ cg: CGImage) -> (width: Int, height: Int, data: Data)? {
        let w = cg.width, h = cg.height
        let byteCount = w * h * 4
        guard w > 0, h > 0, w <= 16_384, h <= 16_384, byteCount > 0, byteCount <= 128 * 1024 * 1024,
              let cs = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        var data = Data(count: byteCount)
        let ok = data.withUnsafeMutableBytes { buf -> Bool in
            guard let base = buf.baseAddress,
                  let ctx = CGContext(data: base, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.interpolationQuality = .none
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
        // Extract thread-safe CGImage on the caller's thread (MainActor) BEFORE dispatching to ocrQueue,
        // avoiding concurrent NSImage access with NSImageView rendering in TextRecognitionPanel.
        guard let cg = image.cgImagePreservingBacking() ?? image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return []
        }
        if let exe = workerExecutableURL {
            guard let raw = rasterizeSRGBRGBA(cg) else { return [] }
            let token = supervisor.beginRealRequest()
            return (try? await AsyncDeadline.run(seconds: 25) {
                await withTaskCancellationHandler {
                    await withCheckedContinuation { cont in
                        ocrQueue.async {
                            defer { supervisor.endRealRequest() }
                            let lines = supervisor.recognize(
                                executableURL: exe, width: raw.width, height: raw.height,
                                rgbaData: raw.data, mergeRows: mergeRows, cancelToken: token
                            ) ?? RecognitionWork().recognize(cgImage: cg, mergeRows: mergeRows)
                            cont.resume(returning: lines)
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
    /// - Reuses a warm worker within idleTTL (40s) and maxAge (120s) for ~100ms latency.
    /// - If a reused worker returns an error, breaks its pipe, OR returns empty results
    ///   (covering macOS 27 E5RT Code 13 both when Vision throws and when Vision silently returns []),
    ///   kills the poisoned worker and retries once on a freshly spawned process.
    final class WorkerSupervisor: @unchecked Sendable {
        enum RoundTripOutcome {
            case ok([RecognizedTextLine])
            case workerFailed
        }

        final class CancelToken: @unchecked Sendable {
            private let lock = NSLock()
            private var _cancelled = false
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
        private var pendingRealRequests = 0
        private let idleTTL: TimeInterval = 40
        private let maxAge: TimeInterval = 120

        init() { _ = Darwin.signal(SIGPIPE, SIG_IGN) }

        func beginRealRequest() -> CancelToken {
            lock.withLock { pendingRealRequests += 1 }
            return CancelToken()
        }

        func endRealRequest() {
            lock.withLock { pendingRealRequests = max(0, pendingRealRequests - 1) }
        }

        func cancel(token: CancelToken) {
            token.markCancelled()
            // Terminate any active worker so a stuck readExact unblocks ocrQueue immediately.
            killCurrentWorker()
        }

        func shutdown() { killCurrentWorker() }

        func prewarmIfIdle(executableURL: URL) {
            let now = CFAbsoluteTimeGetCurrent()
            let skip: Bool = lock.withLock {
                if pendingRealRequests > 0 { return true }
                if let w = worker, w.process.isRunning,
                   now - w.lastUsedAt < idleTTL - 5, now - w.spawnedAt < maxAge - 30 {
                    return true
                }
                return false
            }
            guard !skip else { return }
            killCurrentWorker()
            guard let fresh = spawnWorker(executableURL: executableURL) else { return }
            let ok = sendPrewarm(to: fresh)
            if ok {
                fresh.lastUsedAt = CFAbsoluteTimeGetCurrent()
                fresh.hasRunVision = true
                lock.withLock { worker = fresh }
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
                let (active, wasReused) = acquireWorker(executableURL: executableURL)
                guard let active else { return (wasReused, .workerFailed) }
                let outcome = sendRecognize(to: active, width: width, height: height, rgbaData: rgbaData, mergeRows: mergeRows)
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

        private func acquireWorker(executableURL: URL) -> (LiveWorker?, Bool) {
            let now = CFAbsoluteTimeGetCurrent()
            let existing: LiveWorker? = lock.withLock {
                guard let w = worker else { return nil }
                if w.process.isRunning && (now - w.lastUsedAt) < idleTTL && (now - w.spawnedAt) < maxAge {
                    return w
                }
                worker = nil
                DispatchQueue.global(qos: .utility).async { Self.terminateStatic(w) }
                return nil
            }
            if let existing { return (existing, existing.hasRunVision) }
            guard let fresh = spawnWorker(executableURL: executableURL) else { return (nil, false) }
            lock.withLock { worker = fresh }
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
                try proc.run()
                // Close child-side pipe ends in parent immediately so child death yields immediate EOF.
                try? inPipe.fileHandleForReading.close()
                try? outPipe.fileHandleForWriting.close()
                let now = CFAbsoluteTimeGetCurrent()
                return LiveWorker(process: proc, stdinPipe: inPipe, stdoutPipe: outPipe, spawnedAt: now)
            } catch {
                return nil
            }
        }

        private func sendPrewarm(to w: LiveWorker) -> Bool {
            let inFD = w.stdinPipe.fileHandleForWriting.fileDescriptor
            let outFD = w.stdoutPipe.fileHandleForReading.fileDescriptor
            guard OCRWorkerWire.writeRequestHeader(fd: inFD, width: 0, height: 0, flags: 2),
                  let resp = OCRWorkerWire.readResponse(fd: outFD) else { return false }
            return resp.status == 0
        }

        private func sendRecognize(
            to w: LiveWorker, width: Int, height: Int, rgbaData: Data, mergeRows: Bool
        ) -> RoundTripOutcome {
            let inFD = w.stdinPipe.fileHandleForWriting.fileDescriptor
            let outFD = w.stdoutPipe.fileHandleForReading.fileDescriptor
            guard OCRWorkerWire.writeRequestHeader(fd: inFD, width: UInt32(width), height: UInt32(height), flags: mergeRows ? 1 : 0) else {
                return .workerFailed
            }
            let wrotePixels = rgbaData.withUnsafeBytes { buf -> Bool in
                guard let base = buf.baseAddress else { return false }
                return OCRWorkerWire.writeAll(fd: inFD, bytes: base, count: rgbaData.count)
            }
            guard wrotePixels, let resp = OCRWorkerWire.readResponse(fd: outFD), resp.status == 0 else {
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
            try? w.stdinPipe.fileHandleForWriting.close()
            if w.process.isRunning { w.process.terminate() }
            DispatchQueue.global(qos: .utility).async { w.process.waitUntilExit() }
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
            return RecognizedTextLine(text: text, boundingBox: obs.boundingBox, tokens: tokens(in: raw, range: range, candidate: cand))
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
            for rawTok in frag.tokens {
                guard let cleaned = cleanGluedToken(rawTok) else {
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
                var text = trimmed[0].token.text, box = trimmed[0].token.boundingBox
                for entry in trimmed.dropFirst() {
                    let tok = entry.token
                    let sep = (text.last?.isCJKLike == true || tok.text.first?.isCJKLike == true) ? "" : " "
                    text += sep + tok.text; box = box.union(tok.boundingBox)
                }
                let hadTrailingTrim = trimmed.last?.trimmedRight == true
                let refined = CGRect(x: box.minX, y: min(box.minY, frag.boundingBox.minY),
                                     width: box.width, height: max(box.height, frag.boundingBox.height))
                out.append(RecognizedTextLine(text: text, boundingBox: refined,
                                              tokens: trimmed.map(\.token), trimmedTrailingIcon: hadTrailingTrim))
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
        // 1. Single isolated CJK character glued in front of pure Latin text (e.g. "菲 Powertools", "日 4 3mago").
        if t.count == 1, t.first?.isCJKLike == true, !restHasCJK, !commonChineseLeadWords.contains(t) {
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
        if t.isEmpty || t == "I" { return true }
        return t.allSatisfy(isUniversalIconSymbol)
    }

    private static func readingOrderLines(_ fragments: [RecognizedTextLine]) -> [RecognizedTextLine] {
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
            return RecognizedTextLine(text: text, boundingBox: box, tokens: ord.flatMap(\.tokens))
        }
    }

    private static func tokens(in raw: String, range: Range<String.Index>, candidate: VNRecognizedText) -> [RecognizedTextToken] {
        var out: [RecognizedTextToken] = []
        var i = range.lowerBound
        while i < range.upperBound {
            if raw[i].isWhitespace { i = raw.index(after: i); continue }
            let start = i
            if raw[i].isCJKLike { i = raw.index(after: i) }
            else {
                repeat { i = raw.index(after: i) } while i < range.upperBound && !raw[i].isWhitespace && !raw[i].isCJKLike
            }
            guard let obs = try? candidate.boundingBox(for: start..<i) else { continue }
            let t = String(raw[start..<i]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty { out.append(RecognizedTextToken(text: t, boundingBox: obs.boundingBox)) }
        }
        return out
    }
}

private extension Character {
    var isCJKLike: Bool {
        unicodeScalars.contains { s in
            switch s.value {
            case 0x3040...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xAC00...0xD7AF, 0xF900...0xFAFF: return true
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
        let deadline = CFAbsoluteTimeGetCurrent() + Double(timeoutMs) / 1000.0
        while true {
            let remMs = Int32(max(0, ceil((deadline - CFAbsoluteTimeGetCurrent()) * 1000.0)))
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let rc = Darwin.poll(&pfd, 1, remMs)
            if rc > 0 { return (pfd.revents & Int16(POLLIN)) != 0 }
            if rc == 0 { return false }
            if errno == EINTR { continue }
            return false
        }
    }

    static func writeAll(fd: Int32, bytes: UnsafeRawPointer, count: Int) -> Bool {
        var offset = 0
        while offset < count {
            let n = Darwin.write(fd, bytes.advanced(by: offset), count - offset)
            if n > 0 { offset += n; continue }
            if n < 0 && errno == EINTR { continue }
            return false
        }
        return true
    }

    static func readExact(fd: Int32, buffer: UnsafeMutableRawPointer, count: Int) -> Bool {
        var offset = 0
        while offset < count {
            let n = Darwin.read(fd, buffer.advanced(by: offset), count - offset)
            if n > 0 { offset += n; continue }
            if n < 0 && errno == EINTR { continue }
            return false
        }
        return true
    }

    static func writeRequestHeader(fd: Int32, width: UInt32, height: UInt32, flags: UInt32) -> Bool {
        let hdr = [requestMagic.littleEndian, width.littleEndian, height.littleEndian, flags.littleEndian]
        return hdr.withUnsafeBytes { buf in
            guard let base = buf.baseAddress else { return false }
            return writeAll(fd: fd, bytes: base, count: 16)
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

    static func readResponse(fd: Int32) -> (status: UInt32, lines: [RecognizedTextLine])? {
        var hdr = [UInt32](repeating: 0, count: 3)
        let ok = hdr.withUnsafeMutableBytes { buf -> Bool in
            guard let base = buf.baseAddress else { return false }
            return readExact(fd: fd, buffer: base, count: 12)
        }
        guard ok, UInt32(littleEndian: hdr[0]) == responseMagic else { return nil }
        let status = UInt32(littleEndian: hdr[1])
        let len = Int(UInt32(littleEndian: hdr[2]))
        guard len >= 0, len <= 32 * 1024 * 1024 else { return nil }
        var payload = Data(count: len)
        if len > 0 {
            let readOK = payload.withUnsafeMutableBytes { buf -> Bool in
                guard let base = buf.baseAddress else { return false }
                return readExact(fd: fd, buffer: base, count: len)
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
            guard let tokCount = readUInt32(data, &cursor) else { return nil }
            var tokens: [RecognizedTextToken] = []
            tokens.reserveCapacity(Int(min(tokCount, 2048)))
            for _ in 0..<tokCount {
                guard let tText = readString(data, &cursor),
                      let tBox = readRect(data, &cursor) else { return nil }
                tokens.append(RecognizedTextToken(text: tText, boundingBox: tBox))
            }
            lines.append(RecognizedTextLine(text: text, boundingBox: box, tokens: tokens, trimmedTrailingIcon: trimmedRight))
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
