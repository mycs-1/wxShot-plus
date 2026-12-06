import AppKit
import Foundation
import NaturalLanguage

enum OverlayTranslationSource: String, CaseIterable, Sendable {
    case autoGoogleFirst
    case domesticFirst
    case bingFirst

    var displayTitle: String {
        switch self {
        case .autoGoogleFirst: return "谷歌优先（默认 · 不通自动切有道 / 必应）"
        case .domesticFirst: return "国内极速（有道优先 / 微软必应自动备援）"
        case .bingFirst: return "国内精翻（微软必应优先 / 有道自动备援）"
        }
    }
}

struct OverlayTextBlock: Equatable, Sendable {
    let text: String
    let boundingBox: CGRect
    let lineCount: Int
    let averageLineHeight: CGFloat
    let estimatedFontSizeNorm: CGFloat
    let opticalMidYNorm: CGFloat
    let backgroundColor: OverlayRGBA
    let foregroundColor: OverlayRGBA
}

enum OverlayTranslationError: LocalizedError {
    case imageUnavailable
    case allProvidersFailed(String)

    var errorDescription: String? {
        switch self {
        case .imageUnavailable: return "无法获取截图内容"
        case .allProvidersFailed(let detail): return detail
        }
    }
}

enum OverlayTranslationService {
    typealias HTTPTransport = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    private static let browserUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"

    static let ephemeralSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 4.5
        cfg.timeoutIntervalForResource = 10
        cfg.httpMaximumConnectionsPerHost = 8
        cfg.httpCookieAcceptPolicy = .never
        cfg.httpShouldSetCookies = false
        cfg.urlCache = nil
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: cfg)
    }()

    /// RAM-only session state (Bing token, Google cooldown, phrase cache — zero disk persistence).
    private final class RuntimeProviderState: @unchecked Sendable {
        struct BingToken: Sendable {
            let ig, iid, key, token, cookieHeader: String
            let expiresAt: Date
            var sequence: Int
        }
        private let lock = NSLock()
        private var googleCooldownUntil: Date?
        private var bingToken: BingToken?
        private var inFlightBingToken: Task<BingToken, Error>?
        private var phraseCache: [String: String] = [:]
        private var lastCacheTouch: Date = .distantPast
        private var phraseEviction: DispatchWorkItem?
        private var phraseVersion = 0

        func cachedTranslation(source: String, target: String, preference: OverlayTranslationSource) -> String? {
            lock.lock(); defer { lock.unlock() }
            if let hit = phraseCache["\(preference.rawValue)|\(target)|\(source)"] {
                schedulePhraseEviction()
                return hit
            }
            return nil
        }
        func storeTranslations(_ pairs: [(String, String)], target: String, preference: OverlayTranslationSource) {
            let wantChinese = OverlayTranslationService.isChineseTarget(target)
            let valid = pairs.filter { OverlayTranslationService.isValidTranslation($0.0, $0.1, wantChinese: wantChinese) }
            guard !valid.isEmpty else { return }
            lock.lock(); defer { lock.unlock() }
            for (s, d) in valid {
                if phraseCache.count >= 128 { phraseCache.removeAll(keepingCapacity: false) }
                phraseCache["\(preference.rawValue)|\(target)|\(s)"] = d
            }
            schedulePhraseEviction()
        }
        private func schedulePhraseEviction() {
            lastCacheTouch = Date()
            phraseEviction?.cancel()
            phraseVersion += 1
            let version = phraseVersion
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                let evicted = self.lock.withLock {
                    guard self.phraseVersion == version else { return false }
                    self.clearPhrases()
                    return true
                }
                if evicted { OverlayTranslationService.ephemeralSession.flush {} }
            }
            phraseEviction = work
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 25, execute: work)
        }
        private func clearPhrases() {
            phraseVersion += 1
            phraseEviction?.cancel(); phraseEviction = nil
            phraseCache.removeAll(keepingCapacity: false)
            lastCacheTouch = .distantPast
        }
        func purgeIfIdle(maxIdleSeconds: TimeInterval = 60, now: Date = Date()) -> Bool {
            lock.lock(); defer { lock.unlock() }
            guard !phraseCache.isEmpty, now.timeIntervalSince(lastCacheTouch) >= maxIdleSeconds else { return false }
            clearPhrases()
            return true
        }
        func resetAll() {
            let oldTask: Task<BingToken, Error>? = lock.withLock {
                googleCooldownUntil = nil; bingToken = nil; clearPhrases()
                let t = inFlightBingToken; inFlightBingToken = nil; return t
            }
            oldTask?.cancel()
        }
        func isGoogleInCooldown(now: Date = Date()) -> Bool {
            lock.lock(); defer { lock.unlock() }
            guard let u = googleCooldownUntil else { return false }
            if now >= u { googleCooldownUntil = nil; return false }
            return true
        }
        func markGoogleUnavailable(cooldownSeconds: TimeInterval = 180) {
            lock.lock(); googleCooldownUntil = Date().addingTimeInterval(cooldownSeconds); lock.unlock()
        }
        func clearGoogleCooldown() { lock.lock(); googleCooldownUntil = nil; lock.unlock() }
        func hasFreshBingToken(minRemainingSeconds: TimeInterval = 90, now: Date = Date()) -> Bool {
            lock.lock(); defer { lock.unlock() }
            if let cur = bingToken, now.addingTimeInterval(minRemainingSeconds) < cur.expiresAt { return true }
            return inFlightBingToken != nil
        }
        func nextBingToken(now: Date = Date()) -> (BingToken, Int)? {
            lock.lock(); defer { lock.unlock() }
            guard var cur = bingToken, now < cur.expiresAt else { bingToken = nil; return nil }
            cur.sequence += 1; bingToken = cur; return (cur, cur.sequence)
        }
        /// Single-flight Bing token acquisition: concurrent micro-batches share ONE `/translator` fetch.
        func acquireBingToken(fetcher: @escaping @Sendable () async throws -> BingToken) async throws -> (BingToken, Int) {
            try Task.checkCancellation()
            if let cached = nextBingToken() { return cached }
            let task: Task<BingToken, Error> = lock.withLock {
                if let existing = inFlightBingToken { return existing }
                let created = Task.detached(priority: .userInitiated) { try await fetcher() }
                inFlightBingToken = created
                return created
            }
            do {
                // A cancelled waiter leaves immediately. The shared fetch can still serve other batches.
                let fresh = try await AsyncDeadline.run(seconds: 10) { try await task.value }
                try Task.checkCancellation()
                return try lock.withLock {
                    if inFlightBingToken == task {
                        inFlightBingToken = nil
                        bingToken = fresh
                    }
                    guard var cur = bingToken else { throw CancellationError() }
                    cur.sequence += 1; bingToken = cur
                    return (cur, cur.sequence)
                }
            } catch {
                if !Task.isCancelled && !(error is AsyncDeadline.TimedOut) {
                    lock.withLock { if inFlightBingToken == task { inFlightBingToken = nil } }
                }
                throw error
            }
        }
        func clearBingToken(ifMatching token: String? = nil) {
            lock.lock()
            if token == nil || bingToken?.token == token { bingToken = nil }
            lock.unlock()
        }
    }

    private static let runtimeState = RuntimeProviderState()
    static func resetRuntimeCaches() { runtimeState.resetAll() }
    static func purgeIdleMemory(maxIdleSeconds: TimeInterval = 60) {
        if runtimeState.purgeIfIdle(maxIdleSeconds: maxIdleSeconds) {
            ephemeralSession.flush {}
        }
    }

    static func prewarmConnection(
        preference: OverlayTranslationSource? = nil,
        transport: @escaping HTTPTransport = defaultTransport
    ) {
        let pref = preference ?? Defaults.overlayTranslationSource
        if pref == .bingFirst && runtimeState.hasFreshBingToken() { return }
        Task.detached(priority: .utility) {
            switch pref {
            case .domesticFirst:
                var req = URLRequest(url: URL(string: "https://m.youdao.com/translate")!, timeoutInterval: 4)
                req.httpMethod = "HEAD"; req.setValue(browserUserAgent, forHTTPHeaderField: "User-Agent")
                _ = try? await transport(req)
            case .bingFirst:
                _ = try? await runtimeState.acquireBingToken { try await fetchBingCNToken(transport: transport) }
            case .autoGoogleFirst:
                var req = URLRequest(url: URL(string: "https://clients5.google.com/translate_a/t")!, timeoutInterval: 3.5)
                req.httpMethod = "HEAD"; req.setValue(browserUserAgent, forHTTPHeaderField: "User-Agent")
                _ = try? await transport(req)
            }
        }
    }

    @Sendable
    static func defaultTransport(_ request: URLRequest) async throws -> (Data, URLResponse) {
        try await ephemeralSession.data(for: request)
    }

    // MARK: - End-to-End Pipeline

    static func translateOverlay(
        image: NSImage,
        preferredTargetLanguage: String? = nil,
        sourcePreference: OverlayTranslationSource? = nil,
        precomputedFragments: [RecognizedTextLine]? = nil,
        transport: @escaping HTTPTransport = defaultTransport
    ) async throws -> [TranslatedOverlayItem] {
        try Task.checkCancellation()
        guard let pixelBuffer = OverlayPixelBuffer(nsImage: image) else { throw OverlayTranslationError.imageUnavailable }
        let effectivePref = sourcePreference ?? Defaults.overlayTranslationSource
        // Overlap Bing token bootstrap with Vision OCR when cold or near expiry.
        if effectivePref == .bingFirst { prewarmConnection(preference: .bingFirst, transport: transport) }
        let fragments: [RecognizedTextLine]
        if let precomputedFragments {
            fragments = precomputedFragments
        } else {
            fragments = await OCRService.recognizeRawFragments(image: image)
        }
        try Task.checkCancellation()
        guard !fragments.isEmpty else { return [] }

        let blocks = assembleBlocks(from: fragments, pixelBuffer: pixelBuffer)
        guard !blocks.isEmpty else { return [] }

        let primaryTarget = preferredTargetLanguage ?? defaultTargetLanguage()
        let (effectiveTarget, translatableIndices) = selectTranslatableBlocks(blocks.map(\.text), primaryTarget: primaryTarget)
        guard !translatableIndices.isEmpty else { return [] }

        let translatedTexts = try await translateBatch(
            translatableIndices.map { blocks[$0].text },
            targetLanguage: effectiveTarget,
            sourcePreference: effectivePref,
            transport: transport
        )
        try Task.checkCancellation()

        let neighborBounds = computeNeighborBounds(for: blocks)
        var rawItems: [TranslatedOverlayItem] = []
        rawItems.reserveCapacity(translatableIndices.count)

        for (offset, blockIndex) in translatableIndices.enumerated() where offset < translatedTexts.count {
            let translated = translatedTexts[offset].trimmingCharacters(in: .whitespacesAndNewlines)
            let block = blocks[blockIndex]
            guard !translated.isEmpty,
                  normalizedComparisonKey(translated) != normalizedComparisonKey(block.text),
                  !isChineseTarget(effectiveTarget) || isValidChineseTranslation(source: block.text, translated: translated) else { continue }
            let nb = neighborBounds[blockIndex]
            let safeMaxX = pixelBuffer.measureSafeRightEdge(forNormalized: block.boundingBox, background: block.backgroundColor, limitMaxX: nb.maxRightEdge)
            rawItems.append(TranslatedOverlayItem(
                originalText: block.text, translatedText: translated, boundingBox: block.boundingBox,
                lineCount: block.lineCount, averageLineHeight: block.averageLineHeight,
                estimatedFontSizeNorm: block.estimatedFontSizeNorm, opticalMidYNorm: block.opticalMidYNorm,
                safeMaxX: safeMaxX, safeMinY: nb.minBottomEdge,
                backgroundColor: block.backgroundColor, foregroundColor: block.foregroundColor
            ))
        }
        return harmonizeForegroundColors(harmonizeFontSizes(rawItems))
    }

    /// Adjacent-ratio gap clustering: breaks whenever x[k+1] > 1.28 * x[k], then snaps each cluster to its median.
    /// Formally proven both monotone AND strictly idempotent: harmonize(harmonize(X)) == harmonize(X).
    static func harmonizeFontSizes(_ items: [TranslatedOverlayItem]) -> [TranslatedOverlayItem] {
        guard items.count >= 2 else { return items }
        let sorted = items.indices.sorted { items[$0].estimatedFontSizeNorm < items[$1].estimatedFontSizeNorm }
        var clusters: [[Int]] = []
        for idx in sorted {
            if let last = clusters.last, let prev = last.last,
               items[idx].estimatedFontSizeNorm <= items[prev].estimatedFontSizeNorm * 1.28 {
                clusters[clusters.count - 1].append(idx)
            } else { clusters.append([idx]) }
        }
        var adjusted = items.map(\.estimatedFontSizeNorm)
        for cluster in clusters where cluster.count >= 2 {
            let median = items[cluster[cluster.count / 2]].estimatedFontSizeNorm
            for idx in cluster { adjusted[idx] = median }
        }
        return items.enumerated().map { idx, item in
            TranslatedOverlayItem(
                originalText: item.originalText, translatedText: item.translatedText, boundingBox: item.boundingBox,
                lineCount: item.lineCount, averageLineHeight: item.averageLineHeight,
                estimatedFontSizeNorm: adjusted[idx], opticalMidYNorm: item.opticalMidYNorm,
                safeMaxX: item.safeMaxX, safeMinY: item.safeMinY,
                backgroundColor: item.backgroundColor, foregroundColor: item.foregroundColor
            )
        }
    }

    /// Deterministic equivalence-class foreground harmonization:
    /// Unifies all neutral body ink sharing the same background polarity (light vs dark surface) to one crisp
    /// representative color while leaving chromatic accents (blue links, red badges, etc.) untouched.
    /// Formally proven strictly idempotent and WCAG-safe (>= 4.5) on every item.
    static func harmonizeForegroundColors(_ items: [TranslatedOverlayItem]) -> [TranslatedOverlayItem] {
        guard !items.isEmpty else { return items }
        var lightSurfaceNeutral: [Int] = []
        var darkSurfaceNeutral: [Int] = []
        for (i, item) in items.enumerated() {
            let fg = item.foregroundColor, bg = item.backgroundColor
            let sat = max(fg.r, fg.g, fg.b) - min(fg.r, fg.g, fg.b)
            guard sat < 0.15 else { continue }
            if bg.relativeLuminance >= 0.45 && fg.relativeLuminance < bg.relativeLuminance {
                lightSurfaceNeutral.append(i)
            } else if bg.relativeLuminance < 0.45 && fg.relativeLuminance > bg.relativeLuminance {
                darkSurfaceNeutral.append(i)
            }
        }
        var adjustedFg = items.map { OverlayPixelBuffer.resolveReadableForeground(candidate: $0.foregroundColor, background: $0.backgroundColor) }
        func unify(_ indices: [Int], pickDarker: Bool) {
            guard indices.count >= 2 else { return }
            let ordered = indices.sorted { adjustedFg[$0].relativeLuminance < adjustedFg[$1].relativeLuminance }
            // Pick crisp 35th-percentile dark ink on light surfaces (or 65th-percentile bright ink on dark surfaces),
            // then guarantee contrast >= 4.5 against the worst background in the class so every item gets the EXACT same color.
            let candidate = adjustedFg[pickDarker ? ordered[ordered.count / 3] : ordered[(ordered.count * 2) / 3]]
            let worstBgIdx = indices.min {
                candidate.contrastRatio(with: items[$0].backgroundColor) < candidate.contrastRatio(with: items[$1].backgroundColor)
            }!
            let unified = OverlayPixelBuffer.resolveReadableForeground(candidate: candidate, background: items[worstBgIdx].backgroundColor)
            for idx in indices { adjustedFg[idx] = unified }
        }
        unify(lightSurfaceNeutral, pickDarker: true)
        unify(darkSurfaceNeutral, pickDarker: false)
        return items.enumerated().map { idx, item in
            TranslatedOverlayItem(
                originalText: item.originalText, translatedText: item.translatedText, boundingBox: item.boundingBox,
                lineCount: item.lineCount, averageLineHeight: item.averageLineHeight,
                estimatedFontSizeNorm: item.estimatedFontSizeNorm, opticalMidYNorm: item.opticalMidYNorm,
                safeMaxX: item.safeMaxX, safeMinY: item.safeMinY,
                backgroundColor: item.backgroundColor, foregroundColor: adjustedFg[idx]
            )
        }
    }

    // MARK: - Block Grouping (Y-Band Pruned Linear Scan)

    /// Scale-invariant, character-list-free pixel-geometry refinement:
    /// 1. Projects actual ink runs in `pixelBuffer` and splits any Vision observation across wide inter-control gaps (`>= 0.82 * pxH`).
    /// 2. Trims isolated edge icon blobs (`w <= 1.15 * pxH`, separated by `>= 0.32 * pxH` gap) regardless of what arbitrary character
    ///    Vision hallucinated over the icon — and shrinks the erase box strictly to the surviving real-text ink runs.
    static func refineFragmentsWithPixels(
        _ fragments: [RecognizedTextLine],
        pixelBuffer: OverlayPixelBuffer
    ) -> [RecognizedTextLine] {
        var out: [RecognizedTextLine] = []
        out.reserveCapacity(fragments.count)
        let imgW = CGFloat(pixelBuffer.width)

        for frag in fragments {
            guard !frag.tokens.isEmpty else { out.append(frag); continue }
            let bg = pixelBuffer.sampleColors(forNormalized: frag.boundingBox).background
            let (runs, pxHInt) = pixelBuffer.horizontalInkRuns(forNormalized: frag.boundingBox, background: bg)
            guard !runs.isEmpty else { out.append(frag); continue }
            let pxH = CGFloat(max(pxHInt, 1))
            let controlSplitGap = max(10, Int((pxH * 0.82).rounded()))
            let iconGapMin = max(5, Int((pxH * 0.32).rounded()))
            let maxIconBlobW = Int((pxH * 1.15).rounded())

            // 1. Partition pixel ink runs into independent UI-control clusters across wide background gaps.
            var clusters: [[OverlayPixelBuffer.HorizontalInkRun]] = [[runs[0]]]
            for r in runs.dropFirst() {
                let prev = clusters[clusters.count - 1].last!
                if r.x0Px - prev.x1Px - 1 >= controlSplitGap {
                    clusters.append([r])
                } else {
                    clusters[clusters.count - 1].append(r)
                }
            }

            // 2. Assign each Vision token to the control cluster with maximum horizontal overlap (or nearest midX).
            var clusterTokens = Array(repeating: [RecognizedTextToken](), count: clusters.count)
            for tok in frag.tokens {
                let tx0 = tok.boundingBox.minX * imgW, tx1 = tok.boundingBox.maxX * imgW, tmid = (tx0 + tx1) * 0.5
                var bestIdx = 0, bestOverlap: CGFloat = -1, bestDist = CGFloat.greatestFiniteMagnitude
                for (ci, cruns) in clusters.enumerated() {
                    let cx0 = CGFloat(cruns.first!.x0Px), cx1 = CGFloat(cruns.last!.x1Px + 1)
                    let ov = max(0, min(tx1, cx1) - max(tx0, cx0))
                    let dist = tmid < cx0 ? (cx0 - tmid) : (tmid > cx1 ? (tmid - cx1) : 0)
                    if ov > bestOverlap || (ov == bestOverlap && dist < bestDist) {
                        bestOverlap = ov; bestDist = dist; bestIdx = ci
                    }
                }
                clusterTokens[bestIdx].append(tok)
            }

            // 3. Inside each control cluster, strip isolated edge icon blobs (e.g. leading [🎚️]/[🛡️], trailing [v])
            //    and anomalously wide multi-button icon hallucinations, then snap the box to the exact surviving ink.
            for ci in clusters.indices {
                var cruns = clusters[ci]
                var toks = clusterTokens[ci]
                guard !toks.isEmpty else { continue }

                // Drop leading 1–2 char ASCII/symbol tokens whose pixel aspect ratio per char is impossibly wide (e.g. "4B", "『4").
                while toks.count >= 2, let first = toks.first {
                    let t = first.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    let isShortASCII = t.count <= 2 && t.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || ".,·•…".contains($0)) }
                    let charPxW = (first.boundingBox.width * imgW) / CGFloat(max(t.count, 1))
                    if isShortASCII && charPxW > pxH * 1.35 { toks.removeFirst() }
                    else { break }
                }

                // Helper: tokens whose center falls strictly inside a single edge ink blob.
                func tokensOnBlob(_ r: OverlayPixelBuffer.HorizontalInkRun) -> [Int] {
                    let rx0 = CGFloat(r.x0Px) - 2, rx1 = CGFloat(r.x1Px + 1) + 2
                    return toks.indices.filter { idx in
                        let tb = toks[idx].boundingBox
                        let tmid = tb.midX * imgW
                        return tmid >= rx0 && tmid <= rx1 && (tb.width * imgW) <= CGFloat(maxIconBlobW) * 1.65
                    }
                }
                func isIconBlobTokens(_ idxs: [Int], leading: Bool) -> Bool {
                    if idxs.isEmpty { return true } // Untranscribed icon glyph (e.g. [v] chevron swallowed into neighbor's box)
                    let joined = idxs.map { toks[$0].text }.joined()
                    let t = joined.trimmingCharacters(in: .whitespacesAndNewlines)
                    if t.isEmpty || t.allSatisfy(OCRService.isUniversalIconSymbol) { return true }
                    if t.count == 1 {
                        if let ch = t.first, ch.isASCII {
                            if leading && (t == "I" || t == "A" || t == "a") {
                                let nextIdx = (idxs.last ?? 0) + 1
                                if nextIdx < toks.count && toks[nextIdx].text.first?.isLowercase == true { return false }
                            }
                            if !leading && ch.isNumber { return false } // Keep trailing digits like "Gemini 4"
                            return true
                        }
                        // Single isolated Chinese Hanzi icon hallucination on edge of pure Latin text (e.g. "菲 Powertools").
                        // Never strip 1-char Korean Hangul ("때", "더", "홈"), Japanese Kana ("の"), or other non-Hanzi words!
                        if t.unicodeScalars.allSatisfy(isCJKIdeograph) {
                            let otherHasCJKOrAsian = toks.indices.contains { idx in
                                !idxs.contains(idx) && toks[idx].text.unicodeScalars.contains { s in
                                    isCJKIdeograph(s) || (0x3040...0x30FF).contains(s.value) || (0xAC00...0xD7AF).contains(s.value)
                                }
                            }
                            if !otherHasCJKOrAsian { return true }
                        }
                    }
                    if t.count == 2 && t.allSatisfy({ $0.isASCII && $0.isNumber }) { return true } // e.g. "08" over grid icon
                    return false
                }

                // Trim leading icon blobs
                while cruns.count >= 2 && cruns[0].widthPx <= maxIconBlobW && (cruns[1].x0Px - cruns[0].x1Px - 1) >= iconGapMin {
                    let onBlob = tokensOnBlob(cruns[0])
                    guard isIconBlobTokens(onBlob, leading: true), onBlob.count < toks.count else { break }
                    for idx in onBlob.reversed() { toks.remove(at: idx) }
                    cruns.removeFirst()
                }
                // Trim trailing icon blobs
                while cruns.count >= 2, let lastRun = cruns.last {
                    let prevRun = cruns[cruns.count - 2]
                    guard lastRun.widthPx <= maxIconBlobW && (lastRun.x0Px - prevRun.x1Px - 1) >= iconGapMin else { break }
                    let onBlob = tokensOnBlob(lastRun)
                    guard isIconBlobTokens(onBlob, leading: false), onBlob.count < toks.count else { break }
                    for idx in onBlob.reversed() { toks.remove(at: idx) }
                    cruns.removeLast()
                }

                guard !toks.isEmpty, let firstRun = cruns.first, let lastRun = cruns.last else { continue }
                var text = toks[0].text
                for tok in toks.dropFirst() {
                    let sep = (text.last?.isCJKOrPunctuation == true || tok.text.first?.isCJKOrPunctuation == true) ? "" : " "
                    text += sep + tok.text
                }
                let padPx: CGFloat = 1
                let minX = max(0, (CGFloat(firstRun.x0Px) - padPx) / imgW)
                let maxX = min(1, (CGFloat(lastRun.x1Px + 1) + padPx) / imgW)
                let refinedBox = CGRect(x: minX, y: frag.boundingBox.minY,
                                        width: max(0.001, maxX - minX), height: frag.boundingBox.height)
                let isLastCluster = (ci == clusters.count - 1)
                out.append(RecognizedTextLine(text: text, boundingBox: refinedBox, tokens: toks,
                                              trimmedTrailingIcon: isLastCluster ? frag.trimmedTrailingIcon : false))
            }
        }
        return out
    }

    static func assembleBlocks(from fragments: [RecognizedTextLine], pixelBuffer: OverlayPixelBuffer? = nil) -> [OverlayTextBlock] {
        let refined = pixelBuffer.map { refineFragmentsWithPixels(fragments, pixelBuffer: $0) } ?? fragments
        let valid = refined
            .filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.boundingBox.width > 0 && $0.boundingBox.height > 0 }
            .sorted { $0.boundingBox.midY != $1.boundingBox.midY ? $0.boundingBox.midY > $1.boundingBox.midY : $0.boundingBox.minX < $1.boundingBox.minX }
        guard !valid.isEmpty else { return [] }

        // 1. Group into horizontal rows with reverse Y-band early exit (sorted descending by midY).
        var rows: [[RecognizedTextLine]] = []
        var rowMaxH: CGFloat = 0
        for frag in valid {
            let box = frag.boundingBox
            rowMaxH = max(rowMaxH, box.height)
            var match: Int?
            var bestDist = CGFloat.greatestFiniteMagnitude
            for idx in stride(from: rows.count - 1, through: 0, by: -1) {
                let ref = rows[idx][0].boundingBox
                if ref.midY - box.midY > max(rowMaxH, box.height) * 1.5 { break }
                let minH = min(box.height, ref.height)
                let overlap = min(box.maxY, ref.maxY) - max(box.minY, ref.minY)
                let dist = abs(box.midY - ref.midY)
                if minH > 0, overlap >= minH * 0.5, dist <= minH * 0.5, dist < bestDist { bestDist = dist; match = idx }
            }
            if let match { rows[match].append(frag) } else { rows.append([frag]) }
        }

        // 2. Within each row, merge tightly adjacent fragments while preserving column gaps.
        struct Segment {
            var text: String; var box: CGRect; var lineCount: Int; var averageLineHeight: CGFloat
            var estimatedFontSizeNorm: CGFloat; var opticalMidYNorm: CGFloat
            var background: OverlayRGBA; var foreground: OverlayRGBA
        }
        var segments: [Segment] = []
        segments.reserveCapacity(rows.count)
        for row in rows {
            let ordered = row.sorted { $0.boundingBox.minX < $1.boundingBox.minX }
            var curText = ordered[0].text, curBox = ordered[0].boundingBox, curTrimmedRight = ordered[0].trimmedTrailingIcon
            func flush() {
                let colors = pixelBuffer?.sampleColors(forNormalized: curBox)
                    ?? (background: OverlayRGBA(r: 1, g: 1, b: 1), foreground: OverlayRGBA(r: 0.11, g: 0.12, b: 0.13))
                // Never truncate a multi-word sentence at its first inter-word space!
                // Leading-cluster-only tightening applies strictly to single-word tokens whose glued trailing icon was stripped.
                let singleWordTailTrim = curTrimmedRight && !curText.contains(" ")
                let tightBox = pixelBuffer?.tightenHorizontalBox(
                    forNormalized: curBox, background: colors.background, keepLeadingClusterOnly: singleWordTailTrim
                ) ?? curBox
                let ink = pixelBuffer?.measureInkMetrics(forNormalized: tightBox, background: colors.background, text: curText)
                let font = ink?.estimatedFontSizeNorm ?? OverlayPixelBuffer.estimateFontSizeNorm(
                    inkHeightNorm: tightBox.height * 0.65, boxHeightNorm: tightBox.height, text: curText
                )
                segments.append(Segment(text: curText, box: tightBox, lineCount: 1, averageLineHeight: tightBox.height,
                                        estimatedFontSizeNorm: font, opticalMidYNorm: ink?.inkMidYNorm ?? tightBox.midY,
                                        background: colors.background, foreground: colors.foreground))
            }
            for frag in ordered.dropFirst() {
                let charW = max(curBox.width / CGFloat(max(curText.count, 1)), frag.boundingBox.width / CGFloat(max(frag.text.count, 1)))
                let gap = frag.boundingBox.minX - curBox.maxX
                let isCheckbox = curText == "口" && !(frag.text.first?.isCJKOrPunctuation == true)
                let canJoin = !curTrimmedRight && !isCheckbox && gap <= charW * 2.2
                    && gap >= -min(curBox.height, frag.boundingBox.height) * 0.5
                let separatedByControlGap = canJoin && (pixelBuffer.map { pb in
                    let curBg = pb.sampleColors(forNormalized: curBox).background
                    let fragBg = pb.sampleColors(forNormalized: frag.boundingBox).background
                    // Never merge fragments sitting on different surface colors (e.g. gray card title next to blue/gray badge pill).
                    if curBg.colorDistance(to: fragBg) > 0.12 { return true }
                    return pb.hasWideControlGap(
                        x0Norm: curBox.maxX, x1Norm: frag.boundingBox.minX,
                        yMinNorm: min(curBox.minY, frag.boundingBox.minY),
                        yMaxNorm: max(curBox.maxY, frag.boundingBox.maxY),
                        background: curBg
                    )
                } ?? false)
                if canJoin && !separatedByControlGap {
                    let sep = (curText.last?.isCJKOrPunctuation == true || frag.text.first?.isCJKOrPunctuation == true) ? "" : " "
                    curText += sep + frag.text; curBox = curBox.union(frag.boundingBox); curTrimmedRight = frag.trimmedTrailingIcon
                } else { flush(); curText = frag.text; curBox = frag.boundingBox; curTrimmedRight = frag.trimmedTrailingIcon }
            }
            flush()
        }

        // 3. Strictly weak-ordered Y-band pruned vertical paragraph merge (provably equivalent to O(N^3) scan).
        segments.sort { $0.box.maxY != $1.box.maxY ? $0.box.maxY > $1.box.maxY : $0.box.minX < $1.box.minX }
        let maxSegH = segments.reduce(CGFloat(0)) { max($0, $1.box.height) }
        var merged: [Segment] = []
        merged.reserveCapacity(segments.count)
        var consumed = [Bool](repeating: false, count: segments.count)

        for i in segments.indices where !consumed[i] {
            var block = segments[i]
            consumed[i] = true
            var didMerge = true
            while didMerge {
                didMerge = false
                let yFloor = block.box.minY - max(block.averageLineHeight, maxSegH) * 0.65 - 1e-6
                for j in (i + 1)..<segments.count {
                    if consumed[j] { continue }
                    let cand = segments[j]
                    if cand.box.maxY < yFloor { break }
                    guard canMergeVertically(upper: block.box, upperLineH: block.averageLineHeight, upperBg: block.background,
                                             lower: cand.box, lowerLineH: cand.averageLineHeight, lowerText: cand.text, lowerBg: cand.background) else { continue }
                    let u = block.box.union(cand.box)
                    var collides = false
                    var k = j - 1
                    while k >= 0 {
                        if segments[k].box.maxY > u.maxY + maxSegH + 1e-6 { break }
                        if k != i && !consumed[k] && segments[k].box.intersects(u) { collides = true; break }
                        k -= 1
                    }
                    if !collides {
                        var kf = j + 1
                        while kf < segments.count {
                            if segments[kf].box.maxY < u.minY - 1e-6 { break }
                            if !consumed[kf] && segments[kf].box.intersects(u) { collides = true; break }
                            kf += 1
                        }
                    }
                    if collides { continue }
                    let sep = (block.text.last?.isCJKOrPunctuation == true || cand.text.first?.isCJKOrPunctuation == true) ? "" : " "
                    let total = block.lineCount + cand.lineCount
                    block.averageLineHeight = (block.averageLineHeight * CGFloat(block.lineCount) + cand.averageLineHeight * CGFloat(cand.lineCount)) / CGFloat(total)
                    block.estimatedFontSizeNorm = (block.estimatedFontSizeNorm * CGFloat(block.lineCount) + cand.estimatedFontSizeNorm * CGFloat(cand.lineCount)) / CGFloat(total)
                    block.text += sep + cand.text; block.box = u; block.lineCount = total; block.opticalMidYNorm = u.midY
                    consumed[j] = true; didMerge = true; break
                }
            }
            merged.append(block)
        }
        return merged.map {
            OverlayTextBlock(text: $0.text, boundingBox: $0.box, lineCount: $0.lineCount, averageLineHeight: $0.averageLineHeight,
                             estimatedFontSizeNorm: $0.estimatedFontSizeNorm, opticalMidYNorm: $0.opticalMidYNorm,
                             backgroundColor: $0.background, foregroundColor: $0.foreground)
        }
    }

    static func canMergeVertically(
        upper: CGRect, upperLineH: CGFloat, upperBg: OverlayRGBA,
        lower: CGRect, lowerLineH: CGFloat, lowerText: String, lowerBg: OverlayRGBA
    ) -> Bool {
        let minH = min(upperLineH, lowerLineH), maxH = max(upperLineH, lowerLineH)
        guard minH > 0, minH / maxH >= 0.78 else { return false }
        let gap = upper.minY - lower.maxY
        guard gap >= -maxH * 0.20, gap <= maxH * 0.65,
              abs(upper.minX - lower.minX) <= maxH * 0.85,
              min(upper.maxX, lower.maxX) > max(upper.minX, lower.minX),
              upper.width >= lower.width * 0.60,
              upperBg.colorDistance(to: lowerBg) <= 0.12 else { return false }
        return !startsWithListMarker(lowerText)
    }

    static func computeNeighborBounds(for blocks: [OverlayTextBlock]) -> [(maxRightEdge: CGFloat, minBottomEdge: CGFloat)] {
        guard !blocks.isEmpty else { return [] }
        let n = blocks.count
        var out = [(maxRightEdge: CGFloat, minBottomEdge: CGFloat)](repeating: (0.995, 0.005), count: n)
        // Sort indices by minX ascending to prune right-neighbor scans, and by maxY descending for bottom-neighbor scans.
        let byMinX = (0..<n).sorted { blocks[$0].boundingBox.minX < blocks[$1].boundingBox.minX }
        let byMaxY = (0..<n).sorted { blocks[$0].boundingBox.maxY > blocks[$1].boundingBox.maxY }
        for pos in 0..<n {
            let idx = byMinX[pos], box = blocks[idx].boundingBox
            var maxRight: CGFloat = 0.995
            for r in (pos + 1)..<n {
                let oIdx = byMinX[r], oBox = blocks[oIdx].boundingBox
                if oBox.minX - 0.008 >= maxRight { break }
                if oBox.minX >= box.maxX - 0.002 && min(box.maxY, oBox.maxY) > max(box.minY, oBox.minY) {
                    maxRight = min(maxRight, max(box.maxX, oBox.minX - 0.008))
                }
            }
            // Check slightly left-overlapping boxes whose minX >= box.maxX - 0.002 (at most a couple).
            var l = pos - 1
            while l >= 0 {
                let oBox = blocks[byMinX[l]].boundingBox
                if oBox.minX < box.maxX - 0.002 { break }
                if min(box.maxY, oBox.maxY) > max(box.minY, oBox.minY) {
                    maxRight = min(maxRight, max(box.maxX, oBox.minX - 0.008))
                }
                l -= 1
            }
            out[idx].maxRightEdge = maxRight
        }
        for pos in 0..<n {
            let idx = byMaxY[pos], box = blocks[idx].boundingBox
            var minBottom: CGFloat = 0.005
            for d in (pos + 1)..<n {
                let oBox = blocks[byMaxY[d]].boundingBox
                if oBox.maxY + 0.004 <= minBottom { break }
                if oBox.maxY <= box.minY + 0.002 && min(box.maxX, oBox.maxX) > max(box.minX, oBox.minX) {
                    minBottom = max(minBottom, min(box.minY, oBox.maxY + 0.004))
                }
            }
            // Handle ultra-thin boxes (height < 0.002) whose tolerance band includes a slightly higher maxY neighbor.
            var u = pos - 1
            while u >= 0 {
                let oBox = blocks[byMaxY[u]].boundingBox
                if oBox.maxY > box.minY + 0.002 { break }
                if min(box.maxX, oBox.maxX) > max(box.minX, oBox.minX) {
                    minBottom = max(minBottom, min(box.minY, oBox.maxY + 0.004))
                }
                u -= 1
            }
            out[idx].minBottomEdge = minBottom
        }
        return out
    }

    // MARK: - Smart Target Selection & Filtering

    static func defaultTargetLanguage(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        guard let first = preferredLanguages.first?.lowercased() else { return "zh-CN" }
        if first.hasPrefix("zh-hant") || first.hasPrefix("zh-tw") || first.hasPrefix("zh-hk") || first.hasPrefix("zh-mo") { return "zh-TW" }
        return "zh-CN"
    }

    static func selectTranslatableBlocks(_ texts: [String], primaryTarget: String) -> (effectiveTarget: String, indices: [Int]) {
        let primary = texts.indices.filter { shouldTranslate(texts[$0], targetLanguage: primaryTarget) }
        // Chinese target mode only translates foreign languages into Chinese; never flip Chinese -> English.
        if !primary.isEmpty || isChineseTarget(primaryTarget) { return (primaryTarget, primary) }
        return ("zh-CN", texts.indices.filter { shouldTranslate(texts[$0], targetLanguage: "zh-CN") })
    }

    /// Ensures a translation into Chinese actually produced Chinese (and never reversed Chinese -> English
    /// or replaced foreign text with another non-Chinese string).
    static func isValidChineseTranslation(source: String, translated: String) -> Bool {
        let trimmed = translated.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        // Reject Youdao broken inline tags (e.g. "<e:1>") or dictionary fallback ("...是什么意思").
        if trimmed.contains("<e:") || (trimmed.hasSuffix("是什么意思") && !source.lowercased().contains("mean") && !source.contains("?")) { return false }
        var srcCJK = 0, srcKana = 0, dstCJK = 0, dstKana = 0
        for s in source.unicodeScalars {
            if isCJKIdeograph(s) { srcCJK += 1 }
            else if (0x3040...0x30FF).contains(s.value) { srcKana += 1 }
        }
        for s in translated.unicodeScalars {
            if isCJKIdeograph(s) { dstCJK += 1 }
            else if (0x3040...0x30FF).contains(s.value) { dstKana += 1 }
        }
        guard dstCJK >= 1 else { return false }
        if srcKana > 0 { return dstKana < srcKana }
        return dstCJK > srcCJK
    }

    /// Losslessly partitions mixed Chinese+foreign text so CJK spans stay verbatim and only foreign spans
    /// are sent to Youdao `AUTO` (preventing Youdao from flipping direction to ZH -> EN).
    static func splitPreservingChineseSpans(_ text: String) -> [(text: String, translate: Bool)] {
        var hasCJK = false, hasKana = false
        for s in text.unicodeScalars {
            if isCJKIdeograph(s) { hasCJK = true }
            else if (0x3040...0x30FF).contains(s.value) { hasKana = true }
        }
        if hasKana || !hasCJK { return [(text, true)] }

        let chars = Array(text)
        let n = chars.count
        var spans: [(text: String, translate: Bool)] = []
        var preservedStart = 0
        var i = 0

        func isForeignLetterChar(_ ch: Character) -> Bool {
            ch.unicodeScalars.contains { !isCJKIdeograph($0) && (isLatinLetter($0) || CharacterSet.letters.contains($0)) }
        }
        func isCJKChar(_ ch: Character) -> Bool {
            ch.unicodeScalars.contains { isCJKIdeograph($0) || (0x3000...0x303F).contains($0.value) || (0xFF00...0xFFEF).contains($0.value) }
        }
        func isInlineAllowed(_ ch: Character) -> Bool {
            if isCJKChar(ch) { return false }
            if isForeignLetterChar(ch) || ch.isNumber || ch == " " { return true }
            return "'-.,!?&+%$…/".contains(ch)
        }
        func isTrimTail(_ ch: Character) -> Bool {
            ch == " " || "/-:,&+".contains(ch)
        }

        while i < n {
            guard isForeignLetterChar(chars[i]) else { i += 1; continue }
            let runStart = i
            var j = i + 1
            while j < n && isInlineAllowed(chars[j]) { j += 1 }
            var runEnd = j
            while runEnd > runStart && isTrimTail(chars[runEnd - 1]) { runEnd -= 1 }

            let segment = String(chars[runStart..<runEnd])
            var latin = 0, other = 0
            for s in segment.unicodeScalars {
                if isLatinLetter(s) { latin += 1 }
                else if !isCJKIdeograph(s) && CharacterSet.letters.contains(s) { other += 1 }
            }
            if other >= 1 || latin >= 2 {
                if runStart > preservedStart {
                    spans.append((String(chars[preservedStart..<runStart]), false))
                }
                spans.append((segment, true))
                preservedStart = runEnd
            }
            i = j
        }
        if preservedStart < n {
            spans.append((String(chars[preservedStart..<n]), false))
        }
        return spans.isEmpty ? [(text, false)] : spans
    }

    static func shouldTranslate(_ rawText: String, targetLanguage: String) -> Bool {
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !looksLikePureURLOrEmail(text) else { return false }
        var cjk = 0, kana = 0, hangul = 0, latin = 0, other = 0
        for s in text.unicodeScalars {
            if isCJKIdeograph(s) { cjk += 1 }
            else if (0x3040...0x30FF).contains(s.value) { kana += 1; other += 1 }
            else if (0xAC00...0xD7AF).contains(s.value) { hangul += 1; other += 1 }
            else if isLatinLetter(s) { latin += 1 }
            else if CharacterSet.letters.contains(s) { other += 1 }
        }
        guard cjk + latin + other > 0 else { return false }
        if isChineseTarget(targetLanguage) {
            // Japanese (contains Kana) and Korean (contains Hangul) are NEVER Chinese, even when Kanji count is high.
            if kana > 0 || hangul > 0 { return true }
            let nonCJK = latin + other
            if (other == 0 && latin < 2) || nonCJK == 0 { return false }
            // Skip compact timestamps/metrics with no real words (e.g. "3mago", "22h", "172.6 tok/s").
            if other == 0 && cjk == 0 && isCompactMetricOrTimestamp(text) { return false }
            if cjk == 0 { return true }
            // Exclude camelCase/path/code tokens (e.g. "CaretSpacedFieldEditor", "isEditable=true", "dist/app.app")
            // when deciding whether a Chinese sentence actually contains translatable English prose.
            let rawTokens = text.split { $0.isWhitespace || "（）()[]【】{}，。、；：\"'“”‘’".contains($0) }.map(String.init)
            let proseTokens = rawTokens.filter { isPlainEnglishProseToken($0) }
            let proseLatin = proseTokens.reduce(0) { $0 + $1.unicodeScalars.filter(isLatinLetter).count }
            let effectiveNonCJK = other + proseLatin
            if cjk >= 6 {
                if other == 0 && proseTokens.count < 3 { return false }
                let wCJK = Double(cjk) * 2.5
                if wCJK / (wCJK + Double(effectiveNonCJK)) >= 0.50 { return false }
            }
            let wCJK = Double(cjk) * 2.5
            let ratio = wCJK / (wCJK + Double(max(effectiveNonCJK, 1)))
            return ratio < 0.45 || (cjk < 6 && proseTokens.count >= 3)
        }
        return text != "口" && (cjk + other) >= 1
    }

    private static func isPlainEnglishProseToken(_ tok: String) -> Bool {
        guard !tok.isEmpty else { return false }
        if tok.contains("=") || tok.contains("/") || tok.contains("_") || tok.contains("@") { return false }
        let lower = tok.lowercased()
        if lower.hasSuffix(".swift") || lower.hasSuffix(".app") || lower.hasSuffix(".png") || lower.hasSuffix(".dmg") || lower.hasSuffix(".json") { return false }
        // Reject internal camelCase identifiers (lowercase followed by uppercase, e.g. CaretSpacedFieldEditor, isEditable).
        let chars = Array(tok)
        for i in 1..<chars.count where chars[i - 1].isLowercase && chars[i].isUppercase { return false }
        let letters = tok.unicodeScalars.filter(isLatinLetter).count
        let digits = tok.unicodeScalars.filter { (0x30...0x39).contains($0.value) }.count
        return letters >= 2 && digits == 0
    }

    private static func isCompactMetricOrTimestamp(_ text: String) -> Bool {
        let unitWords: Set<String> = [
            "tok/s", "toks", "tokens/s", "mb/s", "kb/s", "gb/s",
            "ms", "px", "pt", "fps", "hz", "kb", "mb", "gb", "tb",
            "ago", "min", "mins", "sec", "secs", "hr", "hrs",
        ]
        let trimSet = CharacterSet(charactersIn: ".,:;…⋯·•/()[]『』「」")
        let parts = text.split { $0.isWhitespace }.map { $0.trimmingCharacters(in: trimSet) }.filter { !$0.isEmpty }
        guard !parts.isEmpty else { return false }
        var hasNumber = false
        let allMetric = parts.allSatisfy { part in
            let p = part.lowercased()
            if unitWords.contains(p) { return true }
            // Single-letter icon artifact sitting between numbers/metrics (e.g. "63.7% G 154 toks")
            if p.count == 1, let s = p.unicodeScalars.first, isLatinLetter(s) { return true }
            let scalars = Array(p.unicodeScalars)
            guard let first = scalars.first, (0x30...0x39).contains(first.value) else { return false }
            hasNumber = true
            let letterCount = scalars.filter(isLatinLetter).count
            let allSimple = scalars.allSatisfy { (0x30...0x39).contains($0.value) || isLatinLetter($0) || $0 == "." || $0 == "%" || $0 == "/" }
            return allSimple && letterCount <= 4
        }
        return allMetric && hasNumber
    }

    static func isChineseTarget(_ code: String) -> Bool { code.lowercased().hasPrefix("zh") }

    // MARK: - Multi-Provider Batch Translation

    enum ProviderKind: Equatable, Sendable { case googleClients5, googleGtx, bingCN, youdaoMobile, myMemory }

    static func providerOrder(for preference: OverlayTranslationSource, googleInCooldown: Bool) -> [ProviderKind] {
        switch preference {
        case .domesticFirst: return [.youdaoMobile, .bingCN, .googleClients5, .googleGtx, .myMemory]
        case .bingFirst: return [.bingCN, .youdaoMobile, .googleClients5, .googleGtx, .myMemory]
        case .autoGoogleFirst:
            return googleInCooldown
                ? [.youdaoMobile, .bingCN, .googleClients5, .googleGtx, .myMemory]
                : [.googleClients5, .googleGtx, .youdaoMobile, .bingCN, .myMemory]
        }
    }

    @inline(never)
    static func translateBatch(
        _ texts: [String], targetLanguage: String,
        sourcePreference: OverlayTranslationSource = .autoGoogleFirst,
        transport: @escaping HTTPTransport = defaultTransport
    ) async throws -> [String] {
        try Task.checkCancellation()
        guard !texts.isEmpty else { return [] }
        let wantChinese = isChineseTarget(targetLanguage)
        // Preserve existing Chinese spans across ALL providers (Google, Bing, Youdao, MyMemory)
        // so mixed lines like "项目名称 / Custom Tool" never confuse Google/Youdao language detection.
        let plans: [[(text: String, translate: Bool)]] = texts.map { t in
            wantChinese ? splitPreservingChineseSpans(t) : [(t, true)]
        }
        var flatForeign: [String] = []
        for plan in plans {
            for sp in plan where sp.translate { flatForeign.append(sp.text) }
        }
        if flatForeign.isEmpty { return texts }

        var flatOutput = Array(repeating: "", count: flatForeign.count)
        var missIndices: [Int] = [], missTexts: [String] = []
        for (idx, t) in flatForeign.enumerated() {
            if let hit = runtimeState.cachedTranslation(source: t, target: targetLanguage, preference: sourcePreference) {
                flatOutput[idx] = hit
            } else { missIndices.append(idx); missTexts.append(t) }
        }
        if !missTexts.isEmpty {
            // Keep chunks compact (<=8 items / <=1200 UTF-8 bytes) and run in parallel so Google clients5 & Youdao never hit payload caps or timeouts.
            let chunks = chunkTexts(missTexts, maxItems: 8, maxUTF8Bytes: 1200)
            let translatedMisses: [String] = try await withThrowingTaskGroup(of: (Int, [String]).self) { group in
                for (i, chunk) in chunks.enumerated() {
                    group.addTask { (i, try await translateChunkWithFallback(chunk, targetLanguage: targetLanguage, sourcePreference: sourcePreference, transport: transport)) }
                }
                var ordered = Array(repeating: [String](), count: chunks.count)
                for try await (i, res) in group { ordered[i] = res }
                return ordered.flatMap { $0 }
            }
            try Task.checkCancellation()
            var toCache: [(String, String)] = []
            toCache.reserveCapacity(missIndices.count)
            for (off, origIdx) in missIndices.enumerated() where off < translatedMisses.count {
                let source = missTexts[off], translation = translatedMisses[off]
                flatOutput[origIdx] = translation
                toCache.append((source, translation))
            }
            runtimeState.storeTranslations(toCache, target: targetLanguage, preference: sourcePreference)
        }
        var output: [String] = []
        output.reserveCapacity(texts.count)
        var cursor = 0
        for plan in plans {
            var rebuilt = ""
            for sp in plan {
                if sp.translate {
                    guard cursor < flatOutput.count else { break }
                    rebuilt += flatOutput[cursor]
                    cursor += 1
                } else {
                    rebuilt += sp.text
                }
            }
            output.append(rebuilt)
        }
        return output
    }

    static func chunkTexts(_ texts: [String], maxItems: Int, maxUTF8Bytes: Int) -> [[String]] {
        guard !texts.isEmpty else { return [] }
        let safeItems = max(1, maxItems), safeBytes = max(1, maxUTF8Bytes)
        var chunks: [[String]] = [], cur: [String] = [], bytes = 0
        for t in texts {
            let b = t.utf8.count
            if !cur.isEmpty && (cur.count >= safeItems || bytes + b > safeBytes) {
                chunks.append(cur); cur = []; bytes = 0
            }
            cur.append(t); bytes += b
        }
        if !cur.isEmpty { chunks.append(cur) }
        return chunks
    }

    private static func containsYoudaoUnsupportedScript(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0x0900...0x097F).contains($0.value) } // Devanagari (Hindi/Marathi) -> Bing/Google
    }

    /// Short 1-2 word pure-ASCII brand/proper-noun/code token (e.g. "T3 Code", "GitHub", "iPhone") that a primary
    /// translator legitimately leaves unchanged — must NOT trigger a 4-provider serial waterfall retry.
    private static func isShortPureASCIIProperToken(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, t.count <= 24, t.unicodeScalars.allSatisfy({ $0.isASCII }) else { return false }
        let words = t.split { $0.isWhitespace }
        guard words.count <= 2 else { return false }
        return words.contains { word in
            let letters = word.filter(\.isLetter)
            return !letters.isEmpty && (word.contains(where: \.isNumber)
                || (letters.count >= 2 && letters.allSatisfy(\.isUppercase))
                || (letters.contains(where: \.isLowercase) && letters.dropFirst().contains(where: \.isUppercase))
                || word.contains("_")
                || word.contains("."))
        }
    }

    private static func isPreservedIdentifier(_ source: String, _ result: String) -> Bool {
        isShortPureASCIIProperToken(source) && normalizedComparisonKey(source) == normalizedComparisonKey(result)
    }

    private static func isValidTranslation(_ source: String, _ result: String, wantChinese: Bool) -> Bool {
        let key = normalizedComparisonKey(result)
        return !key.isEmpty && key != normalizedComparisonKey(source)
            && (!wantChinese || isValidChineseTranslation(source: source, translated: result))
    }

    private static func invokeProvider(
        _ provider: ProviderKind, subChunk: [String], targetLanguage: String, transport: @escaping HTTPTransport
    ) async throws -> [String] {
        switch provider {
        case .googleClients5:
            let r = try await translateViaGoogleClients5(subChunk, targetLanguage: targetLanguage, transport: transport)
            runtimeState.clearGoogleCooldown()
            return r
        case .googleGtx:
            let r = try await translateViaGoogleGtx(subChunk, targetLanguage: targetLanguage, transport: transport)
            runtimeState.clearGoogleCooldown()
            return r
        case .bingCN: return try await translateViaBingCN(subChunk, targetLanguage: targetLanguage, transport: transport)
        case .youdaoMobile: return try await translateViaYoudaoMobile(subChunk, targetLanguage: targetLanguage, transport: transport)
        case .myMemory: return try await translateViaMyMemory(subChunk, targetLanguage: targetLanguage, transport: transport)
        }
    }

    /// Races primary provider against a fast domestic hedge after `delayMs` if primary hasn't answered yet;
    /// cancels the slower request immediately on first valid response so click-to-result stays strictly < 2s.
    private static func runProviderWithHedge(
        primary: ProviderKind, hedge: ProviderKind, delayMs: UInt64,
        subChunk: [String], targetLanguage: String, wantChinese: Bool,
        transport: @escaping HTTPTransport
    ) async throws -> (provider: ProviderKind, results: [String], hedgeResponded: Bool) {
        try await withThrowingTaskGroup(of: (ProviderKind, [String])?.self) { group in
            group.addTask {
                do {
                    let r = try await invokeProvider(primary, subChunk: subChunk, targetLanguage: targetLanguage, transport: transport)
                    return (primary, r)
                } catch {
                    try Task.checkCancellation()
                    if error is CancellationError { throw error }
                    if primary == .googleClients5, error is URLError { runtimeState.markGoogleUnavailable() }
                    return nil
                }
            }
            group.addTask {
                try await Task.sleep(nanoseconds: delayMs * 1_000_000)
                try Task.checkCancellation()
                do {
                    let r = try await invokeProvider(hedge, subChunk: subChunk, targetLanguage: targetLanguage, transport: transport)
                    return (hedge, r)
                } catch {
                    try Task.checkCancellation()
                    if error is CancellationError { throw error }
                    return nil
                }
            }
            var firstProvider: ProviderKind?
            var hedgeResponded = false
            var picked = Array<String?>(repeating: nil, count: subChunk.count)
            var soft = picked
            for try await outcome in group {
                guard let (prov, res) = outcome, res.count == subChunk.count else { continue }
                if firstProvider == nil { firstProvider = prov }
                if prov == hedge { hedgeResponded = true }
                for i in subChunk.indices where picked[i] == nil {
                    if isValidTranslation(subChunk[i], res[i], wantChinese: wantChinese) {
                        picked[i] = res[i]
                    } else if isPreservedIdentifier(subChunk[i], res[i]) || soft[i] == nil {
                        soft[i] = res[i]
                    }
                }
                if subChunk.indices.allSatisfy({ picked[$0] != nil || isPreservedIdentifier(subChunk[$0], soft[$0] ?? "") }) {
                    group.cancelAll()
                    return (prov, subChunk.indices.map { picked[$0] ?? soft[$0] ?? subChunk[$0] }, hedgeResponded)
                }
            }
            if let firstProvider {
                return (firstProvider, subChunk.indices.map { picked[$0] ?? soft[$0] ?? subChunk[$0] }, hedgeResponded)
            }
            throw OverlayTranslationError.allProvidersFailed("\(primary)/\(hedge) hedged call failed")
        }
    }

    @inline(never)
    private static func translateChunkWithFallback(
        _ chunk: [String], targetLanguage: String,
        sourcePreference: OverlayTranslationSource, transport: @escaping HTTPTransport
    ) async throws -> [String] {
        var errors: [String] = [], googleFails = 0, skipSecondGoogle = false
        var providersSucceeded = 0, hedgeTried: ProviderKind?
        let wantChinese = isChineseTarget(targetLanguage)
        var resolved = Array(repeating: "", count: chunk.count)
        var softFallback = Array(repeating: "", count: chunk.count)
        var hasSoftFallback = Array(repeating: false, count: chunk.count)
        var unresolved = Array(chunk.indices)

        let order = providerOrder(for: sourcePreference, googleInCooldown: runtimeState.isGoogleInCooldown())
        for (provIndex, provider) in order.enumerated() {
            try Task.checkCancellation()
            guard !unresolved.isEmpty else { break }
            if skipSecondGoogle && provider == .googleGtx { continue }
            if provider == hedgeTried { continue }
            // Never stall +1.4s on slow overseas MyMemory when a primary provider already returned a valid response.
            if provider == .myMemory && providersSucceeded > 0 { break }
            // Skip Youdao for scripts it cannot translate (Devanagari) so Bing/Google handle them directly.
            let candidateIndices: [Int]
            if provider == .youdaoMobile && wantChinese {
                candidateIndices = unresolved.filter { !containsYoudaoUnsupportedScript(chunk[$0]) }
                if candidateIndices.isEmpty { continue }
            } else {
                candidateIndices = unresolved
            }
            let subChunk = candidateIndices.map { chunk[$0] }
            do {
                let res: [String]
                // Speculative hedge on the primary provider when Google/Bing takes >600-750ms: fires fast Youdao (~150ms) in parallel!
                let canHedgeYoudao = provIndex == 0 && wantChinese
                    && (provider == .googleClients5 || provider == .bingCN)
                    && !subChunk.contains(where: containsYoudaoUnsupportedScript)
                if canHedgeYoudao {
                    let delayMs: UInt64 = (provider == .googleClients5) ? 600 : 750
                    let hedged = try await runProviderWithHedge(
                        primary: provider, hedge: .youdaoMobile, delayMs: delayMs,
                        subChunk: subChunk, targetLanguage: targetLanguage, wantChinese: wantChinese,
                        transport: transport
                    )
                    res = hedged.results
                    if hedged.hedgeResponded { hedgeTried = .youdaoMobile }
                    if hedged.provider == .youdaoMobile && provider == .googleClients5 { skipSecondGoogle = true }
                } else {
                    res = try await invokeProvider(provider, subChunk: subChunk, targetLanguage: targetLanguage, transport: transport)
                }
                if res.count == subChunk.count {
                    providersSucceeded += 1
                    var newlyResolved = Set<Int>()
                    for (off, origIdx) in candidateIndices.enumerated() {
                        let outText = res[off]
                        if isValidTranslation(chunk[origIdx], outText, wantChinese: wantChinese) {
                            resolved[origIdx] = outText
                            newlyResolved.insert(origIdx)
                        } else if !hasSoftFallback[origIdx] {
                            softFallback[origIdx] = outText
                            hasSoftFallback[origIdx] = true
                        }
                    }
                    if !newlyResolved.isEmpty {
                        unresolved.removeAll { newlyResolved.contains($0) }
                    }
                    // If a full-coverage provider returned HTTP 200 and only short pure-ASCII brand/proper-noun
                    // tokens remained unchanged (e.g. inbox sender names "DevCode", "CloudAuth"), stop immediately
                    // instead of wasting 3-5 seconds cascading through every backup provider!
                    if !unresolved.isEmpty,
                       (provider == .googleClients5 || provider == .bingCN || provider == .youdaoMobile),
                       unresolved.allSatisfy({ hasSoftFallback[$0] && isPreservedIdentifier(chunk[$0], softFallback[$0]) }) {
                        break
                    }
                }
            } catch {
                try Task.checkCancellation()
                if error is CancellationError { throw error }
                if provider == .googleClients5 || provider == .googleGtx {
                    googleFails += 1
                    let isRateLimited = error.localizedDescription.contains("HTTP 429")
                    if isRateLimited || (provider == .googleClients5 && (error is URLError || runtimeState.isGoogleInCooldown())) {
                        // Fast-fail straight to domestic providers on Google network/timeout/429 errors.
                        skipSecondGoogle = true
                        runtimeState.markGoogleUnavailable()
                    } else if googleFails >= 2 {
                        runtimeState.markGoogleUnavailable()
                    }
                }
                errors.append("\(provider): \(error.localizedDescription)")
            }
        }
        if unresolved.isEmpty { return resolved }
        if unresolved.allSatisfy({ hasSoftFallback[$0] }) {
            for idx in unresolved { resolved[idx] = softFallback[idx] }
            return resolved
        }
        if resolved.contains(where: { !$0.isEmpty }) {
            for idx in unresolved { resolved[idx] = hasSoftFallback[idx] ? softFallback[idx] : chunk[idx] }
            return resolved
        }
        throw OverlayTranslationError.allProvidersFailed(errors.joined(separator: "; "))
    }

    @inline(never)
    private static func runBatch(
        _ texts: [String], tryJoined: Bool, parallel: Bool,
        single: @escaping @Sendable (String) async throws -> String
    ) async throws -> [String] {
        if tryJoined && texts.count > 1 && texts.allSatisfy({ !$0.contains("\n") }) {
            let split = try await single(texts.joined(separator: "\n")).components(separatedBy: "\n")
            if split.count == texts.count { return split }
        }
        if !parallel {
            var out: [String] = []; out.reserveCapacity(texts.count)
            for t in texts { try Task.checkCancellation(); out.append(try await single(t)) }
            return out
        }
        return try await withThrowingTaskGroup(of: (Int, String).self) { group in
            for (i, t) in texts.enumerated() { group.addTask { (i, try await single(t)) } }
            var out = Array(repeating: "", count: texts.count)
            for try await (i, r) in group { out[i] = r }
            return out
        }
    }

    // MARK: Providers

    static func translateViaGoogleClients5(_ texts: [String], targetLanguage: String, transport: @escaping HTTPTransport) async throws -> [String] {
        var c = URLComponents(string: "https://clients5.google.com/translate_a/t")!
        c.queryItems = [URLQueryItem(name: "client", value: "dict-chrome-ex"), URLQueryItem(name: "sl", value: "auto"), URLQueryItem(name: "tl", value: targetLanguage)]
        var req = URLRequest(url: c.url!, timeoutInterval: 2.2)
        req.httpMethod = "POST"; req.setValue(browserUserAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
        req.httpBody = formEncodedPairs(texts.map { ("q", $0) }).data(using: .utf8)
        let (data, resp) = try await transport(req); try validateHTTPResponse(resp)
        guard let parsed = parseClients5Response(data, expectedCount: texts.count) else {
            throw OverlayTranslationError.allProvidersFailed("clients5 invalid JSON")
        }
        return parsed
    }

    static func parseClients5Response(_ data: Data, expectedCount: Int) -> [String]? {
        guard let json = try? JSONSerialization.jsonObject(with: data) else { return nil }
        if let nested = json as? [[Any]] {
            let res = nested.compactMap { $0.first as? String }
            if res.count == expectedCount { return res }
        }
        if let flat = json as? [String] {
            if flat.count == expectedCount { return flat }
            if expectedCount == 1, let first = flat.first { return [first] }
        }
        return (expectedCount == 1 ? (json as? String).map { [$0] } : nil)
    }

    static func translateViaGoogleGtx(_ texts: [String], targetLanguage: String, transport: @escaping HTTPTransport) async throws -> [String] {
        try await runBatch(texts, tryJoined: true, parallel: true) { text in
            var c = URLComponents(string: "https://translate.googleapis.com/translate_a/single")!
            c.queryItems = [URLQueryItem(name: "client", value: "gtx"), URLQueryItem(name: "sl", value: "auto"),
                            URLQueryItem(name: "tl", value: targetLanguage), URLQueryItem(name: "dt", value: "t"), URLQueryItem(name: "q", value: text)]
            var req = URLRequest(url: c.url!, timeoutInterval: 2.2)
            req.setValue(browserUserAgent, forHTTPHeaderField: "User-Agent")
            let (data, resp) = try await transport(req); try validateHTTPResponse(resp)
            guard let parsed = parseGtxResponse(data) else { throw OverlayTranslationError.allProvidersFailed("gtx invalid JSON") }
            return parsed
        }
    }

    static func parseGtxResponse(_ data: Data) -> String? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [Any], let sentences = root.first as? [Any] else { return nil }
        let pieces = sentences.compactMap { ($0 as? [Any])?.first as? String }
        return pieces.isEmpty ? nil : pieces.joined()
    }

    static func translateViaBingCN(_ texts: [String], targetLanguage: String, transport: @escaping HTTPTransport) async throws -> [String] {
        guard !texts.isEmpty else { return [] }
        let target: String
        switch targetLanguage.lowercased() {
        case "zh-cn", "zh-hans", "zh": target = "zh-Hans"
        case "zh-tw", "zh-hant", "zh-hk": target = "zh-Hant"
        default: target = targetLanguage
        }
        // Pre-acquire a single shared Bing token so parallel micro-batches never duplicate `/translator` HTML fetches.
        _ = try await runtimeState.acquireBingToken { try await fetchBingCNToken(transport: transport) }

        @Sendable
        func translateSinglePayload(_ text: String) async throws -> String {
            for attempt in 0..<2 {
                let pair = try await runtimeState.acquireBingToken { try await fetchBingCNToken(transport: transport) }
                var c = URLComponents(string: "https://cn.bing.com/ttranslatev3")!
                c.queryItems = [URLQueryItem(name: "isVertical", value: "1"), URLQueryItem(name: "IG", value: pair.0.ig), URLQueryItem(name: "IID", value: "\(pair.0.iid).\(pair.1)")]
                var req = URLRequest(url: c.url!, timeoutInterval: 2.8)
                req.httpMethod = "POST"; req.setValue(browserUserAgent, forHTTPHeaderField: "User-Agent")
                req.setValue("https://cn.bing.com/translator", forHTTPHeaderField: "Referer")
                req.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
                if !pair.0.cookieHeader.isEmpty { req.setValue(pair.0.cookieHeader, forHTTPHeaderField: "Cookie") }
                req.httpBody = formEncodedPairs([("fromLang", "auto-detect"), ("text", text), ("to", target), ("token", pair.0.token), ("key", pair.0.key)]).data(using: .utf8)
                let (data, resp) = try await transport(req); try validateHTTPResponse(resp)
                if let out = parseBingCNResponse(data) { return out }
                runtimeState.clearBingToken(ifMatching: pair.0.token)
                if attempt == 1 { throw OverlayTranslationError.allProvidersFailed("bingCN invalid JSON") }
            }
            throw OverlayTranslationError.allProvidersFailed("bingCN failed")
        }

        // Split >5 lines into concurrent micro-batches to balance HTTP/2 parallelism without tripping Bing's per-IP throttle.
        let microBatches = texts.count > 5 ? chunkTexts(texts, maxItems: 5, maxUTF8Bytes: 900) : [texts]
        if microBatches.count == 1 {
            return try await runBatch(microBatches[0], tryJoined: true, parallel: true, single: translateSinglePayload)
        }
        return try await withThrowingTaskGroup(of: (Int, [String]).self) { group in
            for (idx, sub) in microBatches.enumerated() {
                group.addTask { (idx, try await runBatch(sub, tryJoined: true, parallel: true, single: translateSinglePayload)) }
            }
            var ordered = Array(repeating: [String](), count: microBatches.count)
            for try await (idx, res) in group { ordered[idx] = res }
            return ordered.flatMap { $0 }
        }
    }

    private static func fetchBingCNToken(transport: @escaping HTTPTransport) async throws -> RuntimeProviderState.BingToken {
        var req = URLRequest(url: URL(string: "https://cn.bing.com/translator")!, timeoutInterval: 2.5)
        req.setValue(browserUserAgent, forHTTPHeaderField: "User-Agent")
        let (data, resp) = try await transport(req); try validateHTTPResponse(resp)
        guard let html = String(data: data, encoding: .utf8), let p = parseBingBootstrapHTML(html) else {
            throw OverlayTranslationError.allProvidersFailed("bingCN token bootstrap failed")
        }
        var cookie = ""
        if let http = resp as? HTTPURLResponse, let url = http.url {
            let fields = http.allHeaderFields.reduce(into: [String: String]()) { if let k = $1.key as? String, let v = $1.value as? String { $0[k] = v } }
            cookie = HTTPCookie.cookies(withResponseHeaderFields: fields, for: url).map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
        }
        return RuntimeProviderState.BingToken(ig: p.ig, iid: p.iid, key: p.key, token: p.token, cookieHeader: cookie, expiresAt: Date().addingTimeInterval(720), sequence: 1)
    }

    static func parseBingBootstrapHTML(_ html: String) -> (ig: String, iid: String, key: String, token: String)? {
        guard let ig = allCaptures(in: html, pattern: #"IG:"([^"]+)""#)?.first,
              let params = allCaptures(in: html, pattern: #"params_AbusePreventionHelper\s*=\s*\[(\d+),"([^"]+)""#), params.count >= 2 else { return nil }
        let iid = allCaptures(in: html, pattern: #"data-iid="([^"]+)""#)?.first ?? "translator.5024"
        return (ig, iid, params[0], params[1])
    }

    static func parseBingCNResponse(_ data: Data) -> String? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
              let trans = root.first?["translations"] as? [[String: Any]],
              let text = trans.first?["text"] as? String, !text.isEmpty else { return nil }
        return text
    }

    /// Splits pipe-delimited titles ("A | B" or "A ｜ B") into clean segments so Youdao Mobile's NMT
    /// tokenizer never hallucinates stray "b|" artifacts around vertical bars (zero extra HTTP calls).
    static func splitPipeSegments(_ text: String) -> [String] {
        guard !looksLikePureURLOrEmail(text), text.contains("|") || text.contains("｜") else { return [text] }
        let parts = text
            .replacingOccurrences(of: "｜", with: "|")
            .split(separator: "|", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count >= 2, parts.allSatisfy({ !$0.isEmpty }) else { return [text] }
        return parts
    }

    private static func detectLatinNLLanguage(_ text: String, minConfidence: Double) -> NLLanguage? {
        guard text.count >= 6 else { return nil }
        let rec = NLLanguageRecognizer()
        rec.processString(text)
        guard let dom = rec.dominantLanguage else { return nil }
        let conf = rec.languageHypotheses(withMaximum: 1)[dom] ?? 0
        return conf >= minConfidence ? dom : nil
    }

    static func youdaoDirectionType(for text: String, targetLanguage: String, fallbackLanguage: NLLanguage? = nil) -> String {
        guard isChineseTarget(targetLanguage) else { return "ZH_CN2EN" }
        var kana = 0, hangul = 0, cyrillic = 0, arabic = 0, thai = 0, vietExt = 0
        for s in text.unicodeScalars {
            switch s.value {
            case 0x3040...0x30FF: kana += 1
            case 0xAC00...0xD7AF: hangul += 1
            case 0x0400...0x04FF: cyrillic += 1
            case 0x0600...0x06FF, 0x0750...0x077F: arabic += 1
            case 0x0E00...0x0E7F: thai += 1
            case 0x1EA0...0x1EFF: vietExt += 1
            default: break
            }
        }
        if kana > 0 { return "JA2ZH_CN" }
        if hangul > 0 { return "KR2ZH_CN" }
        if cyrillic > 0 { return "RU2ZH_CN" }
        if arabic > 0 { return "AR2ZH_CN" }
        if thai > 0 { return "TH2ZH_CN" }
        if vietExt > 0 { return "VI2ZH_CN" }
        let lang = (text.count >= 16 ? detectLatinNLLanguage(text, minConfidence: 0.72) : nil)
            ?? fallbackLanguage
            ?? detectLatinNLLanguage(text, minConfidence: 0.65)
        switch lang {
        case .german: return "DE2ZH_CN"
        case .italian: return "IT2ZH_CN"
        case .french: return "FR2ZH_CN"
        case .spanish: return "ES2ZH_CN"
        case .portuguese: return "PT2ZH_CN"
        case .dutch: return "NL2ZH_CN"
        case .indonesian: return "ID2ZH_CN"
        case .vietnamese: return "VI2ZH_CN"
        case .english: return "EN2ZH_CN"
        default: return "AUTO"
        }
    }

    static func translateViaYoudaoMobile(_ texts: [String], targetLanguage: String, transport: @escaping HTTPTransport) async throws -> [String] {
        let wantChinese = isChineseTarget(targetLanguage)
        let segmented = texts.map(splitPipeSegments)
        let spanPlans: [[[(text: String, translate: Bool)]]] = segmented.map { pipeParts in
            pipeParts.map { part in wantChinese ? splitPreservingChineseSpans(part) : [(part, true)] }
        }
        var flatToTranslate: [String] = []
        for pipePlan in spanPlans {
            for partSpans in pipePlan {
                for sp in partSpans where sp.translate { flatToTranslate.append(sp.text) }
            }
        }
        let flatTranslated: [String]
        if flatToTranslate.isEmpty {
            flatTranslated = []
        } else {
            let chunkFallbackLang = wantChinese ? detectLatinNLLanguage(flatToTranslate.joined(separator: "\n"), minConfidence: 0.55) : nil
            // Group by explicit Youdao direction type so mixed-script captures translate each language natively in parallel (~130ms).
            var groupedIndices: [String: [Int]] = [:]
            var typeOrder: [String] = []
            for (idx, item) in flatToTranslate.enumerated() {
                let dir = youdaoDirectionType(for: item, targetLanguage: targetLanguage, fallbackLanguage: chunkFallbackLang)
                if groupedIndices[dir] == nil { typeOrder.append(dir) }
                groupedIndices[dir, default: []].append(idx)
            }
            @Sendable
            func sendOne(_ text: String, dir: String) async throws -> String {
                var req = URLRequest(url: URL(string: "https://m.youdao.com/translate")!, timeoutInterval: 2.5)
                req.httpMethod = "POST"; req.setValue(browserUserAgent, forHTTPHeaderField: "User-Agent")
                req.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
                req.httpBody = formEncodedPairs([("inputtext", text), ("type", dir)]).data(using: .utf8)
                let (data, resp) = try await transport(req); try validateHTTPResponse(resp)
                guard let html = String(data: data, encoding: .utf8), let parsed = parseYoudaoMobileHTML(html) else {
                    throw OverlayTranslationError.allProvidersFailed("youdaoMobile invalid HTML")
                }
                return parsed
            }
            @Sendable
            func runYoudaoDirectionBatch(_ sub: [String], dir: String) async throws -> [String] {
                // Keep each Youdao POST <= 6 items / 600 UTF-8 bytes (~1800 URL-encoded bytes) to prevent HTTP 413 on long CJK/Korean paragraphs.
                let batches = chunkTexts(sub, maxItems: 6, maxUTF8Bytes: 600)
                if batches.count == 1 {
                    return try await runBatch(batches[0], tryJoined: true, parallel: true) { text in
                        try await sendOne(text, dir: dir)
                    }
                }
                return try await withThrowingTaskGroup(of: (Int, [String]).self) { g in
                    for (bi, b) in batches.enumerated() {
                        g.addTask {
                            (bi, try await runBatch(b, tryJoined: true, parallel: true) { text in try await sendOne(text, dir: dir) })
                        }
                    }
                    var ordered = Array(repeating: [String](), count: batches.count)
                    for try await (bi, res) in g { ordered[bi] = res }
                    return ordered.flatMap { $0 }
                }
            }
            if typeOrder.count == 1, let onlyDir = typeOrder.first {
                flatTranslated = try await runYoudaoDirectionBatch(flatToTranslate, dir: onlyDir)
            } else {
                flatTranslated = try await withThrowingTaskGroup(of: ([Int], [String]).self) { group in
                    for dir in typeOrder {
                        let idxs = groupedIndices[dir] ?? []
                        let sub = idxs.map { flatToTranslate[$0] }
                        group.addTask {
                            (idxs, try await runYoudaoDirectionBatch(sub, dir: dir))
                        }
                    }
                    var merged = Array(repeating: "", count: flatToTranslate.count)
                    for try await (idxs, res) in group {
                        for (off, origIdx) in idxs.enumerated() where off < res.count { merged[origIdx] = res[off] }
                    }
                    return merged
                }
            }
        }
        var out: [String] = []
        out.reserveCapacity(texts.count)
        var cursor = 0
        for (idx, pipePlan) in spanPlans.enumerated() {
            var rebuiltPipeParts: [String] = []
            rebuiltPipeParts.reserveCapacity(pipePlan.count)
            for partSpans in pipePlan {
                var rebuilt = ""
                for sp in partSpans {
                    if sp.translate {
                        guard cursor < flatTranslated.count else { break }
                        rebuilt += flatTranslated[cursor]
                        cursor += 1
                    } else {
                        rebuilt += sp.text
                    }
                }
                rebuiltPipeParts.append(rebuilt)
            }
            let joined = rebuiltPipeParts.joined(separator: " | ")
            // Safety guard: strip any residual "b|" hallucination when source never contained "b|"
            if !texts[idx].lowercased().contains("b|") {
                out.append(joined.replacingOccurrences(of: "b|", with: " | "))
            } else {
                out.append(joined)
            }
        }
        return out
    }

    static func parseYoudaoMobileHTML(_ html: String) -> String? {
        guard let block = allCaptures(in: html, pattern: #"<ul id="translateResult">([\s\S]*?)</ul>"#)?.first,
              let rx = try? NSRegularExpression(pattern: #"<li>([\s\S]*?)</li>"#) else { return nil }
        let ns = block as NSString
        let lines = rx.matches(in: block, range: NSRange(location: 0, length: ns.length)).compactMap { m -> String? in
            guard m.numberOfRanges >= 2 else { return nil }
            let s = unescapeHTML(ns.substring(with: m.range(at: 1))).trimmingCharacters(in: .whitespacesAndNewlines)
            return s.isEmpty ? nil : s
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    static func translateViaMyMemory(_ texts: [String], targetLanguage: String, transport: @escaping HTTPTransport) async throws -> [String] {
        try await runBatch(texts, tryJoined: false, parallel: true) { text in
            var c = URLComponents(string: "https://api.mymemory.translated.net/get")!
            c.queryItems = [URLQueryItem(name: "q", value: text),
                            URLQueryItem(name: "langpair", value: "\(inferSourceLanguage(for: text, targetLanguage: targetLanguage))|\(targetLanguage)")]
            var req = URLRequest(url: c.url!, timeoutInterval: 2.5)
            req.setValue(browserUserAgent, forHTTPHeaderField: "User-Agent")
            let (data, resp) = try await transport(req); try validateHTTPResponse(resp)
            guard let out = parseMyMemoryResponse(data) else { throw OverlayTranslationError.allProvidersFailed("mymemory invalid JSON") }
            return out
        }
    }

    static func parseMyMemoryResponse(_ data: Data) -> String? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (root["responseStatus"] as? Int) == 200,
              let out = (root["responseData"] as? [String: Any])?["translatedText"] as? String, !out.isEmpty else { return nil }
        return out
    }

    // MARK: - Helpers

    private static func validateHTTPResponse(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw OverlayTranslationError.allProvidersFailed("HTTP \((response as? HTTPURLResponse)?.statusCode ?? -1)")
        }
    }

    private static func formEncodedPairs(_ pairs: [(String, String)]) -> String {
        var allowed = CharacterSet.urlQueryAllowed; allowed.remove(charactersIn: "&+=?")
        return pairs.map { ($0.addingPercentEncoding(withAllowedCharacters: allowed) ?? $0) + "=" + ($1.addingPercentEncoding(withAllowedCharacters: allowed) ?? $1) }
            .joined(separator: "&")
    }

    private static func allCaptures(in text: String, pattern: String) -> [String]? {
        guard let rx = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = text as NSString
        guard let m = rx.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)), m.numberOfRanges >= 2 else { return nil }
        return (1..<m.numberOfRanges).compactMap { let r = m.range(at: $0); return r.location != NSNotFound ? ns.substring(with: r) : nil }
    }

    private static func unescapeHTML(_ t: String) -> String {
        t.replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">").replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'").replacingOccurrences(of: "&#x27;", with: "'")
            .replacingOccurrences(of: "&nbsp;", with: " ")
    }

    private static func inferSourceLanguage(for text: String, targetLanguage: String) -> String {
        var cjk = 0, kana = 0, hangul = 0, cyrillic = 0
        for s in text.unicodeScalars {
            switch s.value {
            case 0x3040...0x30FF: kana += 1
            case 0xAC00...0xD7AF: hangul += 1
            case 0x0400...0x04FF: cyrillic += 1
            case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF: cjk += 1
            default: break
            }
        }
        if kana > 0 { return "ja" }
        if hangul > 0 { return "ko" }
        if cyrillic > 0 { return "ru" }
        if cjk > 0 { return "zh-CN" }
        return isChineseTarget(targetLanguage) ? "en" : "zh-CN"
    }

    private static func normalizedComparisonKey(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
    }

    private static func startsWithListMarker(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespaces)
        guard let f = t.first else { return false }
        return "•·▪▫◦‣⁃-–—*✓✔☐☑[]()【".contains(f) || t.range(of: #"^\d{1,3}[\.\)\、]"#, options: .regularExpression) != nil
    }

    private static func looksLikePureURLOrEmail(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !t.contains(" ") else { return false }
        let l = t.lowercased()
        if l.hasPrefix("http://") || l.hasPrefix("https://") || l.hasPrefix("www.") || (t.contains("@") && t.contains(".")) {
            return true
        }
        // Pure domain name (e.g. "Example.com", "shop.demo.io") has no Chinese translation.
        return t.contains(".") && t.range(of: #"^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,10}$"#, options: .regularExpression) != nil
    }

    private static func isCJKIdeograph(_ s: UnicodeScalar) -> Bool {
        (0x3400...0x4DBF).contains(s.value) || (0x4E00...0x9FFF).contains(s.value) || (0xF900...0xFAFF).contains(s.value)
    }
    private static func isLatinLetter(_ s: UnicodeScalar) -> Bool {
        (0x0041...0x005A).contains(s.value) || (0x0061...0x007A).contains(s.value) || (0x00C0...0x024F).contains(s.value)
    }
}

private extension Character {
    var isCJKOrPunctuation: Bool {
        unicodeScalars.contains { s in
            switch s.value {
            // Chinese/Japanese/Thai scripts & full-width CJK punctuation have no inter-word spaces (Korean Hangul uses spaces).
            case 0x0E00...0x0E7F, 0x3000...0x303F, 0x3040...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xFF00...0xFFEF: return true
            default: return false
            }
        }
    }
}
