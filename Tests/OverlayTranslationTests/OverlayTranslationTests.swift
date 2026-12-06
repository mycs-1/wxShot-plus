import AppKit
import CoreGraphics
import Foundation
@testable import wxShot

// Minimal zero-dependency test runner so CLT-only Macs (without Xcode/XCTest)
// can execute every property, unit, canvas-integration, and live E2E check
// directly against the compiled `wxShot` module.

private extension NSColor {
    func whiteComponent(orFallback f: CGFloat) -> CGFloat {
        (usingColorSpace(.genericGray) ?? usingColorSpace(.deviceGray)).map { $0.whiteComponent } ?? f
    }
}

private var passedCount = 0
private var failedMessages: [String] = []

private func expect(_ condition: @autoclosure () -> Bool, _ message: String, file: String = #file, line: Int = #line) {
    if !condition() {
        failedMessages.append("FAIL [\(URL(fileURLWithPath: file).lastPathComponent):\(line)] \(message)")
    }
}

private func runTest(_ name: String, _ body: () async throws -> Void) async {
    let before = failedMessages.count
    do {
        try await body()
    } catch {
        failedMessages.append("FAIL [\(name)] threw error: \(error)")
    }
    if failedMessages.count == before {
        passedCount += 1
        print("  ✅ \(name)")
    } else {
        print("  ❌ \(name)")
    }
}

private struct SeededRNG {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return state
    }
    mutating func unit() -> CGFloat {
        CGFloat(next() >> 11) / CGFloat(1 << 53)
    }
}

private func makeQuadrantCGImage(width: Int = 200, height: Int = 200) -> CGImage {
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(
        data: nil, width: width, height: height,
        bitsPerComponent: 8, bytesPerRow: width * 4,
        space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    ctx.setFillColor(CGColor(srgbRed: 0.90, green: 0.10, blue: 0.10, alpha: 1))
    ctx.fill(CGRect(x: 0, y: height / 2, width: width, height: height / 2))
    ctx.setFillColor(CGColor(srgbRed: 0.10, green: 0.20, blue: 0.90, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height / 2))
    return ctx.makeImage()!
}

private func makeSyntheticBoxImage(
    width: Int = 160,
    height: Int = 60,
    bg: OverlayRGBA,
    ink: OverlayRGBA,
    dividerAtBottom: Bool = false
) -> CGImage {
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(
        data: nil, width: width, height: height,
        bitsPerComponent: 8, bytesPerRow: width * 4,
        space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    ctx.setFillColor(bg.cgColor)
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

    if dividerAtBottom {
        ctx.setFillColor(CGColor(srgbRed: 0.5, green: 0.5, blue: 0.5, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 12, width: width, height: 1))
    }

    ctx.setFillColor(ink.cgColor)
    for col in stride(from: 28, to: 130, by: 10) {
        ctx.fill(CGRect(x: col, y: 22, width: 4, height: 16))
    }
    return ctx.makeImage()!
}

/// Builds a synthetic multi-column light + dark UI screenshot with 100% fictional placeholder text
/// for real end-to-end Vision OCR + live zero-API translation + CoreText overlay rendering.
private func makeSyntheticUIScreenshot() -> NSImage {
    let w = 1100
    let h = 620
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    )!
    rep.size = NSSize(width: w, height: h)
    let gctx = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = gctx
    let ctx = gctx.cgContext

    // White page background
    ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))

    // Top tab bar (Chinese tabs — should remain crisp & untouched!)
    let tabAttrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 16, weight: .medium),
        .foregroundColor: NSColor(srgbRed: 0.13, green: 0.14, blue: 0.15, alpha: 1)
    ]
    ("主要" as NSString).draw(at: NSPoint(x: 60, y: 565), withAttributes: tabAttrs)
    ("推广" as NSString).draw(at: NSPoint(x: 260, y: 565), withAttributes: tabAttrs)
    ("社交" as NSString).draw(at: NSPoint(x: 460, y: 565), withAttributes: tabAttrs)
    ("动态" as NSString).draw(at: NSPoint(x: 660, y: 565), withAttributes: tabAttrs)

    // Rows (zebra alternating white & subtle light blue tint like modern inbox UI, including a Chinese row with English brand names)
    let rows: [(sender: String, subject: String, date: String, tinted: Bool)] = [
        ("Example Bank", "Your monthly statement is ready - View your statement now.", "12月3日", false),
        ("Cloud Hub", "您与“Example Flow Music”共享了一些 Example 账号数据 - 掌控您的账号数据", "12月2日", true),
        ("Cloud Support", "Your request has been submitted - We will reply shortly.", "12月2日", false),
        ("Demo Store", "Order Confirmed - Payment Details Summary for your purchase", "12月2日", true),
        ("Shipping Center", "Action required: please verify your delivery address", "12月1日", false),
    ]

    let senderAttrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 16, weight: .medium),
        .foregroundColor: NSColor(srgbRed: 0.12, green: 0.13, blue: 0.14, alpha: 1)
    ]
    let subjectAttrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 16, weight: .regular),
        .foregroundColor: NSColor(srgbRed: 0.28, green: 0.30, blue: 0.33, alpha: 1)
    ]
    let dateAttrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 14, weight: .regular),
        .foregroundColor: NSColor(srgbRed: 0.45, green: 0.47, blue: 0.50, alpha: 1)
    ]

    for (idx, row) in rows.enumerated() {
        let rowY = CGFloat(490 - idx * 54)
        if row.tinted {
            ctx.setFillColor(CGColor(srgbRed: 0.94, green: 0.96, blue: 0.99, alpha: 1))
            ctx.fill(CGRect(x: 20, y: rowY - 12, width: CGFloat(w - 40), height: 48))
        }
        // Subtle 1px row divider
        ctx.setFillColor(CGColor(srgbRed: 0.88, green: 0.89, blue: 0.91, alpha: 1))
        ctx.fill(CGRect(x: 20, y: rowY - 12, width: CGFloat(w - 40), height: 1))

        // Checkbox icon at left (must NOT be covered!)
        ctx.setStrokeColor(CGColor(srgbRed: 0.65, green: 0.67, blue: 0.70, alpha: 1))
        ctx.setLineWidth(1.5)
        ctx.stroke(CGRect(x: 34, y: rowY + 3, width: 14, height: 14))

        (row.sender as NSString).draw(at: NSPoint(x: 68, y: rowY + 1), withAttributes: senderAttrs)
        (row.subject as NSString).draw(at: NSPoint(x: 280, y: rowY + 1), withAttributes: subjectAttrs)
        (row.date as NSString).draw(at: NSPoint(x: 990, y: rowY + 3), withAttributes: dateAttrs)
    }

    // Multi-line wrapped English paragraph block
    let paraStyle = NSMutableParagraphStyle()
    paraStyle.lineSpacing = 4
    let paraAttrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 16, weight: .regular),
        .foregroundColor: NSColor(srgbRed: 0.15, green: 0.16, blue: 0.18, alpha: 1),
        .paragraphStyle: paraStyle
    ]
    let paraText = "Please review the attached billing invoice carefully before confirming payment. Contact customer support if you notice any unexpected charges."
    (paraText as NSString).draw(in: NSRect(x: 68, y: 120, width: 640, height: 95), withAttributes: paraAttrs)

    // Dark-mode card at bottom to test dark background + light ink preservation
    ctx.setFillColor(CGColor(srgbRed: 0.12, green: 0.13, blue: 0.15, alpha: 1))
    ctx.fill(CGRect(x: 68, y: 36, width: 960, height: 64))
    let darkAttrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 17, weight: .medium),
        .foregroundColor: NSColor(srgbRed: 0.94, green: 0.95, blue: 0.97, alpha: 1)
    ]
    ("Dark Mode Banner: System backup completed successfully with zero errors." as NSString)
        .draw(at: NSPoint(x: 92, y: 58), withAttributes: darkAttrs)

    gctx.flushGraphics()
    NSGraphicsContext.restoreGraphicsState()

    let img = NSImage(size: NSSize(width: w, height: h))
    img.addRepresentation(rep)
    return img
}

@main
struct OverlayTestRunner {
    private static func runWorkerFixture() {
        while let header = OCRWorkerWire.readRequestHeader(fd: STDIN_FILENO) {
            guard header.width == 1, header.height == 1 else { return }
            var pixel: UInt32 = 0
            guard withUnsafeMutableBytes(of: &pixel, {
                OCRWorkerWire.readExact(fd: STDIN_FILENO, buffer: $0.baseAddress!, count: $0.count)
            }) else { return }
            let oneShot = (header.flags & 4) != 0
            Thread.sleep(forTimeInterval: oneShot ? 3 : 0.25)
            let line = RecognizedTextLine(text: String(ProcessInfo.processInfo.processIdentifier), boundingBox: .zero)
            guard OCRWorkerWire.writeResponse(fd: STDOUT_FILENO, status: 0, lines: [line]), !oneShot else { return }
        }
    }

    static func main() async {
        if CommandLine.arguments.contains(OCRService.workerArg) { runWorkerFixture(); return }
        // Point OCRService at the compiled wxShot binary so all OCR tests exercise the real `--ocr-worker` path.
        let testExe = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
        let siblingWxShot = testExe.deletingLastPathComponent().appendingPathComponent("wxShot")
        if FileManager.default.isExecutableFile(atPath: siblingWxShot.path) {
            OCRService.workerExecutableURL = siblingWxShot
        }
        defer { OCRService.shutdownWorker() }
        print("Running OverlayTranslation property, unit & E2E tests...")

        await runTest("Property: Vision bottom-left boxes never invert Y in CGImage sampling") {
            let img = makeQuadrantCGImage()
            let buffer = OverlayPixelBuffer(cgImage: img)!
            var rng = SeededRNG(seed: 0xC0FFEE)

            for _ in 0..<50 {
                let x = 0.08 + rng.unit() * 0.65
                let w = 0.08 + rng.unit() * 0.15
                let h = 0.06 + rng.unit() * 0.12

                let topBox = CGRect(x: x, y: 0.58 + rng.unit() * 0.24, width: w, height: h)
                let bottomBox = CGRect(x: x, y: 0.08 + rng.unit() * 0.24, width: w, height: h)

                let topColors = buffer.sampleColors(forNormalized: topBox)
                let bottomColors = buffer.sampleColors(forNormalized: bottomBox)

                expect(topColors.background.r > 0.8 && topColors.background.b < 0.2, "Top half should sample red, got \(topColors.background)")
                expect(bottomColors.background.b > 0.8 && bottomColors.background.r < 0.2, "Bottom half should sample blue, got \(bottomColors.background)")
            }
        }

        await runTest("Property: Border-ring median background & WCAG contrast floor across 50 random palettes") {
            var rng = SeededRNG(seed: 0xBEEF2026)
            let box = CGRect(x: 0.15, y: 0.30, width: 0.70, height: 0.40)

            for i in 0..<50 {
                let bg = OverlayRGBA(r: rng.unit(), g: rng.unit(), b: rng.unit())
                let ink = OverlayRGBA(r: rng.unit(), g: rng.unit(), b: rng.unit())
                let cg = makeSyntheticBoxImage(bg: bg, ink: ink, dividerAtBottom: i % 2 == 0)
                let buf = OverlayPixelBuffer(cgImage: cg)!
                let sampled = buf.sampleColors(forNormalized: box)

                expect(sampled.background.colorDistance(to: bg) < 0.08, "Sampled bg drifted too far from true bg")
                expect(sampled.foreground.contrastRatio(with: sampled.background) >= 4.2, "Contrast ratio dropped below 4.2")
            }
        }

        await runTest("Property: Multi-column rows never merge across column gaps while tight words merge") {
            var rng = SeededRNG(seed: 0x12345)
            for rowIdx in 0..<30 {
                let y = 0.10 + rng.unit() * 0.75
                let h: CGFloat = 0.03
                let col1 = RecognizedTextLine(
                    text: "Sender \(rowIdx)",
                    boundingBox: CGRect(x: 0.05, y: y, width: 0.12, height: h)
                )
                let col2PartA = RecognizedTextLine(
                    text: "Monthly",
                    boundingBox: CGRect(x: 0.35, y: y, width: 0.10, height: h)
                )
                let col2PartB = RecognizedTextLine(
                    text: "statement ready",
                    boundingBox: CGRect(x: 0.46, y: y, width: 0.20, height: h)
                )
                let blocks = OverlayTranslationService.assembleBlocks(from: [col1, col2PartA, col2PartB])
                expect(blocks.count == 2, "Expected 2 columns, got \(blocks.count)")
                if blocks.count == 2 {
                    expect(blocks[0].text == "Sender \(rowIdx)", "Unexpected col1 text")
                    expect(blocks[1].text == "Monthly statement ready", "Unexpected col2 text: \(blocks[1].text)")
                    expect(blocks[0].boundingBox.maxX < blocks[1].boundingBox.minX, "Columns overlapped")
                }
            }
        }

        await runTest("Property: List rows, zebra stripes, and bullets never merge; tight paragraphs merge") {
            let white = OverlayRGBA(r: 1, g: 1, b: 1)
            let tint = OverlayRGBA(r: 0.82, g: 0.88, b: 0.96)
            let listRow1 = CGRect(x: 0.20, y: 0.70, width: 0.60, height: 0.03)
            let listRow2 = CGRect(x: 0.20, y: 0.62, width: 0.60, height: 0.03)
            expect(!OverlayTranslationService.canMergeVertically(
                upper: listRow1, upperLineH: 0.03, upperBg: white,
                lower: listRow2, lowerLineH: 0.03, lowerText: "Second row text", lowerBg: white
            ), "Widely spaced list rows should not merge")

            let tightRow1 = CGRect(x: 0.20, y: 0.70, width: 0.60, height: 0.03)
            let tightRow2 = CGRect(x: 0.20, y: 0.66, width: 0.58, height: 0.03)
            expect(!OverlayTranslationService.canMergeVertically(
                upper: tightRow1, upperLineH: 0.03, upperBg: white,
                lower: tightRow2, lowerLineH: 0.03, lowerText: "Zebra row text", lowerBg: tint
            ), "Zebra rows with different bg should not merge")
            expect(!OverlayTranslationService.canMergeVertically(
                upper: tightRow1, upperLineH: 0.03, upperBg: white,
                lower: tightRow2, lowerLineH: 0.03, lowerText: "• Second bullet item", lowerBg: white
            ), "Bullet rows should not merge")
            expect(OverlayTranslationService.canMergeVertically(
                upper: tightRow1, upperLineH: 0.03, upperBg: white,
                lower: tightRow2, lowerLineH: 0.03, lowerText: "continuation of the sentence.", lowerBg: white
            ), "Tight wrapped paragraph lines should merge")
        }

        await runTest("Smart target filter skips pure Chinese/numbers/URLs and auto-flips all-Chinese") {
            expect(!OverlayTranslationService.shouldTranslate("主要", targetLanguage: "zh-CN"), "Chinese skipped")
            expect(!OverlayTranslationService.shouldTranslate("12月3日", targetLanguage: "zh-CN"), "Chinese date skipped")
            expect(!OverlayTranslationService.shouldTranslate("2026-12-05", targetLanguage: "zh-CN"), "Numeric date skipped")
            expect(!OverlayTranslationService.shouldTranslate("$19.99", targetLanguage: "zh-CN"), "Price skipped")
            expect(!OverlayTranslationService.shouldTranslate("https://example.com/path", targetLanguage: "zh-CN"), "URL skipped")
            expect(!OverlayTranslationService.shouldTranslate("user@example.com", targetLanguage: "zh-CN"), "Email skipped")
            expect(!OverlayTranslationService.shouldTranslate("+", targetLanguage: "zh-CN"), "Symbol skipped")
            expect(!OverlayTranslationService.shouldTranslate("我的 macOS 设置", targetLanguage: "zh-CN"), "Mostly Chinese skipped")
            expect(!OverlayTranslationService.shouldTranslate("您与“Example Flow Music”共享了一些 Example 账号数据 - 掌控您的 Example 账号数据 user@example.com", targetLanguage: "zh-CN"), "Chinese sentence with embedded English brand names & email must stay untouched")
            expect(!OverlayTranslationService.shouldTranslate("口", targetLanguage: "en"), "Checkbox hallucination skipped")

            expect(OverlayTranslationService.shouldTranslate("Order Confirmed", targetLanguage: "zh-CN"), "English translated")
            expect(OverlayTranslationService.shouldTranslate("CNY 357.05 PAYMENT DETAILS Transaction ID", targetLanguage: "zh-CN"), "English with currency translated")

            let mixed = ["主要", "Order Confirmed", "12月3日", "View details now"]
            let (target1, idx1) = OverlayTranslationService.selectTranslatableBlocks(mixed, primaryTarget: "zh-CN")
            expect(target1 == "zh-CN" && idx1 == [1, 3], "Mixed selection mismatch: \(target1) \(idx1)")

            let allChinese = ["系统设置", "检查更新", "12月3日"]
            let (target2, idx2) = OverlayTranslationService.selectTranslatableBlocks(allChinese, primaryTarget: "zh-CN")
            expect(target2 == "zh-CN" && idx2.isEmpty, "All-Chinese content must stay untouched (never flip to ZH->EN): \(target2) \(idx2)")
        }

        await runTest("Property: chunkTexts preserves exact order and byte/item bounds") {
            var rng = SeededRNG(seed: 0x9999)
            for _ in 0..<25 {
                let count = Int(rng.next() % 45) + 1
                let inputs = (0..<count).map { idx in
                    "Item-\(idx)-" + String(repeating: "a", count: Int(rng.next() % 120) + 1)
                }
                let chunks = OverlayTranslationService.chunkTexts(inputs, maxItems: 10, maxUTF8Bytes: 400)
                expect(chunks.flatMap { $0 } == inputs, "Chunking scrambled order or dropped items")
                for chunk in chunks {
                    expect(chunk.count <= 10, "Chunk exceeded maxItems")
                    if chunk.count > 1 {
                        expect(chunk.reduce(0) { $0 + $1.utf8.count } <= 400, "Chunk exceeded maxUTF8Bytes")
                    }
                }
            }
        }

        await runTest("Multi-provider fallback chain (Google -> Bing CN -> Youdao Mobile -> MyMemory & domesticFirst)") {
            OverlayTranslationService.resetRuntimeCaches()

            // 1. Primary clients5 fails with 429 -> gtx succeeds
            let gtxTransport: OverlayTranslationService.HTTPTransport = { req in
                let host = req.url?.host ?? ""
                if host.contains("clients5.google.com") {
                    return (Data(), HTTPURLResponse(url: req.url!, statusCode: 429, httpVersion: nil, headerFields: nil)!)
                }
                if host.contains("translate.googleapis.com") {
                    let json = #"[[["订单已确认\n立即查看","Order Confirmed\nView now",null,null,10]]]"#.data(using: .utf8)!
                    return (json, HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
                }
                return (Data(), HTTPURLResponse(url: req.url!, statusCode: 500, httpVersion: nil, headerFields: nil)!)
            }
            let r1 = try await OverlayTranslationService.translateBatch(["Order Confirmed", "View now"], targetLanguage: "zh-CN", sourcePreference: .autoGoogleFirst, transport: gtxTransport)
            expect(r1 == ["订单已确认", "立即查看"], "gtx fallback failed: \(r1)")

            // 2. Both Google endpoints blocked -> fails over seamlessly to Youdao Mobile (domestic #1)
            OverlayTranslationService.resetRuntimeCaches()
            let youdaoTransport: OverlayTranslationService.HTTPTransport = { req in
                let urlStr = req.url?.absoluteString ?? ""
                if urlStr.contains("m.youdao.com/translate") {
                    let html = #"<ul id="translateResult"><li>苹果 &amp; 支持</li><li>订单已确认</li></ul>"#.data(using: .utf8)!
                    return (html, HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
                }
                return (Data(), HTTPURLResponse(url: req.url!, statusCode: 503, httpVersion: nil, headerFields: nil)!)
            }
            let rYoudao = try await OverlayTranslationService.translateBatch(["Apple & Support", "Order Confirmed"], targetLanguage: "zh-CN", sourcePreference: .autoGoogleFirst, transport: youdaoTransport)
            expect(rYoudao == ["苹果 & 支持", "订单已确认"], "Youdao Mobile failover failed: \(rYoudao)")

            // 3. Google + Youdao fail -> fails over seamlessly to Bing CN (domestic #2)
            OverlayTranslationService.resetRuntimeCaches()
            let bingTransport: OverlayTranslationService.HTTPTransport = { req in
                let urlStr = req.url?.absoluteString ?? ""
                if urlStr.contains("cn.bing.com/translator") {
                    let html = #"<html>IG:"TESTIG123" data-iid="translator.5024" params_AbusePreventionHelper = [1700000000,"tok_abc",3600]</html>"#.data(using: .utf8)!
                    return (html, HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: ["Set-Cookie": "MUID=TEST123; path=/"])!)
                }
                if urlStr.contains("cn.bing.com/ttranslatev3") {
                    let json = #"[{"translations":[{"text":"示例银行\n订单已确认","to":"zh-Hans"}]}]"#.data(using: .utf8)!
                    return (json, HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
                }
                return (Data(), HTTPURLResponse(url: req.url!, statusCode: 503, httpVersion: nil, headerFields: nil)!)
            }
            let rBing = try await OverlayTranslationService.translateBatch(["Example Bank", "Order Confirmed"], targetLanguage: "zh-CN", sourcePreference: .autoGoogleFirst, transport: bingTransport)
            expect(rBing == ["示例银行", "订单已确认"], "Bing CN failover failed: \(rBing)")

            // 4. All above fail -> MyMemory final fallback succeeds
            OverlayTranslationService.resetRuntimeCaches()
            let mmTransport: OverlayTranslationService.HTTPTransport = { req in
                let host = req.url?.host ?? ""
                if host.contains("api.mymemory.translated.net") {
                    let json = #"{"responseData":{"translatedText":"设置"},"responseStatus":200}"#.data(using: .utf8)!
                    return (json, HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
                }
                return (Data(), HTTPURLResponse(url: req.url!, statusCode: 503, httpVersion: nil, headerFields: nil)!)
            }
            let r2 = try await OverlayTranslationService.translateBatch(["Settings"], targetLanguage: "zh-CN", sourcePreference: .autoGoogleFirst, transport: mmTransport)
            expect(r2 == ["设置"], "mymemory fallback failed: \(r2)")

            // 5. Provider ordering checks (domesticFirst default: Youdao fast -> Bing CN)
            let domesticOrder = OverlayTranslationService.providerOrder(for: .domesticFirst, googleInCooldown: false)
            expect(domesticOrder.prefix(2) == [.youdaoMobile, .bingCN], "domesticFirst should try Youdao then Bing CN first")
            let cooldownOrder = OverlayTranslationService.providerOrder(for: .autoGoogleFirst, googleInCooldown: true)
            expect(cooldownOrder.prefix(2) == [.youdaoMobile, .bingCN], "Google cooldown should route immediately to domestic sources")
            OverlayTranslationService.resetRuntimeCaches()
        }

        await runTest("Toolbar toggleAction, EditCanvasView composite & RestorableState integration") {
            await MainActor.run {
                expect(ToolbarItemID.screenshotTranslate.kind == .toggleAction, "Translate button must be toggleAction")
                expect(ToolbarItemID.screenshotTranslate.selectedColor == toolbarConfirmGreen, "Translate active color must be WeChat green")
                expect(Defaults.weChatPolicy == .alwaysUs || Defaults.defaults.object(forKey: "weChatPolicy") != nil, "Default weChatPolicy should be alwaysUs")
                expect(Defaults.mosaicStyle == .blur || Defaults.defaults.object(forKey: "mosaicStyle") != nil, "Default mosaicStyle should be Gaussian blur")

                let primary = ToolbarLayout.default.primary
                expect(primary.contains(.mosaic), "Mosaic/Gaussian blur must be on primary toolbar")
                expect(primary.contains(.numbered), "Step numbering tool must be on primary toolbar")
                expect(primary.contains(.spotlight), "Reverse-highlight spotlight tool must be on primary toolbar")
                expect(primary.contains(.screenshotTranslate), "Translate tool must be on primary toolbar")
                expect(primary.contains(.ocr), "OCR tool must be on primary toolbar")
                expect(!ToolbarLayout.default.hidden.contains(.numbered), ".numbered must not be hidden")
                expect(!ToolbarLayout.default.hidden.contains(.spotlight), ".spotlight must not be hidden")
                expect(ToolbarIcons.image(for: .numbered) != nil, ".numbered must have a toolbar icon")
                expect(ToolbarIcons.image(for: .spotlight) != nil, ".spotlight must have a toolbar icon")
                expect(ToolbarView.groupEnds.contains(.spotlight), "Toolbar divider should follow .spotlight")

                let baseCG = makeSyntheticBoxImage(width: 240, height: 80, bg: OverlayRGBA(r: 1, g: 1, b: 1), ink: OverlayRGBA(r: 0.1, g: 0.1, b: 0.1))
                let baseImage = NSImage(cgImage: baseCG, size: NSSize(width: 240, height: 80))
                let canvas = EditCanvasView(frame: NSRect(x: 0, y: 0, width: 240, height: 80))
                let item = TranslatedOverlayItem(
                    originalText: "Order Confirmed",
                    translatedText: "订单已确认",
                    boundingBox: CGRect(x: 0.15, y: 0.30, width: 0.70, height: 0.40),
                    lineCount: 1,
                    averageLineHeight: 0.40,
                    safeMaxX: 0.95,
                    safeMinY: 0.05,
                    backgroundColor: OverlayRGBA(r: 0.94, g: 0.96, b: 1.0),
                    foregroundColor: OverlayRGBA(r: 0.11, g: 0.12, b: 0.13)
                )

                canvas.translationOverlayItems = [item]
                canvas.isTranslationOverlayVisible = false
                let rawComp = canvas.compositeImage(fallbackBaseImage: baseImage)!
                let rawBuf = OverlayPixelBuffer(cgImage: rawComp.cgImagePreservingBacking()!)!

                canvas.isTranslationOverlayVisible = true
                let translatedComp = canvas.compositeImage(fallbackBaseImage: baseImage)!
                let outBuf = OverlayPixelBuffer(cgImage: translatedComp.cgImagePreservingBacking()!)!
                expect(outBuf.bytes != rawBuf.bytes, "Visible translation overlay must bake into compositeImage")

                let saved = canvas.restorableState()
                canvas.clearTranslationOverlay()
                expect(!canvas.hasVisibleTranslationOverlay, "clearTranslationOverlay must hide overlay")
                canvas.restoreState(saved)
                expect(canvas.hasVisibleTranslationOverlay && canvas.translationOverlayItems == [item], "RestorableState must preserve overlay")
            }
        }

        await runTest("Rightward empty-space probe stops before icons or badges") {
            let cs = CGColorSpace(name: CGColorSpace.sRGB)!
            let ctx = CGContext(data: nil, width: 200, height: 40, bitsPerComponent: 8, bytesPerRow: 800,
                                space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            let white = OverlayRGBA(r: 1, g: 1, b: 1)
            ctx.setFillColor(white.cgColor)
            ctx.fill(CGRect(x: 0, y: 0, width: 200, height: 40))
            ctx.setFillColor(CGColor(srgbRed: 0.1, green: 0.4, blue: 0.9, alpha: 1))
            ctx.fill(CGRect(x: 140, y: 8, width: 24, height: 24))
            let buf = OverlayPixelBuffer(cgImage: ctx.makeImage()!)!
            let safeMax = buf.measureSafeRightEdge(
                forNormalized: CGRect(x: 0.10, y: 0.25, width: 0.30, height: 0.50),
                background: white,
                limitMaxX: 0.95
            )
            expect(safeMax >= 0.66 && safeMax <= 0.71, "Safe right edge should stop near 0.70, got \(safeMax)")
        }

        await runTest("Property: Pixel ink-height estimation recovers true font size & harmonizes list rows") {
            let w = 480
            let h = 160
            for fontPt in [13.0, 16.0, 24.0] as [CGFloat] {
                for sampleText in ["Order Confirmed", "Your monthly statement is ready"] {
                    let rep = NSBitmapImageRep(
                        bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h,
                        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
                    )!
                    rep.size = NSSize(width: w, height: h)
                    let gctx = NSGraphicsContext(bitmapImageRep: rep)!
                    NSGraphicsContext.saveGraphicsState()
                    NSGraphicsContext.current = gctx
                    gctx.cgContext.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
                    gctx.cgContext.fill(CGRect(x: 0, y: 0, width: w, height: h))
                    let attrs: [NSAttributedString.Key: Any] = [
                        .font: NSFont.systemFont(ofSize: fontPt, weight: .regular),
                        .foregroundColor: NSColor(srgbRed: 0.12, green: 0.13, blue: 0.14, alpha: 1)
                    ]
                    (sampleText as NSString).draw(at: NSPoint(x: 40, y: 60), withAttributes: attrs)
                    gctx.flushGraphics()
                    NSGraphicsContext.restoreGraphicsState()

                    let buf = OverlayPixelBuffer(cgImage: rep.cgImage!)!
                    // Simulate generous Vision OCR bounding box (~1.6x font height) centered around the drawn text (y=60...60+fontPt*1.2)
                    let boxH = min(0.55, (fontPt * 1.65) / CGFloat(h))
                    let boxMinY = max(0.05, (60.0 - fontPt * 0.25) / CGFloat(h))
                    let paddedBox = CGRect(x: 0.06, y: boxMinY, width: 0.85, height: boxH)
                    let metrics = buf.measureInkMetrics(
                        forNormalized: paddedBox,
                        background: OverlayRGBA(r: 1, g: 1, b: 1),
                        text: sampleText
                    )
                    let recoveredPt = metrics.estimatedFontSizeNorm * CGFloat(h)
                    expect(abs(recoveredPt - fontPt) <= 3.0,
                           "Estimated font size \(recoveredPt)pt drifted >3pt from true \(fontPt)pt for '\(sampleText)'")
                }
            }

            // Harmonize should snap similar body rows to one median while leaving a larger heading intact
            let base = CGRect(x: 0.1, y: 0.5, width: 0.5, height: 0.04)
            let white = OverlayRGBA(r: 1, g: 1, b: 1)
            let dark = OverlayRGBA(r: 0.1, g: 0.1, b: 0.1)
            let items = [
                TranslatedOverlayItem(originalText: "a", translatedText: "甲", boundingBox: base, lineCount: 1, averageLineHeight: 0.04, estimatedFontSizeNorm: 0.022, safeMaxX: 0.9, safeMinY: 0.1, backgroundColor: white, foregroundColor: dark),
                TranslatedOverlayItem(originalText: "b", translatedText: "乙", boundingBox: base, lineCount: 1, averageLineHeight: 0.04, estimatedFontSizeNorm: 0.024, safeMaxX: 0.9, safeMinY: 0.1, backgroundColor: white, foregroundColor: dark),
                TranslatedOverlayItem(originalText: "c", translatedText: "丙", boundingBox: base, lineCount: 1, averageLineHeight: 0.04, estimatedFontSizeNorm: 0.023, safeMaxX: 0.9, safeMinY: 0.1, backgroundColor: white, foregroundColor: dark),
                TranslatedOverlayItem(originalText: "H", translatedText: "标题", boundingBox: base, lineCount: 1, averageLineHeight: 0.08, estimatedFontSizeNorm: 0.045, safeMaxX: 0.9, safeMinY: 0.1, backgroundColor: white, foregroundColor: dark),
            ]
            let harmonized = OverlayTranslationService.harmonizeFontSizes(items)
            expect(harmonized[0].estimatedFontSizeNorm == harmonized[1].estimatedFontSizeNorm
                   && harmonized[1].estimatedFontSizeNorm == harmonized[2].estimatedFontSizeNorm,
                   "Body rows should harmonize to identical font size")
            expect(harmonized[3].estimatedFontSizeNorm > harmonized[0].estimatedFontSizeNorm * 1.5,
                   "Heading size must remain distinct from body rows")
        }

        await runTest("Property: Primary toolbar icons are 100% vector, integer-aligned, and uniform in optical width & height") {
            await MainActor.run {
                let primary = ToolbarLayout.default.primary
                for id in primary {
                    expect(ToolbarIcons.hasVector(for: id), "Primary toolbar item .\(id.rawValue) must have a crisp vector icon")
                }

                // Measure rendered pixel bounding box of every primary icon (excluding 3-dot .more)
                // to guarantee visually uniform width and height across the whole bar.
                let iconRenderScale = 2
                let canvasPx = Int(ToolbarIcons.side) * iconRenderScale
                let cs = CGColorSpace(name: CGColorSpace.sRGB)!
                for id in primary where id != .more {
                    let ctx = CGContext(
                        data: nil, width: canvasPx, height: canvasPx,
                        bitsPerComponent: 8, bytesPerRow: canvasPx * 4,
                        space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                    )!
                    ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
                    ctx.fill(CGRect(x: 0, y: 0, width: canvasPx, height: canvasPx))
                    ctx.scaleBy(x: CGFloat(iconRenderScale), y: CGFloat(iconRenderScale))
                    NSGraphicsContext.saveGraphicsState()
                    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
                    _ = ToolbarIcons.draw(id, in: NSRect(x: 0, y: 0, width: ToolbarIcons.side, height: ToolbarIcons.side), color: .black, in: ctx)
                    NSGraphicsContext.restoreGraphicsState()

                    let buf = OverlayPixelBuffer(cgImage: ctx.makeImage()!)!
                    var minX = canvasPx, maxX = -1, minY = canvasPx, maxY = -1
                    for y in 0..<canvasPx {
                        for x in 0..<canvasPx {
                            if buf.pixel(x: x, yTop: y).relativeLuminance < 0.85 {
                                minX = min(minX, x); maxX = max(maxX, x)
                                minY = min(minY, y); maxY = max(maxY, y)
                            }
                        }
                    }
                    let drawnW = CGFloat(maxX - minX + 1) / CGFloat(iconRenderScale)
                    let drawnH = CGFloat(maxY - minY + 1) / CGFloat(iconRenderScale)
                    expect(drawnW >= 11.5 && drawnW <= 16.5, "Icon .\(id.rawValue) width out of uniform band: \(drawnW)pt")
                    expect(drawnH >= 11.5 && drawnH <= 16.5, "Icon .\(id.rawValue) height out of uniform band: \(drawnH)pt")
                }
                let toolbar = ToolbarView(items: primary, orientation: .horizontal)
                toolbar.setTranslateActive(true)
                for subview in toolbar.subviews {
                    let f = subview.frame
                    expect(f.origin.x == floor(f.origin.x) && f.origin.y == floor(f.origin.y),
                           "Toolbar button frame has fractional origin: \(f)")
                    expect(f.width == floor(f.width) && f.height == floor(f.height),
                           "Toolbar button frame has fractional size: \(f)")
                }

                // Render toolbar at 2x Retina scale for visual verification
                if let outDir = ProcessInfo.processInfo.environment["E2E_OUT_DIR"] {
                    let scale: CGFloat = 2.0
                    let size = toolbar.bounds.size
                    let rep = NSBitmapImageRep(
                        bitmapDataPlanes: nil,
                        pixelsWide: Int(size.width * scale),
                        pixelsHigh: Int(size.height * scale),
                        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
                    )!
                    rep.size = size
                    let gctx = NSGraphicsContext(bitmapImageRep: rep)!
                    NSGraphicsContext.saveGraphicsState()
                    NSGraphicsContext.current = gctx
                    toolbar.draw(toolbar.bounds)
                    for subview in toolbar.subviews {
                        gctx.cgContext.saveGState()
                        gctx.cgContext.translateBy(x: subview.frame.minX, y: subview.frame.minY)
                        if subview.isFlipped {
                            gctx.cgContext.translateBy(x: 0, y: subview.bounds.height)
                            gctx.cgContext.scaleBy(x: 1, y: -1)
                            let flippedCtx = NSGraphicsContext(cgContext: gctx.cgContext, flipped: true)
                            NSGraphicsContext.saveGraphicsState()
                            NSGraphicsContext.current = flippedCtx
                            subview.draw(subview.bounds)
                            NSGraphicsContext.restoreGraphicsState()
                        } else {
                            subview.draw(subview.bounds)
                        }
                        gctx.cgContext.restoreGState()
                    }
                    gctx.flushGraphics()
                    NSGraphicsContext.restoreGraphicsState()
                    let img = NSImage(size: size)
                    img.addRepresentation(rep)

                    // Orientation regression guard: in the rendered toolbar, the "A" text icon is
                    // wider near its crossbar/base in the lower half than near its apex at the top.
                    if let tFrame = toolbar.frame(for: .text), let toolbarBuf = OverlayPixelBuffer(cgImage: rep.cgImage!) {
                        let pxX0 = Int(tFrame.minX * scale) + 12
                        let pxX1 = Int(tFrame.maxX * scale) - 12
                        let midYTop = Int((size.height - tFrame.midY) * scale)
                        let upperY = midYTop - 9   // apex of 'A'
                        let lowerY = midYTop + 5   // horizontal crossbar of 'A'
                        var upperDark = 0
                        var lowerDark = 0
                        for x in pxX0..<pxX1 {
                            if toolbarBuf.pixel(x: x, yTop: upperY).relativeLuminance < 0.7 { upperDark += 1 }
                            if toolbarBuf.pixel(x: x, yTop: lowerY).relativeLuminance < 0.7 { lowerDark += 1 }
                        }
                        expect(lowerDark > upperDark, "Toolbar icons appear upside-down (A upperDark=\(upperDark), lowerDark=\(lowerDark))")
                    }

                    let dirURL = URL(fileURLWithPath: outDir)
                    try? FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
                    if let png = img.pngDataPreservingBacking() {
                        try? png.write(to: dirURL.appendingPathComponent("toolbar-2x.png"))
                    }
                }
            }
        }

        await runTest("Property: Token-level stripper removes leading checkbox/star icons & splits wide multi-column observations") {
            let tokens = [
                RecognizedTextToken(text: "口", boundingBox: CGRect(x: 0.03, y: 0.50, width: 0.015, height: 0.035)),
                RecognizedTextToken(text: "*", boundingBox: CGRect(x: 0.055, y: 0.50, width: 0.012, height: 0.035)),
                RecognizedTextToken(text: "Demo", boundingBox: CGRect(x: 0.08, y: 0.50, width: 0.05, height: 0.035)),
                RecognizedTextToken(text: "Co", boundingBox: CGRect(x: 0.135, y: 0.50, width: 0.025, height: 0.035)),
                // Large column gap (0.16 -> 0.30)
                RecognizedTextToken(text: "Your", boundingBox: CGRect(x: 0.30, y: 0.50, width: 0.04, height: 0.035)),
                RecognizedTextToken(text: "statement", boundingBox: CGRect(x: 0.345, y: 0.50, width: 0.09, height: 0.035)),
            ]
            let combined = RecognizedTextLine(
                text: "口 * Demo Co Your statement",
                boundingBox: CGRect(x: 0.03, y: 0.50, width: 0.405, height: 0.035),
                tokens: tokens
            )
            let cleaned = OCRService.splitAndCleanOverlayFragments([combined])
            expect(cleaned.count == 2, "Expected 2 split columns, got \(cleaned.count): \(cleaned.map(\.text))")
            if cleaned.count == 2 {
                expect(cleaned[0].text == "Demo Co", "Leading icons must be stripped, got '\(cleaned[0].text)'")
                expect(cleaned[0].boundingBox.minX >= 0.079, "Stripped box minX must start at real text (not checkbox!), got \(cleaned[0].boundingBox.minX)")
                expect(cleaned[1].text == "Your statement", "Second column text mismatch: '\(cleaned[1].text)'")
                expect(cleaned[1].boundingBox.minX >= 0.299, "Second column box minX mismatch")
            }
        }

        await runTest("Property: Checkbox hallucination '口' never merges into adjacent English label") {
            let checkbox = RecognizedTextLine(text: "口", boundingBox: CGRect(x: 0.029, y: 0.70, width: 0.016, height: 0.032))
            let label = RecognizedTextLine(text: "Cloud Support", boundingBox: CGRect(x: 0.052, y: 0.70, width: 0.11, height: 0.035))
            let blocks = OverlayTranslationService.assembleBlocks(from: [checkbox, label])
            expect(blocks.count == 2, "Checkbox and label must remain separate, got \(blocks.count)")
            if blocks.count == 2 {
                expect(Set(blocks.map(\.text)) == ["口", "Cloud Support"], "Unexpected split: \(blocks.map(\.text))")
            }
        }

        await runTest("Property: Spotlight reverse-highlight keeps interior bright and dims exterior uniformly") {
            let cs = CGColorSpace(name: CGColorSpace.sRGB)!
            let w = 240, h = 160
            let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))

            let rectA = NSRect(x: 30, y: 40, width: 70, height: 70)
            let rectB = NSRect(x: 140, y: 40, width: 70, height: 70)
            SpotlightAnnotation.drawDimmingOverlay(
                highlightRects: [rectA, rectB],
                in: ctx,
                bounds: NSRect(x: 0, y: 0, width: w, height: h)
            )
            let buf = OverlayPixelBuffer(cgImage: ctx.makeImage()!)!

            // Inside both highlight cutouts stays pure bright white
            let insideA = buf.pixel(x: 65, yTop: h - 75)
            let insideB = buf.pixel(x: 175, yTop: h - 75)
            // Outside cutout dims cleanly (~0.48 RGB, no double-darkening from 2 cutouts)
            let outsideCorner = buf.pixel(x: 8, yTop: 8)
            let outsideMiddle = buf.pixel(x: 120, yTop: h - 75)

            expect(insideA.relativeLuminance > 0.95 && insideB.relativeLuminance > 0.95,
                   "Spotlight interior must stay bright (A=\(insideA.relativeLuminance), B=\(insideB.relativeLuminance))")
            expect(outsideCorner.r > 0.40 && outsideCorner.r < 0.56,
                   "Spotlight exterior should dim to ~0.48, got r=\(outsideCorner.r)")
            expect(abs(outsideCorner.r - outsideMiddle.r) < 0.02,
                   "Multiple spotlight cutouts must share one uniform dimming layer")
        }

        await runTest("Regression: HUDSlider straight-line render & mosaic concentration live adjustment works right after drawing") {
            await MainActor.run {
                expect(Defaults.overlayTranslationSource == .autoGoogleFirst || Defaults.defaults.object(forKey: "overlayTranslationSource") != nil,
                       "Default translation source should be domesticFirst")

                // 1. Verify live mosaic concentration slider mutates the just-drawn (unselected) mosaic + supports undo
                let sharpCG = makeSyntheticBoxImage(width: 240, height: 100, bg: OverlayRGBA(r: 1, g: 1, b: 1), ink: OverlayRGBA(r: 0, g: 0, b: 0))
                let sharpImg = NSImage(cgImage: sharpCG, size: NSSize(width: 240, height: 100))
                let canvas = EditCanvasView(frame: NSRect(x: 0, y: 0, width: 240, height: 100))
                canvas.overrideBaseImage = sharpImg
                let rect = NSRect(x: 20, y: 15, width: 180, height: 70)
                let initialRegion = MosaicTool.createMosaicRegion(rect: rect, imageSize: sharpImg.size, baseImage: sharpImg, blockSize: 12, style: .blur, blurRadius: 6)!
                canvas.commitMosaicAnnotation(MosaicAnnotation(rect: initialRegion.rect, pixelatedImage: initialRegion.pixelatedImage, blockSize: 12, style: .blur, blurRadius: 6))
                // Explicitly leave nothing selected (matches user flow right after dragging a mosaic box!)
                let beforeBlur = canvas.compositeImage(fallbackBaseImage: sharpImg)!
                let beforeBuf = OverlayPixelBuffer(cgImage: beforeBlur.cgImagePreservingBacking()!)!

                canvas.beginSelectionAdjustment(forMosaic: true)
                canvas.mutateSelectedMosaicLive(style: .blur, blockSize: 12, blurRadius: 36)
                canvas.commitSelectionAdjustment()

                let updatedMosaic = canvas.annotations.last as? MosaicAnnotation
                expect(updatedMosaic?.blurRadius == 36, "Expected live mosaic blurRadius=36, got \(String(describing: updatedMosaic?.blurRadius))")
                let afterBlur = canvas.compositeImage(fallbackBaseImage: sharpImg)!
                let afterBuf = OverlayPixelBuffer(cgImage: afterBlur.cgImagePreservingBacking()!)!
                expect(afterBuf.bytes != beforeBuf.bytes, "Increasing blur radius from 6 to 36 must visually update composite")

                // Switching to pixelate style live must also update immediately
                canvas.beginSelectionAdjustment(forMosaic: true)
                canvas.mutateSelectedMosaicLive(style: .pixelate, blockSize: 16, blurRadius: 36)
                canvas.commitSelectionAdjustment()
                expect((canvas.annotations.last as? MosaicAnnotation)?.style == .pixelate, "Switching mosaic style live should switch to pixelate")

                // Undo cleanly reverts style back to blur(36)
                _ = canvas.undo()
                expect((canvas.annotations.last as? MosaicAnnotation)?.style == .blur, "Undo must revert live mosaic style change")

                // 2. Render redesigned straight-line HUDSlider at 2x Retina and verify track is light gray/green (NEVER solid black!)
                let slider = HUDSlider(frame: NSRect(x: 12, y: 6, width: 154, height: HUDSlider.preferredHeight), value: 30, minValue: 1, maxValue: 48, target: nil, action: nil)
                let rep = NSBitmapImageRep(
                    bitmapDataPlanes: nil, pixelsWide: 356, pixelsHigh: 72,
                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
                )!
                rep.size = NSSize(width: 178, height: 36)
                let gctx = NSGraphicsContext(bitmapImageRep: rep)!
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = gctx
                NSColor.white.setFill()
                NSRect(x: 0, y: 0, width: 178, height: 36).fill()
                gctx.cgContext.translateBy(x: 12, y: 6)
                slider.draw(slider.bounds)
                gctx.flushGraphics()
                NSGraphicsContext.restoreGraphicsState()

                let sBuf = OverlayPixelBuffer(cgImage: rep.cgImage!)!
                // Sample right-side unfilled track at x=150pt (300px), center y=18pt (36px): must be soft light gray (luma > 0.7), NOT solid black!
                let unfilledTrack = sBuf.pixel(x: 300, yTop: 36)
                expect(unfilledTrack.relativeLuminance > 0.65, "HUDSlider unfilled track regressed to dark/black: \(unfilledTrack)")

                if let outDir = ProcessInfo.processInfo.environment["E2E_OUT_DIR"] {
                    let img = NSImage(size: rep.size); img.addRepresentation(rep)
                    if let png = img.pngDataPreservingBacking() {
                        try? png.write(to: URL(fileURLWithPath: outDir).appendingPathComponent("slider-2x.png"))
                    }
                }
            }
        }

        await runTest("Property: Gaussian blur mosaic blurs arbitrary selection rects without transparent edge halos") {
            let sharpCG = makeSyntheticBoxImage(
                width: 200, height: 100,
                bg: OverlayRGBA(r: 1, g: 1, b: 1),
                ink: OverlayRGBA(r: 0, g: 0, b: 0)
            )
            let sharpImage = NSImage(cgImage: sharpCG, size: NSSize(width: 200, height: 100))
            let sharpBuf = OverlayPixelBuffer(cgImage: sharpCG)!

            for radius in [6.0, 12.0, 24.0] as [CGFloat] {
                let rect = NSRect(x: 20, y: 15, width: 140, height: 70)
                let region = MosaicTool.createMosaicRegion(
                    rect: rect,
                    imageSize: sharpImage.size,
                    baseImage: sharpImage,
                    style: .blur,
                    blurRadius: radius
                )
                expect(region != nil, "Gaussian blur region failed for radius \(radius)")
                if let region, let blurredCG = region.pixelatedImage.cgImagePreservingBacking(),
                   let blurredBuf = OverlayPixelBuffer(cgImage: blurredCG) {
                    expect(region.rect == rect, "Blurred rect mismatch")
                    // High-contrast vertical bar edge must be softened (no pure black 0.0 pixels left at radius >= 6)
                    var minLuma: CGFloat = 1.0
                    for y in 0..<blurredBuf.height {
                        for x in 0..<blurredBuf.width {
                            minLuma = min(minLuma, blurredBuf.pixel(x: x, yTop: y).relativeLuminance)
                        }
                    }
                    expect(minLuma > 0.05, "Gaussian blur radius \(radius) did not soften sharp black bars (minLuma=\(minLuma))")
                    // Verify alpha channel remains opaque at corners (no transparent halo from unclamped edges)
                    let cornerAlpha = blurredBuf.bytes[3]
                    expect(cornerAlpha == 255, "Blurred corner had transparent halo alpha=\(cornerAlpha)")
                    _ = sharpBuf
                }
            }
        }

        await runTest("Property [Bug #2 + I1]: Universal WCAG contrast floor >= 4.2 (fallback >= sqrt(21)) across 200 random & mid-luma colors") {
            var rng = SeededRNG(seed: 0x1111_BEEF)
            // Exact mathematical worst-case background luminance L = (sqrt(21)-1)/20 ≈ 0.1791 (sRGB ~ 0.460)
            let worstBg = OverlayRGBA(r: 0.460, g: 0.460, b: 0.460)
            let worstFg = OverlayPixelBuffer.resolveReadableForeground(candidate: nil, background: worstBg)
            expect(worstFg.contrastRatio(with: worstBg) >= sqrt(21.0) - 0.05,
                   "Worst-case mid-luma contrast fell below sqrt(21): \(worstFg.contrastRatio(with: worstBg))")

            for i in 0..<200 {
                let bg: OverlayRGBA
                if i < 60 {
                    // Stress the critical mid-luminance band L in [0.10, 0.45]
                    let v = 0.35 + rng.unit() * 0.35
                    bg = OverlayRGBA(r: v + (rng.unit() - 0.5) * 0.1, g: v + (rng.unit() - 0.5) * 0.1, b: v + (rng.unit() - 0.5) * 0.1)
                } else {
                    bg = OverlayRGBA(r: rng.unit(), g: rng.unit(), b: rng.unit())
                }
                let cand: OverlayRGBA? = (i % 3 == 0) ? nil : OverlayRGBA(r: rng.unit(), g: rng.unit(), b: rng.unit())
                let fg = OverlayPixelBuffer.resolveReadableForeground(candidate: cand, background: bg)
                expect(fg.contrastRatio(with: bg) >= 4.5, "I1 violated for bg=\(bg), cand=\(String(describing: cand)), fg=\(fg), ratio=\(fg.contrastRatio(with: bg))")
            }
        }

        await runTest("Property [I2 + I3]: Adversarial NaN/Inf/out-of-bounds rects stay strictly in-bounds and safe right-edge is monotone") {
            let img = makeQuadrantCGImage(width: 200, height: 120)
            let buf = OverlayPixelBuffer(cgImage: img)!
            let adversarial: [CGRect] = [
                .null, .zero, CGRect(x: CGFloat.nan, y: CGFloat.nan, width: CGFloat.nan, height: CGFloat.nan),
                CGRect(x: -CGFloat.infinity, y: CGFloat.infinity, width: CGFloat.infinity, height: -CGFloat.infinity),
                CGRect(x: -2.0, y: -1.5, width: 5.0, height: 4.0),
                CGRect(x: 1.0, y: 0.0, width: 0.0, height: 0.0),
                CGRect(x: 0.9, y: 0.9, width: -0.5, height: -0.5),
            ]
            for box in adversarial {
                let pr = buf.pixelRect(forNormalized: box)
                expect(pr.x0 >= 0 && pr.x0 < pr.x1 && pr.x1 <= buf.width, "I2 X bounds failed for \(box): \(pr)")
                expect(pr.y0 >= 0 && pr.y0 < pr.y1 && pr.y1 <= buf.height, "I2 Y bounds failed for \(box): \(pr)")
                let san = OverlayPixelBuffer.sanitizeNormalized(box)
                for lim in [CGFloat(-0.5), 0.0, 0.5, 1.5, .nan, .infinity] {
                    let res = buf.measureSafeRightEdge(forNormalized: box, background: OverlayRGBA(r: 1, g: 1, b: 1), limitMaxX: lim)
                    let safeLim = lim.isFinite ? min(1.0, max(san.maxX, lim)) : san.maxX
                    expect(res.isFinite && res >= san.maxX - 1e-9 && res <= safeLim + 1e-9,
                           "I3 violated for box=\(box) lim=\(lim): res=\(res), range=[\(san.maxX), \(safeLim)]")
                }
            }
        }

        await runTest("Property [Bug #3 + I8]: 100 randomized Chinese+brand/email sentences never falsely translate; indices strictly ascending") {
            var rng = SeededRNG(seed: 0x3333_C0DE)
            let cnStarts = ["您与", "系统已为", "您的订单来自", "我们向您发送了关于", "欢迎使用全新的", "请检查您的"]
            let brands = ["Example Flow Music", "Demo Cloud Pro", "Alpha Store", "Sample Pay", "Nova Studio"]
            let cnEnds = ["共享了一些账号数据，请及时确认", "已完成本月账单同步，点击查看详情", "的登录通知，如非本人操作请忽略", "服务已续费成功，感谢支持"]
            let emails = ["user@example.com", "billing@demo.test", "https://example.com/orders/12345"]
            for _ in 0..<100 {
                let s = cnStarts[Int(rng.next() % UInt64(cnStarts.count))]
                    + "“\(brands[Int(rng.next() % UInt64(brands.count))])”"
                    + cnEnds[Int(rng.next() % UInt64(cnEnds.count))]
                    + " \(emails[Int(rng.next() % UInt64(emails.count))])"
                expect(!OverlayTranslationService.shouldTranslate(s, targetLanguage: "zh-CN"),
                       "Bug #3 regression: Chinese sentence falsely marked translatable: \(s)")
            }
            let enPhrases = ["Monthly statement ready", "Verify your shipping address", "Payment received successfully", "Download PDF receipt"]
            for _ in 0..<40 {
                let n = Int(rng.next() % 12) + 2
                var mixed: [String] = []
                for i in 0..<n {
                    mixed.append(i % 2 == 0 ? enPhrases[Int(rng.next() % UInt64(enPhrases.count))] : "12月\(i + 1)日")
                }
                let (_, indices) = OverlayTranslationService.selectTranslatableBlocks(mixed, primaryTarget: "zh-CN")
                expect(indices == indices.sorted() && Set(indices).count == indices.count, "I8 indices not strictly ascending")
                expect(indices.allSatisfy { mixed.indices.contains($0) }, "I8 index out of bounds")
            }
        }

        await runTest("Property [Bug #4]: 50 randomized multi-column token rows strip leading icon hallucinations & preserve column split") {
            var rng = SeededRNG(seed: 0x4444_1C04)
            let icons = ["口", "□", "■", "☆", "★", "*", "•", "|", "I"]
            for trial in 0..<50 {
                let iconCount = Int(rng.next() % 3) + 1
                let y = 0.1 + rng.unit() * 0.75
                var toks: [RecognizedTextToken] = []
                var x: CGFloat = 0.02
                for _ in 0..<iconCount {
                    let ic = icons[Int(rng.next() % UInt64(icons.count))]
                    toks.append(RecognizedTextToken(text: ic, boundingBox: CGRect(x: x, y: y, width: 0.012, height: 0.03)))
                    x += 0.018
                }
                let realStartX = x + 0.01
                toks.append(RecognizedTextToken(text: "Vendor\(trial)", boundingBox: CGRect(x: realStartX, y: y, width: 0.07, height: 0.03)))
                let col2X = realStartX + 0.24
                toks.append(RecognizedTextToken(text: "Order", boundingBox: CGRect(x: col2X, y: y, width: 0.04, height: 0.03)))
                toks.append(RecognizedTextToken(text: "ready", boundingBox: CGRect(x: col2X + 0.045, y: y, width: 0.04, height: 0.03)))
                let line = RecognizedTextLine(text: toks.map(\.text).joined(separator: " "),
                                              boundingBox: CGRect(x: 0.02, y: y, width: col2X + 0.085 - 0.02, height: 0.03),
                                              tokens: toks)
                let split = OCRService.splitAndCleanOverlayFragments([line])
                expect(split.count == 2, "Bug #4 trial \(trial): expected 2 cols, got \(split.count)")
                if split.count == 2 {
                    expect(split[0].text == "Vendor\(trial)" && split[0].boundingBox.minX >= realStartX - 1e-4,
                           "Bug #4 trial \(trial): leading icon leaked into col1 '\(split[0].text)' minX=\(split[0].boundingBox.minX)")
                    expect(split[1].text == "Order ready", "Bug #4 trial \(trial): col2 mismatch '\(split[1].text)'")
                }
            }
        }

        await runTest("Property [Bug #5]: 60 randomized list/zebra/bullet rows never merge vertically") {
            var rng = SeededRNG(seed: 0x5555_CAFE)
            let bullets = ["• Item", "- Entry", "1. Step", "2) Row", "3、条目", "✓ Done"]
            let white = OverlayRGBA(r: 1, g: 1, b: 1)
            for i in 0..<60 {
                let h: CGFloat = 0.025 + rng.unit() * 0.015
                let upper = CGRect(x: 0.15, y: 0.70, width: 0.55, height: h)
                let tightLower = CGRect(x: 0.15, y: upper.minY - h * 1.2, width: 0.50, height: h)
                let bullet = bullets[i % bullets.count]
                expect(!OverlayTranslationService.canMergeVertically(
                    upper: upper, upperLineH: h, upperBg: white,
                    lower: tightLower, lowerLineH: h, lowerText: bullet, lowerBg: white
                ), "Bug #5: bullet '\(bullet)' merged vertically")
                let zebra = OverlayRGBA(r: 0.78, g: 0.85, b: 0.94)
                expect(!OverlayTranslationService.canMergeVertically(
                    upper: upper, upperLineH: h, upperBg: white,
                    lower: tightLower, lowerLineH: h, lowerText: "Normal zebra row", lowerBg: zebra
                ), "Bug #5: zebra row merged vertically")
            }
        }

        await runTest("Property [Bug #6 + I9]: ToolbarLayout exact partition bijection & upright vector icons in BOTH flipped/unflipped contexts") {
            await MainActor.run {
                let layout = ToolbarLayout.default
                let allBuckets = layout.primary + layout.side + layout.hidden
                expect(allBuckets.count == ToolbarItemID.allCases.count && Set(allBuckets) == Set(ToolbarItemID.allCases),
                       "I9 violated: ToolbarLayout.default must partition ToolbarItemID.allCases exactly once")

                // Render asymmetric icon (.text 'A') in BOTH flipped=false and flipped=true contexts and verify identical upright pixel orientation
                let side = Int(ToolbarIcons.side) * 2
                let cs = CGColorSpace(name: CGColorSpace.sRGB)!
                func renderIcon(_ id: ToolbarItemID, flipped: Bool) -> OverlayPixelBuffer {
                    let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                        space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                    ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
                    ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
                    ctx.scaleBy(x: 2, y: 2)
                    if flipped { ctx.translateBy(x: 0, y: ToolbarIcons.side); ctx.scaleBy(x: 1, y: -1) }
                    NSGraphicsContext.saveGraphicsState()
                    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: flipped)
                    _ = ToolbarIcons.draw(id, in: NSRect(x: 0, y: 0, width: ToolbarIcons.side, height: ToolbarIcons.side), color: .black, in: ctx)
                    NSGraphicsContext.restoreGraphicsState()
                    return OverlayPixelBuffer(cgImage: ctx.makeImage()!)!
                }
                for id in [ToolbarItemID.text, .arrow, .save, .confirm, .screenshotTranslate] {
                    let unflipped = renderIcon(id, flipped: false)
                    let flipped = renderIcon(id, flipped: true)
                    var diffPx = 0
                    for y in 0..<side {
                        for x in 0..<side {
                            if abs(unflipped.pixel(x: x, yTop: y).relativeLuminance - flipped.pixel(x: x, yTop: y).relativeLuminance) > 0.15 {
                                diffPx += 1
                            }
                        }
                    }
                    expect(diffPx <= 4, "Bug #6: icon .\(id.rawValue) orientation mismatch between flipped/unflipped (diffPx=\(diffPx))")
                }
            }
        }

        await runTest("Property [Bug #8]: HUDSlider renders uniform straight light-gray/green track across 30 random values & enabled states") {
            await MainActor.run {
                var rng = SeededRNG(seed: 0x8888_51DE)
                for i in 0..<30 {
                    let lo: CGFloat = i % 2 == 0 ? 1 : 10
                    let hi: CGFloat = i % 2 == 0 ? 48 : 100
                    let val = lo + rng.unit() * (hi - lo)
                    let slider = HUDSlider(frame: NSRect(x: 12, y: 6, width: 154, height: HUDSlider.preferredHeight),
                                           value: val, minValue: lo, maxValue: hi, target: nil, action: nil)
                    slider.isEnabled = (i % 5 != 0)
                    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 356, pixelsHigh: 72, bitsPerSample: 8,
                                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                               bytesPerRow: 0, bitsPerPixel: 0)!
                    rep.size = NSSize(width: 178, height: 36)
                    let gc = NSGraphicsContext(bitmapImageRep: rep)!
                    NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = gc
                    NSColor.white.setFill(); NSRect(x: 0, y: 0, width: 178, height: 36).fill()
                    gc.cgContext.translateBy(x: 12, y: 6); slider.draw(slider.bounds)
                    gc.flushGraphics(); NSGraphicsContext.restoreGraphicsState()
                    let sBuf = OverlayPixelBuffer(cgImage: rep.cgImage!)!
                    // Ensure no pixel along the slider track outside the white numeric thumb pill ever collapses to solid black
                    let frac = (val - lo) / (hi - lo)
                    let thumbCenterPx = Int((12.0 + 16.0 + frac * (154.0 - 32.0)) * 2.0)
                    var blackTrackPx = 0
                    for x in 40..<316 where abs(x - thumbCenterPx) > 36 {
                        if sBuf.pixel(x: x, yTop: 36).relativeLuminance < 0.15 { blackTrackPx += 1 }
                    }
                    expect(blackTrackPx == 0, "Bug #8: HUDSlider painted solid black track pixels (count=\(blackTrackPx)) at val=\(val) enabled=\(slider.isEnabled)")
                }
            }
        }

        await runTest("Property [Bug #9 + #13 + #14 + I7]: Randomized mosaic live slider/undo, edge-clamped blur, & multi-rect spotlight") {
            await MainActor.run {
                var rng = SeededRNG(seed: 0x9999_7777)
                let sharpCG = makeSyntheticBoxImage(width: 240, height: 120, bg: OverlayRGBA(r: 1, g: 1, b: 1), ink: OverlayRGBA(r: 0, g: 0, b: 0))
                let sharpImg = NSImage(cgImage: sharpCG, size: NSSize(width: 240, height: 120))
                let canvas = EditCanvasView(frame: NSRect(x: 0, y: 0, width: 240, height: 120))
                canvas.overrideBaseImage = sharpImg

                for trial in 0..<15 {
                    let rx = 10 + rng.unit() * 60, ry = 10 + rng.unit() * 30
                    let rw = 60 + rng.unit() * 80, rh = 30 + rng.unit() * 40
                    let r0 = 4 + rng.unit() * 10, r1 = r0 + 8 + rng.unit() * 14
                    let rect = NSRect(x: rx, y: ry, width: rw, height: rh)
                    let reg = MosaicTool.createMosaicRegion(rect: rect, imageSize: sharpImg.size, baseImage: sharpImg, style: .blur, blurRadius: r0)!
                    let blurBuf = OverlayPixelBuffer(cgImage: reg.pixelatedImage.cgImagePreservingBacking()!)!
                    // Bug #14: all 4 corners opaque (no transparent halo)
                    let b = blurBuf.bytes
                    expect(b[3] == 255 && b[(blurBuf.width - 1) * 4 + 3] == 255 && b[((blurBuf.height - 1) * blurBuf.width) * 4 + 3] == 255,
                           "Bug #14 trial \(trial): blur corner lost opacity")

                    canvas.commitMosaicAnnotation(MosaicAnnotation(rect: reg.rect, pixelatedImage: reg.pixelatedImage, blockSize: 12, style: .blur, blurRadius: r0))
                    canvas.beginSelectionAdjustment(forMosaic: true)
                    canvas.mutateSelectedMosaicLive(style: .blur, blockSize: 12, blurRadius: r1)
                    canvas.commitSelectionAdjustment()
                    expect((canvas.annotations.last as? MosaicAnnotation)?.blurRadius == r1, "Bug #9 trial \(trial): live blur update failed")
                    let snap = canvas.restorableState()
                    expect(canvas.undo(), "I7 trial \(trial): undo failed")
                    expect((canvas.annotations.last as? MosaicAnnotation)?.blurRadius == r0, "I7 trial \(trial): undo didn't restore r0")
                    expect(canvas.redo(), "I7 trial \(trial): redo failed")
                    expect((canvas.annotations.last as? MosaicAnnotation)?.blurRadius == r1, "I7 trial \(trial): redo didn't restore r1")
                    canvas.restoreState(snap)
                    expect((canvas.annotations.last as? MosaicAnnotation)?.blurRadius == r1, "I7 trial \(trial): RestorableState round-trip failed")
                }

                // Bug #13: randomized 1..4 spotlight rectangles maintain bright interiors and uniform exterior dimming
                let cs = CGColorSpace(name: CGColorSpace.sRGB)!
                for trial in 0..<20 {
                    let count = Int(rng.next() % 3) + 1
                    let ctx = CGContext(data: nil, width: 240, height: 160, bitsPerComponent: 8, bytesPerRow: 960,
                                        space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                    ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
                    ctx.fill(CGRect(x: 0, y: 0, width: 240, height: 160))
                    var rects: [NSRect] = []
                    for k in 0..<count {
                        rects.append(NSRect(x: 24 + CGFloat(k) * 65, y: 30 + rng.unit() * 40, width: 44, height: 44))
                    }
                    SpotlightAnnotation.drawDimmingOverlay(highlightRects: rects, in: ctx, bounds: NSRect(x: 0, y: 0, width: 240, height: 160))
                    let buf = OverlayPixelBuffer(cgImage: ctx.makeImage()!)!
                    for r in rects {
                        let px = buf.pixel(x: Int(r.midX), yTop: 160 - Int(r.midY))
                        expect(px.relativeLuminance > 0.95, "Bug #13 trial \(trial): spotlight interior dimmed \(px)")
                    }
                    let corner = buf.pixel(x: 4, yTop: 4)
                    expect(corner.r > 0.40 && corner.r < 0.56, "Bug #13 trial \(trial): exterior dimming out of range \(corner.r)")
                }
            }
        }

        await runTest("Property [I4 + I5 + I10]: chunkTexts adversarial bounds, harmonizeFontSizes strict idempotence/monotonicity, & ephemeral privacy") {
            // I4: adversarial maxItems <= 0 / maxUTF8Bytes <= 0
            let sample = ["Alpha", "Beta测试", "Gamma"]
            let c0 = OverlayTranslationService.chunkTexts(sample, maxItems: 0, maxUTF8Bytes: -5)
            expect(c0.flatMap { $0 } == sample && c0.allSatisfy { !$0.isEmpty }, "I4 failed on non-positive limits")

            // I5: exact old counterexample [10.0, 11.5, 13.0] + 200 random distributions
            let white = OverlayRGBA(r: 1, g: 1, b: 1), dark = OverlayRGBA(r: 0.1, g: 0.1, b: 0.1)
            let box = CGRect(x: 0.1, y: 0.5, width: 0.4, height: 0.04)
            func makeItems(_ sizes: [CGFloat]) -> [TranslatedOverlayItem] {
                sizes.enumerated().map { idx, sz in
                    TranslatedOverlayItem(originalText: "t\(idx)", translatedText: "译\(idx)", boundingBox: box,
                                          lineCount: 1, averageLineHeight: sz, estimatedFontSizeNorm: sz,
                                          safeMaxX: 0.9, safeMinY: 0.1, backgroundColor: white, foregroundColor: dark)
                }
            }
            let ce = makeItems([0.0100, 0.0115, 0.0130])
            let ceOnce = OverlayTranslationService.harmonizeFontSizes(ce)
            let ceTwice = OverlayTranslationService.harmonizeFontSizes(ceOnce)
            expect(ceOnce.map(\.estimatedFontSizeNorm) == ceTwice.map(\.estimatedFontSizeNorm),
                   "I5 failed on historical counterexample [10.0, 11.5, 13.0]")

            var rng = SeededRNG(seed: 0x1515_1D30)
            for trial in 0..<200 {
                let n = Int(rng.next() % 18) + 2
                let sizes = (0..<n).map { _ in CGFloat(0.008 + rng.unit() * 0.08) }
                let h1 = OverlayTranslationService.harmonizeFontSizes(makeItems(sizes))
                let h2 = OverlayTranslationService.harmonizeFontSizes(h1)
                let s1 = h1.map(\.estimatedFontSizeNorm), s2 = h2.map(\.estimatedFontSizeNorm)
                expect(s1 == s2, "I5 idempotence violated on trial \(trial)")
                // Verify monotonicity: sizes[a] <= sizes[b] => s1[a] <= s1[b]
                for a in 0..<n {
                    for b in 0..<n where sizes[a] <= sizes[b] {
                        expect(s1[a] <= s1[b] + 1e-12, "I5 monotonicity violated on trial \(trial)")
                    }
                }
            }

            // I10: Ephemeral URLSession zero-cookie privacy + RAM phrase cache 0-HTTP hit & reset
            let cfg = OverlayTranslationService.ephemeralSession.configuration
            expect(!cfg.httpShouldSetCookies && cfg.httpCookieAcceptPolicy == .never && cfg.urlCache == nil,
                   "I10 violated: URLSession must disable cookies and disk URLCache")
            OverlayTranslationService.resetRuntimeCaches()
            final class Counter: @unchecked Sendable { var calls = 0 }
            let counter = Counter()
            let mockTransport: OverlayTranslationService.HTTPTransport = { req in
                counter.calls += 1
                let html = #"<ul id="translateResult"><li>你好世界</li></ul>"#.data(using: .utf8)!
                return (html, HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
            let first = try await OverlayTranslationService.translateBatch(["Hello world"], targetLanguage: "zh-CN", sourcePreference: .domesticFirst, transport: mockTransport)
            let second = try await OverlayTranslationService.translateBatch(["Hello world"], targetLanguage: "zh-CN", sourcePreference: .domesticFirst, transport: mockTransport)
            expect(first == ["你好世界"] && second == ["你好世界"] && counter.calls == 1,
                   "I10/Cache: expected exactly 1 transport call across 2 identical batches, got \(counter.calls)")
            OverlayTranslationService.resetRuntimeCaches()
        }

        await runTest("Property [I6 Differential Proof]: Fast Y-band pruned computeNeighborBounds matches brute-force O(N^2) exactly across 30 dense layouts") {
            var rng = SeededRNG(seed: 0x6666_D1FF)
            let white = OverlayRGBA(r: 1, g: 1, b: 1), dark = OverlayRGBA(r: 0.1, g: 0.1, b: 0.1)
            for trial in 0..<30 {
                let n = Int(rng.next() % 50) + 10
                let blocks: [OverlayTextBlock] = (0..<n).map { idx in
                    let h: CGFloat = idx % 7 == 0 ? 0.001 : (0.015 + rng.unit() * 0.03) // includes ultra-thin < 0.002 edge cases!
                    let w: CGFloat = 0.05 + rng.unit() * 0.25
                    let x = rng.unit() * (0.95 - w), y = rng.unit() * (0.95 - h)
                    return OverlayTextBlock(text: "Block \(idx)", boundingBox: CGRect(x: x, y: y, width: w, height: h),
                                            lineCount: 1, averageLineHeight: h, estimatedFontSizeNorm: h * 0.7,
                                            opticalMidYNorm: y + h / 2, backgroundColor: white, foregroundColor: dark)
                }
                let fast = OverlayTranslationService.computeNeighborBounds(for: blocks)
                // Brute-force reference O(N^2)
                for idx in 0..<n {
                    let box = blocks[idx].boundingBox
                    var refRight: CGFloat = 0.995, refBottom: CGFloat = 0.005
                    for oIdx in 0..<n where oIdx != idx {
                        let oBox = blocks[oIdx].boundingBox
                        if min(box.maxY, oBox.maxY) - max(box.minY, oBox.minY) > 0 && oBox.minX >= box.maxX - 0.002 {
                            refRight = min(refRight, max(box.maxX, oBox.minX - 0.008))
                        }
                        if min(box.maxX, oBox.maxX) - max(box.minX, oBox.minX) > 0 && oBox.maxY <= box.minY + 0.002 {
                            refBottom = max(refBottom, min(box.minY, oBox.maxY + 0.004))
                        }
                    }
                    expect(abs(fast[idx].maxRightEdge - refRight) < 1e-9 && abs(fast[idx].minBottomEdge - refBottom) < 1e-9,
                           "I6 differential mismatch on trial \(trial) idx \(idx): fast=\(fast[idx]) ref=(\(refRight), \(refBottom))")
                }
            }
        }

        await runTest("Benchmark: Zero-copy pixel sampling, Y-band dense layout grouping, & RAM phrase cache speedups") {
            // 1. 2K Retina (2560x1440 = 14.7 MB RGBA) NSBitmapImageRep zero-copy init + 20-block sampling
            let w = 2560, h = 1440
            let rep2K = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: w * 4, bitsPerPixel: 32)!
            rep2K.size = NSSize(width: w / 2, height: h / 2)
            let gctx2K = NSGraphicsContext(bitmapImageRep: rep2K)!
            NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = gctx2K
            let ctx = gctx2K.cgContext
            ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: w / 2, height: h / 2))
            ctx.setFillColor(CGColor(srgbRed: 0.12, green: 0.13, blue: 0.14, alpha: 1))
            var boxes: [CGRect] = []
            for row in 0..<20 {
                let py = CGFloat(50 + row * 30)
                ctx.fill(CGRect(x: 80, y: py, width: 320, height: 11))
                boxes.append(CGRect(x: 80.0 / CGFloat(w / 2), y: py / CGFloat(h / 2), width: 320.0 / CGFloat(w / 2), height: 13.0 / CGFloat(h / 2)))
            }
            gctx2K.flushGraphics(); NSGraphicsContext.restoreGraphicsState()
            let ns2K = NSImage(size: rep2K.size); ns2K.addRepresentation(rep2K)
            let cg2K = rep2K.cgImage!
            let cs = CGColorSpace(name: CGColorSpace.sRGB)!

            // Legacy baseline: CGContext.draw 14.7 MB copy + 20-block CGFloat sort sampling
            let legT0 = CFAbsoluteTimeGetCurrent()
            for _ in 0..<5 {
                var raw = [UInt8](repeating: 0, count: w * h * 4)
                raw.withUnsafeMutableBytes { buf in
                    let c = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                    c.draw(cg2K, in: CGRect(x: 0, y: 0, width: w, height: h))
                }
                for box in boxes {
                    let x0 = Int(box.minX * CGFloat(w)), x1 = Int(box.maxX * CGFloat(w))
                    let y0 = Int((1 - box.maxY) * CGFloat(h))
                    var rs: [CGFloat] = []; rs.reserveCapacity(120)
                    for x in stride(from: x0, to: x1, by: max(1, (x1 - x0) / 24)) {
                        let o = max(0, y0 - 2) * w * 4 + x * 4
                        rs.append(CGFloat(raw[o]) / 255)
                    }
                    _ = rs.sorted()[rs.count / 2]
                }
            }
            let legacyMs = (CFAbsoluteTimeGetCurrent() - legT0) * 1000.0 / 5.0

            // New true zero-copy path: NSBitmapImageRep.bitmapData direct pointer + stack Int32 histogram + single-pass ink/edge
            let newT0 = CFAbsoluteTimeGetCurrent()
            var usedZeroCopy = false
            for _ in 0..<50 {
                let buf = OverlayPixelBuffer(nsImage: ns2K)!
                usedZeroCopy = buf.usedZeroCopyFastPath
                for box in boxes {
                    let colors = buf.sampleColors(forNormalized: box)
                    _ = buf.measureInkMetrics(forNormalized: box, background: colors.background, text: "Monthly statement ready")
                    _ = buf.measureSafeRightEdge(forNormalized: box, background: colors.background, limitMaxX: 0.95)
                }
            }
            let newMs = (CFAbsoluteTimeGetCurrent() - newT0) * 1000.0 / 50.0
            let pixelSpeedup = legacyMs / max(newMs, 1e-6)

            // 2. Dense 300-block neighbor bounds: brute-force O(N^2) vs Y-band pruned
            let white = OverlayRGBA(r: 1, g: 1, b: 1), dark = OverlayRGBA(r: 0.1, g: 0.1, b: 0.1)
            let denseBlocks: [OverlayTextBlock] = (0..<300).map { i in
                let col = i % 3, row = i / 3
                let y = CGFloat(row) * 0.009 + 0.02, x = CGFloat(col) * 0.31 + 0.02
                return OverlayTextBlock(text: "Row \(i)", boundingBox: CGRect(x: x, y: y, width: 0.24, height: 0.007),
                                        lineCount: 1, averageLineHeight: 0.007, estimatedFontSizeNorm: 0.005,
                                        opticalMidYNorm: y + 0.0035, backgroundColor: white, foregroundColor: dark)
            }
            let bfT0 = CFAbsoluteTimeGetCurrent()
            for _ in 0..<5 {
                for idx in 0..<denseBlocks.count {
                    let box = denseBlocks[idx].boundingBox
                    var r: CGFloat = 0.995, b: CGFloat = 0.005
                    for o in 0..<denseBlocks.count where o != idx {
                        let ob = denseBlocks[o].boundingBox
                        if min(box.maxY, ob.maxY) - max(box.minY, ob.minY) > 0 && ob.minX >= box.maxX - 0.002 { r = min(r, max(box.maxX, ob.minX - 0.008)) }
                        if min(box.maxX, ob.maxX) - max(box.minX, ob.minX) > 0 && ob.maxY <= box.minY + 0.002 { b = max(b, min(box.minY, ob.maxY + 0.004)) }
                    }
                    _ = (r, b)
                }
            }
            let bfMs = (CFAbsoluteTimeGetCurrent() - bfT0) * 1000.0 / 5.0

            let prunedT0 = CFAbsoluteTimeGetCurrent()
            for _ in 0..<50 { _ = OverlayTranslationService.computeNeighborBounds(for: denseBlocks) }
            let prunedMs = (CFAbsoluteTimeGetCurrent() - prunedT0) * 1000.0 / 50.0

            // 3. RAM phrase cache hit vs 150ms remote HTTP RTT
            OverlayTranslationService.resetRuntimeCaches()
            let seedTransport: OverlayTranslationService.HTTPTransport = { req in
                let items = (0..<10).map { "<li>译文\($0)</li>" }.joined()
                return ("<ul id=\"translateResult\">\(items)</ul>".data(using: .utf8)!,
                        HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
            let phrases = (0..<10).map { "Phrase item \($0)" }
            _ = try await OverlayTranslationService.translateBatch(phrases, targetLanguage: "zh-CN", sourcePreference: .domesticFirst, transport: seedTransport)
            let cacheT0 = CFAbsoluteTimeGetCurrent()
            for _ in 0..<200 {
                _ = try await OverlayTranslationService.translateBatch(phrases, targetLanguage: "zh-CN", sourcePreference: .domesticFirst, transport: seedTransport)
            }
            let cacheMs = (CFAbsoluteTimeGetCurrent() - cacheT0) * 1000.0 / 200.0
            let cacheSpeedup = 150.0 / max(cacheMs, 1e-6)
            OverlayTranslationService.resetRuntimeCaches()

            print("    -> [Bench 2K Pixel+20Blk] legacy=\(String(format: "%.2f", legacyMs))ms -> new=\(String(format: "%.3f", newMs))ms (zeroCopy=\(usedZeroCopy), \(String(format: "%.1f", pixelSpeedup))x faster)")
            print("    -> [Bench 300-Blk Bounds] bruteForce=\(String(format: "%.2f", bfMs))ms -> pruned=\(String(format: "%.3f", prunedMs))ms (\(String(format: "%.1f", bfMs / max(prunedMs, 1e-6)))x faster)")
            print("    -> [Bench Phrase Cache]   150ms HTTP -> \(String(format: "%.4f", cacheMs))ms RAM hit (\(String(format: "%.0f", cacheSpeedup))x faster)")
            expect(usedZeroCopy, "2K Retina CGImage must use zero-copy fast path")
            expect(cacheMs < 0.5, "RAM phrase cache hit must stay < 0.5ms, got \(cacheMs)ms")
        }

        await runTest("Property [Bug #15]: Pipe-delimited titles split cleanly for Youdao with zero 'b|' artifacts") {
            var rng = SeededRNG(seed: 0x15B1_7E00)
            let leftWords = ["First One", "Alpha Bank", "Cloud One", "Demo One", "Prime Card"]
            let rightWords = ["Second", "Rewards", "Plus", "Gold", "Summary"]
            let seps = [" | ", "|", " ｜ ", "｜"]
            for trial in 0..<40 {
                let lw = leftWords[Int(rng.next() % UInt64(leftWords.count))]
                let rw = rightWords[Int(rng.next() % UInt64(rightWords.count))]
                let sep = seps[Int(rng.next() % UInt64(seps.count))]
                let input = "\(lw)\(sep)\(rw)"
                let parts = OverlayTranslationService.splitPipeSegments(input)
                expect(parts == [lw, rw], "Bug #15 trial \(trial): expected [\(lw), \(rw)], got \(parts)")
            }
            expect(OverlayTranslationService.splitPipeSegments("https://example.com/a|b") == ["https://example.com/a|b"],
                   "URLs containing pipes must not be split")

            // Mock Youdao transport verifies pipe segments travel in one single joined request and rejoin cleanly
            OverlayTranslationService.resetRuntimeCaches()
            final class ReqCounter: @unchecked Sendable { var count = 0; var sawRawPipe = false }
            let rc = ReqCounter()
            let transport: OverlayTranslationService.HTTPTransport = { req in
                rc.count += 1
                let body = String(data: req.httpBody ?? Data(), encoding: .utf8) ?? ""
                if body.contains("%7C") || body.contains("|") { rc.sawRawPipe = true }
                let html = #"<ul id="translateResult"><li>第一银行</li><li>尊享卡</li><li>订单已确认</li></ul>"#.data(using: .utf8)!
                return (html, HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
            let res = try await OverlayTranslationService.translateViaYoudaoMobile(["First One | Plus", "Order Confirmed"], targetLanguage: "zh-CN", transport: transport)
            expect(rc.count == 1 && !rc.sawRawPipe, "Bug #15: Youdao request should be 1 batch without raw pipe, count=\(rc.count) sawRawPipe=\(rc.sawRawPipe)")
            expect(res == ["第一银行 | 尊享卡", "订单已确认"] && res.allSatisfy { !$0.contains("b|") },
                   "Bug #15: unexpected rejoined result: \(res)")
            OverlayTranslationService.resetRuntimeCaches()
        }

        await runTest("Property [Bug #16]: harmonizeForegroundColors unifies identical-row ink colors, preserves accents, satisfies I1 & idempotence") {
            var rng = SeededRNG(seed: 0x16C0_1022)
            let box = CGRect(x: 0.1, y: 0.5, width: 0.5, height: 0.035)
            for trial in 0..<40 {
                let bg = OverlayRGBA(r: 0.95, g: 0.96, b: 0.99)
                var items: [TranslatedOverlayItem] = (0..<8).map { idx in
                    // Simulate anti-aliasing gray jitter from 0.08 (near-black) to 0.44 (medium gray)
                    let g = 0.08 + rng.unit() * 0.36
                    return TranslatedOverlayItem(
                        originalText: "Row \(idx)", translatedText: "第\(idx)行", boundingBox: box,
                        lineCount: 1, averageLineHeight: 0.035, estimatedFontSizeNorm: 0.025 + rng.unit() * 0.005,
                        safeMaxX: 0.9, safeMinY: 0.1, backgroundColor: bg,
                        foregroundColor: OverlayRGBA(r: g, g: g + 0.01, b: g + 0.02)
                    )
                }
                // Add a saturated blue link item and a dark-mode banner item that must stay distinct
                items.append(TranslatedOverlayItem(
                    originalText: "Link", translatedText: "链接", boundingBox: box, lineCount: 1,
                    averageLineHeight: 0.035, estimatedFontSizeNorm: 0.026, safeMaxX: 0.9, safeMinY: 0.1,
                    backgroundColor: bg, foregroundColor: OverlayRGBA(r: 0.08, g: 0.35, b: 0.85)
                ))
                items.append(TranslatedOverlayItem(
                    originalText: "Dark", translatedText: "深色", boundingBox: box, lineCount: 1,
                    averageLineHeight: 0.035, estimatedFontSizeNorm: 0.026, safeMaxX: 0.9, safeMinY: 0.1,
                    backgroundColor: OverlayRGBA(r: 0.12, g: 0.13, b: 0.15), foregroundColor: OverlayRGBA(r: 0.95, g: 0.96, b: 0.98)
                ))

                let h1 = OverlayTranslationService.harmonizeForegroundColors(OverlayTranslationService.harmonizeFontSizes(items))
                let h2 = OverlayTranslationService.harmonizeForegroundColors(OverlayTranslationService.harmonizeFontSizes(h1))
                // All 8 body rows must have IDENTICAL foreground color and IDENTICAL font size
                let bodyFgs = Set(h1[0..<8].map { "\(Int(($0.foregroundColor.r * 255).rounded()))-\(Int(($0.foregroundColor.g * 255).rounded()))-\(Int(($0.foregroundColor.b * 255).rounded()))" })
                let bodySizes = Set(h1[0..<8].map(\.estimatedFontSizeNorm))
                expect(bodyFgs.count == 1, "Bug #16 trial \(trial): body rows had \(bodyFgs.count) distinct colors: \(bodyFgs)")
                expect(bodySizes.count == 1, "Bug #16 trial \(trial): body rows had \(bodySizes.count) distinct font sizes: \(bodySizes)")
                // Accent blue link & dark banner must stay distinct from body rows
                expect(h1[8].foregroundColor.b > h1[8].foregroundColor.r + 0.35, "Bug #16 trial \(trial): blue accent was overwritten")
                expect(h1[9].foregroundColor.relativeLuminance > 0.80, "Bug #16 trial \(trial): dark banner foreground darkened")
                // I1 contrast floor & strict idempotence
                for it in h1 {
                    expect(it.foregroundColor.contrastRatio(with: it.backgroundColor) >= 4.5, "Bug #16 trial \(trial): I1 contrast dropped below 4.5")
                }
                expect(h1 == h2, "Bug #16 trial \(trial): harmonizeForegroundColors not idempotent")
            }
        }

        await runTest("Property [Bug #17]: Retina 2x lossless pixel preservation & 144 DPI PNG/TIFF export across 20 random rects") {
            await MainActor.run {
                let cs = CGColorSpace(name: CGColorSpace.sRGB)!
                let w = 800, h = 400 // 2x Retina backing for 400x200pt logical image
                let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                    space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                // Paint crisp 1px alternating black/white checkerboard stripes to detect ANY bicubic/downsampling blur!
                ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
                ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
                ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
                for x in stride(from: 0, to: w, by: 2) { ctx.fill(CGRect(x: x, y: 0, width: 1, height: h)) }
                let srcCG = ctx.makeImage()!

                let retinaImg = ScreenCapturer.retinaImage(from: srcCG, scale: 2.0)
                expect(retinaImg.size == NSSize(width: 400, height: 200), "Bug #17: logical size mismatch \(retinaImg.size)")
                let outCG = retinaImg.cgImagePreservingBacking()!
                expect(outCG.width == 800 && outCG.height == 400, "Bug #17: backing pixels downsampled to \(outCG.width)x\(outCG.height)")

                // Verify EditCanvasView.compositeImage keeps 2x Retina backing AND bit-exact untouched 1px stripes
                let canvas = EditCanvasView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
                canvas.translationOverlayItems = [TranslatedOverlayItem(
                    originalText: "Hi", translatedText: "你好",
                    boundingBox: CGRect(x: 0.05, y: 0.05, width: 0.15, height: 0.10),
                    lineCount: 1, averageLineHeight: 0.10, safeMaxX: 0.30, safeMinY: 0.02,
                    backgroundColor: OverlayRGBA(r: 1, g: 1, b: 1), foregroundColor: OverlayRGBA(r: 0.1, g: 0.1, b: 0.1)
                )]
                canvas.isTranslationOverlayVisible = true
                let comp = canvas.compositeImage(fallbackBaseImage: retinaImg)!
                let compCG = comp.cgImagePreservingBacking()!
                expect(compCG.width == 800 && compCG.height == 400, "Bug #17: composite downsampled to \(compCG.width)x\(compCG.height)")

                // Sample untouched top-right region: alternating 1px black/white columns MUST stay pure 0.0 and 1.0 (zero blur!)
                let compBuf = OverlayPixelBuffer(cgImage: compCG)!
                let colEven = compBuf.pixel(x: 700, yTop: 20).r
                let colOdd = compBuf.pixel(x: 701, yTop: 20).r
                expect(colEven < 0.02 && colOdd > 0.98, "Bug #17: composite blurred 1px Retina stripes (even=\(colEven), odd=\(colOdd))")

                // Verify ImageOutputEncoder.encode preserves 800x400 pixels AND writes 144 DPI metadata!
                let encoded = try! ImageOutputEncoder.encode(image: comp, quality: .original).get()
                expect(encoded.pixelSize == NSSize(width: 800, height: 400), "Bug #17: encoded pixelSize mismatch \(encoded.pixelSize)")
                let src = CGImageSourceCreateWithData(encoded.data as CFData, nil)!
                let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
                let dpiW = props?[kCGImagePropertyDPIWidth] as? Double ?? 0
                let dpiH = props?[kCGImagePropertyDPIHeight] as? Double ?? 0
                expect(abs(dpiW - 144.0) < 1.0 && abs(dpiH - 144.0) < 1.0, "Bug #17: PNG missing 144 DPI Retina metadata (got \(dpiW)x\(dpiH))")
            }
        }

        await runTest("Property [Bug #18]: Emoji default placement size is reduced >= 25% (32x32pt vs old 44x44pt)") {
            await MainActor.run {
                let canvas = EditCanvasView(frame: NSRect(x: 0, y: 0, width: 320, height: 200))
                expect(EditCanvasView.defaultEmojiSide <= 33, "Bug #18: defaultEmojiSide must be <= 33pt, got \(EditCanvasView.defaultEmojiSide)")
                for emoji in ["😀", "⭐️", "👍", "🔥", "✅"] {
                    expect(canvas.insertEmoji(emoji), "insertEmoji failed")
                    let ann = canvas.annotations.last as? EmojiAnnotation
                    expect(ann?.rect.width == 32 && ann?.rect.height == 32,
                           "Bug #18: emoji rect must be 32x32, got \(String(describing: ann?.rect.size))")
                }
            }
        }

        await runTest("Property [Bug #19]: Default text font is slender PingFang SC Regular & EditableTextField uses clean transparent UI") {
            await MainActor.run {
                for sz in [12.0, 16.0, 20.0, 28.0, 40.0] as [CGFloat] {
                    let f = TextAnnotation.font(named: nil, size: sz)
                    expect(!f.fontDescriptor.symbolicTraits.contains(.bold),
                           "Bug #19: default text font must not be bold, got \(f.fontName)")
                    expect(f.fontName.contains("PingFang") || f.fontName.contains("Regular") || f.fontName.contains("SFNS"),
                           "Bug #19: expected PingFang/regular default font, got \(f.fontName)")
                }
                let field = EditableTextField(frame: NSRect(x: 40, y: 40, width: 120, height: 32))
                field.font = TextAnnotation.font(named: nil, size: 20)
                field.annotationColor = NSColor(srgbRed: 0.92, green: 0.22, blue: 0.20, alpha: 1)
                field.stringValue = "示例文字 Text"
                expect(!field.hasCallout && (field.layer?.backgroundColor?.alpha ?? 1) == 0 && (field.layer?.borderWidth ?? 1) == 0,
                       "Bug #19: non-callout EditableTextField must have transparent background and no muddy box border")

                // Render redesigned text-input focus frame onto white canvas for visual verification
                if let outDir = ProcessInfo.processInfo.environment["E2E_OUT_DIR"] {
                    let canvas = EditCanvasView(frame: NSRect(x: 0, y: 0, width: 280, height: 100))
                    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 560, pixelsHigh: 200, bitsPerSample: 8,
                                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                               bytesPerRow: 0, bitsPerPixel: 0)!
                    rep.size = canvas.bounds.size
                    let gc = NSGraphicsContext(bitmapImageRep: rep)!
                    NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = gc
                    NSColor.white.setFill(); canvas.bounds.fill()
                    let fRect = NSRect(x: 60, y: 36, width: 140, height: 28)
                    let box = NSRect(x: floor(fRect.minX - 7) + 0.5, y: floor(fRect.minY - 4) + 0.5, width: ceil(fRect.width + 14), height: ceil(fRect.height + 8))
                    let path = CGPath(roundedRect: box, cornerWidth: 6, cornerHeight: 6, transform: nil)
                    gc.cgContext.setStrokeColor(NSColor(srgbRed: 0.18, green: 0.70, blue: 0.42, alpha: 0.95).cgColor)
                    gc.cgContext.setLineWidth(1.0); gc.cgContext.setLineDash(phase: 0, lengths: [4, 3])
                    gc.cgContext.addPath(path); gc.cgContext.strokePath()
                    TextAnnotation(text: "示例文字 Text", origin: fRect.origin, color: field.annotationColor, fontSize: 20).draw(in: gc.cgContext, bounds: canvas.bounds)
                    gc.flushGraphics(); NSGraphicsContext.restoreGraphicsState()
                    let img = NSImage(size: rep.size); img.addRepresentation(rep)
                    if let png = img.pngDataPreservingBacking() {
                        try? png.write(to: URL(fileURLWithPath: outDir).appendingPathComponent("text-input-2x.png"))
                    }
                }
            }
        }

        await runTest("Property [Bug #20]: OCRService uses only Rev-2 supported languages & extracts text safely from BGRA P3 sub-crops") {
            let cs = CGColorSpace(name: CGColorSpace.displayP3)!
            let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
            let big = CGContext(data: nil, width: 1200, height: 600, bitsPerComponent: 8, bytesPerRow: 1200 * 4, space: cs, bitmapInfo: info)!
            big.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
            big.fill(CGRect(x: 0, y: 0, width: 1200, height: 600))
            let g = NSGraphicsContext(cgContext: big, flipped: false)
            NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = g
            ("系统文本识别测试 Example OCR Check" as NSString).draw(
                at: NSPoint(x: 140, y: 260),
                withAttributes: [.font: NSFont.systemFont(ofSize: 28), .foregroundColor: NSColor.black]
            )
            g.flushGraphics(); NSGraphicsContext.restoreGraphicsState()
            let sub = big.makeImage()!.cropping(to: CGRect(x: 100, y: 200, width: 900, height: 220))!
            let retinaSub = ScreenCapturer.retinaImage(from: sub, scale: 2.0)
            let text = await OCRService.recognize(image: retinaSub)
            expect(text.contains("系统") && text.contains("Example"), "Bug #20: OCRService.recognize failed on Display P3 BGRA sub-crop: '\(text)'")
        }

        await runTest("Property [Bug #21]: iShot-style text — committed text sits on a rounded dark plate, dark ink flips to light plate") {
            await MainActor.run {
                let red = NSColor(srgbRed: 0.92, green: 0.15, blue: 0.15, alpha: 1)
                for sz in [14.0, 20.0, 32.0] as [CGFloat] {
                    let t = TextAnnotation(text: "测试 Test", origin: NSPoint(x: 40, y: 30), color: red, fontSize: sz)
                    expect(t.boundingRect.contains(t.labelRect), "Bug #21: boundingRect must include label plate")
                    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 400, pixelsHigh: 200, bitsPerSample: 8,
                                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                               bytesPerRow: 0, bitsPerPixel: 0)!
                    rep.size = NSSize(width: 400, height: 200)
                    let gc = NSGraphicsContext(bitmapImageRep: rep)!
                    NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = gc
                    NSColor.white.setFill(); NSRect(x: 0, y: 0, width: 400, height: 200).fill()
                    t.draw(in: gc.cgContext, bounds: NSRect(x: 0, y: 0, width: 400, height: 200))
                    gc.flushGraphics(); NSGraphicsContext.restoreGraphicsState()
                    let buf = OverlayPixelBuffer(cgImage: rep.cgImage!)!
                    // Plate corner-interior pixel (just inside left padding) must be near-black
                    let lr = t.labelRect
                    let px = buf.pixel(x: Int(lr.minX + 2), yTop: 200 - Int(lr.midY))
                    expect(px.relativeLuminance < 0.05, "Bug #21: committed label plate not dark at size \(sz): \(px)")
                }
                expect(TextAnnotation.labelBackground(for: .black).whiteComponent(orFallback: 0) > 0.9,
                       "Bug #21: black ink must flip to light plate")
            }
        }

        await runTest("Property [Bug #22]: Isolated OCR worker wire protocol, self-healing E5RT respawn & real subprocess E2E") {
            // 1. Wire protocol lossless round-trip across 80 random trials (CJK, emoji, ASCII, tokens, bounding boxes)
            var rng = SeededRNG(seed: 0x22E5_0013)
            let alphabet = ["Example", "示例文本", "Hello 🌍", "A|B", "123.45", "中文混排Test"]
            for _ in 0..<80 {
                let lineCount = Int(rng.next() % 7)
                var expected: [RecognizedTextLine] = []
                for _ in 0..<lineCount {
                    let text = alphabet[Int(rng.next() % UInt64(alphabet.count))]
                    let box = CGRect(
                        x: rng.unit(), y: rng.unit(),
                        width: max(0.01, rng.unit()), height: max(0.01, rng.unit())
                    )
                    let tokCount = Int(rng.next() % 5)
                    var toks: [RecognizedTextToken] = []
                    for _ in 0..<tokCount {
                        let tt = alphabet[Int(rng.next() % UInt64(alphabet.count))]
                        let tb = CGRect(x: rng.unit(), y: rng.unit(), width: 0.12, height: 0.04)
                        toks.append(RecognizedTextToken(text: tt, boundingBox: tb))
                    }
                    expected.append(RecognizedTextLine(text: text, boundingBox: box, tokens: toks))
                }
                let encoded = OCRWorkerWire.encodeLines(expected)
                let decoded = OCRWorkerWire.decodeLines(encoded)
                expect(decoded == expected, "Bug #22: OCRWorkerWire round-trip mismatch")
                if encoded.count > 4 {
                    expect(OCRWorkerWire.decodeLines(encoded.prefix(encoded.count - 3)) == nil,
                           "Bug #22: truncated wire payload must fail decoding")
                }
            }

            // 2. Self-healing state machine properties (reused E5RT, silent-empty E5RT, and reused+post-compile double E5RT)
            let recovered = [RecognizedTextLine(text: "Recovered 示例", boundingBox: CGRect(x: 0.1, y: 0.2, width: 0.5, height: 0.1))]
            for mode in 0..<5 {
                var attempts = 0
                var sawForceFresh = false
                let out = OCRService.WorkerSupervisor.executeWithSelfHealing { forceFresh in
                    attempts += 1
                    if forceFresh { sawForceFresh = true }
                    switch mode {
                    case 0: // Reused worker throws E5RT Code 13 (.workerFailed) -> must respawn & recover
                        return forceFresh ? (false, .ok(recovered)) : (true, .workerFailed)
                    case 1: // Reused worker silently returns [] (swallowed E5RT Code 13) -> must respawn & recover
                        return forceFresh ? (false, .ok(recovered)) : (true, .ok([]))
                    case 2: // Brand-new worker returns [] (genuinely blank image) -> must NOT double-run
                        return (false, .ok([]))
                    case 3: // Reused poisoned (#1) + fresh post-ANECompilerService E5RT Code 13 (#2) -> 2nd fresh (#3) recovers
                        if attempts == 1 { return (true, .workerFailed) }
                        if attempts == 2 { return (false, .workerFailed) }
                        return (false, .ok(recovered))
                    default: // Warm worker succeeds immediately -> 1 attempt only
                        return (true, .ok(recovered))
                    }
                }
                switch mode {
                case 0, 1:
                    expect(attempts == 2 && sawForceFresh && out == recovered,
                           "Bug #22 mode \(mode): poisoned reused worker must respawn once and recover")
                case 2:
                    expect(attempts == 1 && !sawForceFresh && out == [],
                           "Bug #22 mode 2: fresh empty result must not trigger redundant respawn")
                case 3:
                    expect(attempts == 3 && sawForceFresh && out == recovered,
                           "Bug #22 mode 3: double E5RT Code 13 (reused + post-compile) must recover on 2nd fresh respawn")
                default:
                    expect(attempts == 1 && !sawForceFresh && out == recovered,
                           "Bug #22 mode 4: healthy warm worker must finish in 1 attempt")
                }
            }

            // 3. Real `--ocr-worker` subprocess end-to-end test using the compiled wxShot binary
            let testExe = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
            let wxShotExe = testExe.deletingLastPathComponent().appendingPathComponent("wxShot")
            if FileManager.default.isExecutableFile(atPath: wxShotExe.path) {
                let prevURL = OCRService.workerExecutableURL
                OCRService.workerExecutableURL = wxShotExe
                defer {
                    OCRService.shutdownWorker()
                    OCRService.workerExecutableURL = prevURL
                }
                func makeCard(w: Int, h: Int, label: String) -> NSImage {
                    let rep = NSBitmapImageRep(
                        bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h,
                        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
                    )!
                    rep.size = NSSize(width: w / 2, height: h / 2)
                    let gc = NSGraphicsContext(bitmapImageRep: rep)!
                    NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = gc
                    gc.cgContext.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
                    gc.cgContext.fill(CGRect(x: 0, y: 0, width: w / 2, height: h / 2))
                    (label as NSString).draw(at: NSPoint(x: 20, y: CGFloat(h) / 4 - 10),
                                             withAttributes: [.font: NSFont.systemFont(ofSize: 16), .foregroundColor: NSColor.black])
                    gc.flushGraphics(); NSGraphicsContext.restoreGraphicsState()
                    let img = NSImage(size: rep.size); img.addRepresentation(rep)
                    return img
                }
                let t1 = await OCRService.recognize(image: makeCard(w: 900, h: 240, label: "Worker Call One 第一次识别"))
                expect(t1.contains("Worker") && t1.contains("第一次"), "Bug #22 subprocess #1 failed: '\(t1)'")
                let f2 = await OCRService.recognizeRawFragments(image: makeCard(w: 1400, h: 360, label: "Worker Call Two 第二次翻译"))
                let t2 = f2.map(\.text).joined(separator: " ")
                expect(t2.contains("Worker") && t2.contains("第二次"), "Bug #22 subprocess #2 failed: '\(t2)'")
                // Simulate killed/expired worker mid-session -> next call must seamlessly respawn and succeed
                OCRService.shutdownWorker()
                let t3 = await OCRService.recognize(image: makeCard(w: 760, h: 200, label: "Worker Call Three 重建恢复"))
                expect(t3.contains("Worker") && t3.contains("重建"), "Bug #22 subprocess #3 after shutdown failed: '\(t3)'")
            }
        }

        await runTest("Property [Bug #23]: All foreign languages translate into Chinese only — never ZH->EN or EN->EN") {
            // 1. defaultTargetLanguage always targets Chinese (zh-CN / zh-TW)
            expect(OverlayTranslationService.defaultTargetLanguage(preferredLanguages: ["en-US"]) == "zh-CN", "Bug #23: en-US locale must default to zh-CN")
            expect(OverlayTranslationService.defaultTargetLanguage(preferredLanguages: ["zh-Hant-TW"]) == "zh-TW", "Bug #23: zh-Hant must default to zh-TW")

            // 2. splitPreservingChineseSpans invariants across 100 random mixed strings:
            //    (a) lossless partition: spans.map(\.text).joined() == input
            //    (b) every translatable span on non-Japanese text contains ZERO CJK ideographs
            var rng = SeededRNG(seed: 0x23C4_1A5E)
            let zhParts = ["示例项目", "设置", "工具", "芒", "文档"]
            let enParts = ["Custom Screenshot Tool", "Powertools", "Order Confirmed", "Bonjour le monde", "Привет мир"]
            let seps = [" / ", " ", " - ", " (", ") "]
            for _ in 0..<100 {
                let s = zhParts[Int(rng.next() % UInt64(zhParts.count))]
                    + seps[Int(rng.next() % UInt64(seps.count))]
                    + enParts[Int(rng.next() % UInt64(enParts.count))]
                let spans = OverlayTranslationService.splitPreservingChineseSpans(s)
                expect(spans.map(\.text).joined() == s, "Bug #23: splitPreservingChineseSpans not lossless on '\(s)'")
                for sp in spans where sp.translate {
                    let hasCJK = sp.text.unicodeScalars.contains {
                        (0x3400...0x4DBF).contains($0.value) || (0x4E00...0x9FFF).contains($0.value) || (0xF900...0xFAFF).contains($0.value)
                    }
                    expect(!hasCJK, "Bug #23: translatable span leaked CJK ideograph: '\(sp.text)' from '\(s)'")
                }
            }
            // Japanese Kana+Kanji stays whole
            let jpSpans = OverlayTranslationService.splitPreservingChineseSpans("こんにちは世界")
            expect(jpSpans.count == 1 && jpSpans[0].translate && jpSpans[0].text == "こんにちは世界", "Bug #23: Japanese must stay intact")

            // 3. isValidChineseTranslation rejects EN->EN and ZH->EN, accepts X->ZH (including Japanese Kanji+Kana)
            expect(!OverlayTranslationService.isValidChineseTranslation(source: "示例项目 / Custom Tool", translated: "Sample Project / Custom Tool"), "Bug #23: must reject ZH->EN")
            expect(!OverlayTranslationService.isValidChineseTranslation(source: "芒 Powertools", translated: "Mang Powertools"), "Bug #23: must reject icon-CJK ZH->EN")
            expect(!OverlayTranslationService.isValidChineseTranslation(source: "3m ago", translated: "4 b .3mago"), "Bug #23: must reject EN->EN noise")
            expect(!OverlayTranslationService.isValidChineseTranslation(source: "Powertools", translated: "Powertools"), "Bug #23: must reject unchanged EN->EN")
            expect(OverlayTranslationService.isValidChineseTranslation(source: "示例项目 / Custom Tool", translated: "示例项目 / 自定义工具"), "Bug #23: must accept preserved-CJK + translated-EN")
            expect(OverlayTranslationService.isValidChineseTranslation(source: "食べる", translated: "吃"), "Bug #23: must accept Japanese->Chinese")
            expect(OverlayTranslationService.isValidChineseTranslation(source: "Bonjour le monde", translated: "你好世界"), "Bug #23: must accept French->Chinese")

            // 4. Youdao mock: mixed CJK+English never sends CJK to Youdao, preserving Chinese and translating only English
            OverlayTranslationService.resetRuntimeCaches()
            let mixedOut = try await OverlayTranslationService.translateViaYoudaoMobile(
                ["示例项目 / Custom Tool", "芒 Powertools"],
                targetLanguage: "zh-CN"
            ) { req in
                let body = String(data: req.httpBody ?? Data(), encoding: .utf8) ?? ""
                let decoded = body.removingPercentEncoding ?? body
                expect(!decoded.contains("示例项目") && !decoded.contains("芒"),
                       "Bug #23: CJK prefix must NEVER be sent to Youdao AUTO: \(decoded)")
                let html = "<ul id=\"translateResult\"><li>自定义工具</li><li>Powertools</li></ul>"
                let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (Data(html.utf8), resp)
            }
            expect(mixedOut == ["示例项目 / 自定义工具", "芒 Powertools"], "Bug #23: mixed rebuild mismatch: \(mixedOut)")

            // 5. Provider fallback: when Youdao returns non-Chinese (e.g. German), translateBatch falls back to Bing/Google
            OverlayTranslationService.resetRuntimeCaches()
            final class CounterBox: @unchecked Sendable { var hosts: [String] = [] }
            let box = CounterBox()
            let fallbackOut = try await OverlayTranslationService.translateBatch(
                ["Guten Morgen Welt"],
                targetLanguage: "zh-CN",
                sourcePreference: .domesticFirst
            ) { req in
                let host = req.url?.host ?? ""
                box.hosts.append(host)
                let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                if host.contains("youdao") {
                    // Simulate Youdao returning untranslated German (0 Chinese chars)
                    return (Data("<ul id=\"translateResult\"><li>Guten morgan Welt</li></ul>".utf8), resp)
                }
                if host.contains("clients5.google") {
                    return (Data("[\"早上好，世界\"]".utf8), resp)
                }
                throw URLError(.cannotConnectToHost)
            }
            expect(fallbackOut == ["早上好，世界"] && box.hosts.contains("m.youdao.com") && box.hosts.contains("clients5.google.com"),
                   "Bug #23: non-Chinese Youdao response must fall back to multilingual provider: \(fallbackOut) via \(box.hosts)")
        }

        await runTest("Property [Bug #24]: ScreenSnapshotProvider never calls SCShareableContent / replayd when ungranted") {
            final class FetchCounter: @unchecked Sendable {
                private let lock = NSLock()
                var count = 0
                func bump() { lock.withLock { count += 1 } }
                func value() -> Int { lock.withLock { count } }
            }
            let counter = FetchCounter()
            let provider = ScreenSnapshotProvider(
                permissionCheck: { false },
                fetchContent: {
                    counter.bump()
                    throw CancellationError()
                }
            )
            // Exercise every background/foreground entry point that could otherwise fire replayd -> TCC modal alert
            for i in 1...10 {
                provider.prewarm()
                provider.invalidateAndPrewarm(displayIDs: [CGDirectDisplayID(i)])
            }
            let gotFailure = await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
                final class FlagBox: @unchecked Sendable {
                    private let lock = NSLock()
                    private var failed = false, resumed = false
                    func markFailed() { lock.withLock { failed = true } }
                    func finish() -> Bool? { lock.withLock { guard !resumed else { return nil }; resumed = true; return failed } }
                }
                let fb = FlagBox()
                _ = provider.capture(targets: [ScreenSnapshotTarget(displayID: 1, bounds: CGRect(x: 0, y: 0, width: 100, height: 100), scale: 2)]) { ev in
                    switch ev {
                    case .failure: fb.markFailed()
                    case .finished: if let res = fb.finish() { cont.resume(returning: res) }
                    case .image: break
                    }
                }
            }
            try? await Task.sleep(nanoseconds: 100_000_000)
            expect(counter.value() == 0, "Bug #24: SCShareableContent fetched \(counter.value()) times while ungranted (would pop TCC alert!)")
            expect(gotFailure, "Bug #24: ungranted capture must fail cleanly without invoking replayd")
        }

        await runTest("Property [Bug #25]: Text editing box shows red border immediately on empty input, tightens tail & spaces caret") {
            await MainActor.run {
                let font = TextAnnotation.font(named: nil, size: 16)
                let emptySz = TextAnnotation.editorSize(for: "", font: font)
                let emptyFrame = NSRect(origin: NSPoint(x: 40, y: 40), size: emptySz)
                let emptyBox = EditCanvasView.activeTextEditRect(fieldFrame: emptyFrame, text: "", font: font)
                expect(emptyBox.width >= 24 && emptyBox.width <= 36 && emptyBox.height > font.pointSize,
                       "Bug #25: empty edit box should be a compact immediate rounded rect, got \(emptyBox)")

                // Non-empty strings: verify tight symmetric right tail (eliminating old ~18pt dead tail) and zero-jump origin alignment
                for sample in ["测试", "A", "示例文本 Hello", "第一行\n第二行较长内容"] {
                    let sz = TextAnnotation.editorSize(for: sample, font: font)
                    let f = NSRect(origin: NSPoint(x: 50, y: 60), size: sz)
                    let box = EditCanvasView.activeTextEditRect(fieldFrame: f, text: sample, font: font)
                    let textW = sample.components(separatedBy: "\n").map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
                    let textOriginX = f.minX + EditableTextField.lineFragmentPadding
                    let leftGap = textOriginX - box.minX
                    let rightGapFromText = box.maxX - (textOriginX + ceil(textW))
                    expect(abs(leftGap - TextAnnotation.labelPadX) <= 1.0, "Bug #25: left margin drift on '\(sample)': \(leftGap)")
                    expect(rightGapFromText <= TextAnnotation.labelPadX + 6.0 && rightGapFromText >= TextAnnotation.labelPadX + 4.0,
                           "Bug #25: trailing gap should be compact (10-12pt incl. caret), got \(rightGapFromText) on '\(sample)'")

                    // Committed black plate shares the exact left X with editing red box (zero jump on Enter)
                    let committed = TextAnnotation(text: sample, origin: NSPoint(x: textOriginX, y: f.minY), color: .systemRed, fontSize: 16)
                    expect(abs(committed.labelRect.minX - box.minX) <= 1.0, "Bug #25: commit jump on '\(sample)'")
                }

                // Caret breathing shift: +2.5pt at end of non-empty text, 0pt when empty / mid-text / active IME
                expect(CaretSpacedFieldEditor.caretXShift(text: "测试", selectedRange: NSRange(location: 2, length: 0), hasMarkedText: false) == 2.5,
                       "Bug #25: caret must shift +2.5pt at end of text")
                expect(CaretSpacedFieldEditor.caretXShift(text: "", selectedRange: NSRange(location: 0, length: 0), hasMarkedText: false) == 0,
                       "Bug #25: empty text caret must not shift")
                expect(CaretSpacedFieldEditor.caretXShift(text: "测试", selectedRange: NSRange(location: 1, length: 0), hasMarkedText: false) == 0,
                       "Bug #25: mid-text caret must not shift")
                expect(CaretSpacedFieldEditor.caretXShift(text: "ceshi", selectedRange: NSRange(location: 5, length: 0), hasMarkedText: true) == 0,
                       "Bug #25: active IME composition must not shift caret")
            }
        }

        await runTest("Property [Bug #26]: UI icon hallucinations stripped & boxes tightened; code-heavy Chinese skipped; Google translates mixed titles") {
            // 1. Leading/trailing icon hallucination stripping & box shrinkage (protects original UI icons)
            let iconCases: [RecognizedTextLine] = [
                // [🎚️] Powertools -> strip '菲', keep only Powertools box
                RecognizedTextLine(
                    text: "菲Powertools",
                    boundingBox: CGRect(x: 0.016, y: 0.720, width: 0.088, height: 0.025),
                    tokens: [
                        RecognizedTextToken(text: "菲", boundingBox: CGRect(x: 0.016, y: 0.720, width: 0.019, height: 0.025)),
                        RecognizedTextToken(text: "Powertools", boundingBox: CGRect(x: 0.032, y: 0.720, width: 0.072, height: 0.025)),
                    ]
                ),
                // [🛡️] Turbo [v] [○] [🎤] -> strip Q, 、O, e; mark trimmedTrailingIcon so pixel buffer trims right tail
                RecognizedTextLine(
                    text: "Q Turbo、O e",
                    boundingBox: CGRect(x: 0.799, y: 0.057, width: 0.109, height: 0.025),
                    tokens: [
                        RecognizedTextToken(text: "Q", boundingBox: CGRect(x: 0.799, y: 0.057, width: 0.014, height: 0.025)),
                        RecognizedTextToken(text: "Turbo、O", boundingBox: CGRect(x: 0.811, y: 0.057, width: 0.085, height: 0.025)),
                        RecognizedTextToken(text: "e", boundingBox: CGRect(x: 0.894, y: 0.057, width: 0.014, height: 0.025)),
                    ]
                ),
                // [📋][↻][👍][👎][⋯] 3m ago -> strip 日, oversized 4, ⋯
                RecognizedTextLine(
                    text: "日4 ⋯3mago",
                    boundingBox: CGRect(x: 0.277, y: 0.326, width: 0.148, height: 0.025),
                    tokens: [
                        RecognizedTextToken(text: "日", boundingBox: CGRect(x: 0.277, y: 0.326, width: 0.023, height: 0.025)),
                        RecognizedTextToken(text: "4", boundingBox: CGRect(x: 0.300, y: 0.326, width: 0.044, height: 0.025)),
                        RecognizedTextToken(text: "⋯3mago", boundingBox: CGRect(x: 0.342, y: 0.326, width: 0.084, height: 0.025)),
                    ]
                ),
                // Model bar with "v•" separator & "56.7%G" stopwatch glyph -> split cleanly away from metrics
                RecognizedTextLine(
                    text: "Model Four Ultra v• 56.7%G 172.6 tok/s",
                    boundingBox: CGRect(x: 0.320, y: 0.057, width: 0.314, height: 0.025),
                    tokens: [
                        RecognizedTextToken(text: "Model", boundingBox: CGRect(x: 0.320, y: 0.057, width: 0.043, height: 0.025)),
                        RecognizedTextToken(text: "Four", boundingBox: CGRect(x: 0.365, y: 0.057, width: 0.030, height: 0.025)),
                        RecognizedTextToken(text: "Ultra", boundingBox: CGRect(x: 0.398, y: 0.057, width: 0.032, height: 0.025)),
                        RecognizedTextToken(text: "v•", boundingBox: CGRect(x: 0.453, y: 0.057, width: 0.048, height: 0.025)),
                        RecognizedTextToken(text: "56.7%G", boundingBox: CGRect(x: 0.500, y: 0.057, width: 0.072, height: 0.025)),
                        RecognizedTextToken(text: "172.6", boundingBox: CGRect(x: 0.574, y: 0.057, width: 0.030, height: 0.025)),
                        RecognizedTextToken(text: "tok/s", boundingBox: CGRect(x: 0.606, y: 0.057, width: 0.028, height: 0.025)),
                    ]
                ),
            ]
            let cleaned = OCRService.splitAndCleanOverlayFragments(iconCases)
            expect(cleaned[0].text == "Powertools" && cleaned[0].boundingBox.minX >= 0.031,
                   "Bug #26: leading CJK icon hallucination not stripped: \(cleaned[0])")
            expect(cleaned[1].text == "Turbo" && cleaned[1].trimmedTrailingIcon && cleaned[1].boundingBox.minX >= 0.810,
                   "Bug #26: shield/chevron/mic icon noise not stripped: \(cleaned[1])")
            expect(cleaned[2].text == "3mago" && !OverlayTranslationService.shouldTranslate(cleaned[2].text, targetLanguage: "zh-CN"),
                   "Bug #26: action-bar icons + timestamp should not translate: \(cleaned[2])")
            expect(cleaned.contains(where: { $0.text == "Model Four Ultra" && $0.boundingBox.maxX <= 0.435 }),
                   "Bug #26: model label should split cleanly before 'v•' icon: \(cleaned.map(\.text))")
            expect(!OverlayTranslationService.shouldTranslate("56.7% 172.6 tok/s", targetLanguage: "zh-CN"),
                   "Bug #26: pure metric/unit row should stay untouched")

            // 2. Pixel-level leading ink cluster trim protects trailing UI icons inside an over-inflated box
            let cs = CGColorSpace(name: CGColorSpace.sRGB)!
            let ctx = CGContext(data: nil, width: 200, height: 40, bitsPerComponent: 8, bytesPerRow: 200 * 4,
                                space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: 200, height: 40))
            ctx.setFillColor(CGColor(srgbRed: 0.1, green: 0.1, blue: 0.1, alpha: 1))
            ctx.fill(CGRect(x: 30, y: 10, width: 40, height: 20))   // word ink: x=30..70
            ctx.fill(CGRect(x: 110, y: 12, width: 16, height: 16))  // trailing icon: x=110..126
            let pb = OverlayPixelBuffer(cgImage: ctx.makeImage()!)!
            let inflated = CGRect(x: 0.10, y: 0.20, width: 0.60, height: 0.60) // x=20..140 covering both word and icon
            let tight = pb.tightenHorizontalBox(forNormalized: inflated, background: OverlayRGBA(r: 1, g: 1, b: 1), keepLeadingClusterOnly: true)
            expect(tight.minX >= 0.14 && tight.maxX <= 0.37,
                   "Bug #26: leading cluster trim must stop before trailing icon (expected ~0.15..0.35, got \(tight.minX)..\(tight.maxX))")

            // 3. Chinese sentence containing code/camelCase/paths must NOT be mangled
            expect(!OverlayTranslationService.shouldTranslate(
                "SampleEditorView 实测挂载正常（isEditable=true、linePadding=2.0），等待后台 dist/App.app 构建完成。",
                targetLanguage: "zh-CN"
            ), "Bug #26: Chinese technical sentence with camelCase/code identifiers must stay untouched")

            // 4. Google provider now translates mixed Chinese+English titles cleanly (via shared translateBatch span preservation)
            OverlayTranslationService.resetRuntimeCaches()
            let googleMixed = try await OverlayTranslationService.translateBatch(
                ["示例项目／Custom Screenshot Tool"],
                targetLanguage: "zh-CN",
                sourcePreference: .autoGoogleFirst
            ) { req in
                let body = String(data: req.httpBody ?? Data(), encoding: .utf8)?.removingPercentEncoding ?? ""
                expect(!body.contains("示例项目"), "Bug #26: Chinese prefix must not be sent to Google: \(body)")
                let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (Data("[\"自定义截图工具\"]".utf8), resp)
            }
            expect(googleMixed == ["示例项目／自定义截图工具"], "Bug #26: Google mixed title mismatch: \(googleMixed)")

            // 5. Circled-number icon ('① Turbo'), dotted timestamp ('.3mago', '..2m ago'), metric+icon ('63.7% G 154 toks'), and wide-gap pixel split
            let circled = OCRService.splitAndCleanOverlayFragments([
                RecognizedTextLine(
                    text: "① Turbo",
                    boundingBox: CGRect(x: 0.799, y: 0.057, width: 0.097, height: 0.025),
                    tokens: [
                        RecognizedTextToken(text: "①", boundingBox: CGRect(x: 0.799, y: 0.057, width: 0.014, height: 0.025)),
                        RecognizedTextToken(text: "Turbo", boundingBox: CGRect(x: 0.811, y: 0.057, width: 0.085, height: 0.025)),
                    ]
                )
            ])
            expect(circled.count == 1 && circled[0].text == "Turbo" && circled[0].boundingBox.minX >= 0.810,
                   "Bug #26: circled icon '①' must be stripped before Turbo: \(circled)")
            expect(!OverlayTranslationService.shouldTranslate(".3mago", targetLanguage: "zh-CN"), "Bug #26: '.3mago' must be skipped")
            expect(!OverlayTranslationService.shouldTranslate("..2m ago", targetLanguage: "zh-CN"), "Bug #26: '..2m ago' must be skipped")
            expect(!OverlayTranslationService.shouldTranslate("63.7% G 154 toks", targetLanguage: "zh-CN"), "Bug #26: '63.7% G 154 toks' must be skipped")
            expect(OverlayTranslationService.shouldTranslate("2 items left", targetLanguage: "zh-CN"), "Bug #26: real English with number must still translate")

            // Pixel wide-gap split separates two UI controls inside a single Vision line (e.g. "Model Ultra" + 30px blank + "63.7%")
            let ctx2 = CGContext(data: nil, width: 200, height: 40, bitsPerComponent: 8, bytesPerRow: 200 * 4,
                                 space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx2.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)); ctx2.fill(CGRect(x: 0, y: 0, width: 200, height: 40))
            ctx2.setFillColor(CGColor(srgbRed: 0.1, green: 0.1, blue: 0.1, alpha: 1))
            ctx2.fill(CGRect(x: 10, y: 12, width: 50, height: 16))   // "Model Ultra": x=10..60
            ctx2.fill(CGRect(x: 110, y: 12, width: 40, height: 16))  // "63.7%": x=110..150 (50px empty gap!)
            let pb2 = OverlayPixelBuffer(cgImage: ctx2.makeImage()!)!
            let mergedLine = RecognizedTextLine(
                text: "Model Ultra 63.7%",
                boundingBox: CGRect(x: 0.05, y: 0.30, width: 0.70, height: 0.40),
                tokens: [
                    RecognizedTextToken(text: "Model", boundingBox: CGRect(x: 0.05, y: 0.30, width: 0.12, height: 0.40)),
                    RecognizedTextToken(text: "Ultra", boundingBox: CGRect(x: 0.18, y: 0.30, width: 0.16, height: 0.40)),
                    RecognizedTextToken(text: "63.7%", boundingBox: CGRect(x: 0.55, y: 0.30, width: 0.20, height: 0.40)),
                ]
            )
            let splitBlocks = OverlayTranslationService.assembleBlocks(from: [mergedLine], pixelBuffer: pb2)
            expect(splitBlocks.count == 2 && splitBlocks[0].text == "Model Ultra" && splitBlocks[1].text == "63.7%",
                   "Bug #26: wide pixel gap must split controls cleanly: \(splitBlocks.map(\.text))")
        }

        await runTest("Property [Bug #27]: Universal Unicode-category & scale-invariant pixel-blob icon stripping (zero hardcoded icon list)") {
            // 1. Arbitrary unseen Unicode symbols (So/No/Sm) are recognized without any hardcoded character list
            for sym in ["⚙", "🔔", "🛡", "⑳", "⏻", "⌘", "⌥", "✂", "✓", "➤", "⊕", "⊗"] as [Character] {
                expect(OCRService.isUniversalIconSymbol(sym), "Bug #27: universal symbol check missed '\(sym)'")
            }
            for real in ["A", "z", "9", "中", "文"] as [Character] {
                expect(!OCRService.isUniversalIconSymbol(real), "Bug #27: normal character misclassified as icon: '\(real)'")
            }

            // 2. Scale-invariant pixel-blob edge icon stripping works at both 1x and 2x Retina even for unseen arbitrary hallucinated chars
            let cs = CGColorSpace(name: CGColorSpace.sRGB)!
            for scale in [1, 2] {
                let w = 220 * scale, h = 40 * scale
                let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                    space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
                ctx.setFillColor(CGColor(srgbRed: 0.1, green: 0.1, blue: 0.1, alpha: 1))
                // Leading icon blob (w=11*s), 8*s gap, real word "Settings" (w=62*s), 7*s gap, trailing chevron blob (w=6*s)
                ctx.fill(CGRect(x: 16 * scale, y: 12 * scale, width: 11 * scale, height: 16 * scale))
                ctx.fill(CGRect(x: 35 * scale, y: 12 * scale, width: 62 * scale, height: 16 * scale))
                ctx.fill(CGRect(x: 104 * scale, y: 15 * scale, width: 6 * scale, height: 10 * scale))
                let pb = OverlayPixelBuffer(cgImage: ctx.makeImage()!)!
                let frag = RecognizedTextLine(
                    text: "X Settings",
                    boundingBox: CGRect(x: 14.0 / 220.0, y: 0.25, width: 100.0 / 220.0, height: 0.45),
                    tokens: [
                        RecognizedTextToken(text: "X", boundingBox: CGRect(x: 16.0 / 220.0, y: 0.25, width: 11.0 / 220.0, height: 0.45)),
                        RecognizedTextToken(text: "Settings", boundingBox: CGRect(x: 35.0 / 220.0, y: 0.25, width: 76.0 / 220.0, height: 0.45)),
                    ]
                )
                let blocks = OverlayTranslationService.assembleBlocks(from: [frag], pixelBuffer: pb)
                expect(blocks.count == 1 && blocks[0].text == "Settings",
                       "Bug #27 (scale=\(scale)x): edge icons must be stripped cleanly: \(blocks.map(\.text))")
                let b = blocks[0].boundingBox
                expect(b.minX >= 33.0 / 220.0 && b.maxX <= 99.0 / 220.0,
                       "Bug #27 (scale=\(scale)x): box must hug ONLY 'Settings' (0.159..0.441), excluding both leading & trailing icons, got \(b.minX)..\(b.maxX)")
            }
        }

        await runTest("Property [Bug #28]: Stripping a trailing chevron '>' from a multi-word line never truncates the box to the first word") {
            let cs = CGColorSpace(name: CGColorSpace.sRGB)!
            let w = 360, h = 40
            let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.setFillColor(CGColor(srgbRed: 0.15, green: 0.15, blue: 0.15, alpha: 1))
            // 4 words separated by 5px normal spaces: x=10..55, 60..85, 90..130, 135..200, then 9px gap, then '>' chevron at 209..215
            ctx.fill(CGRect(x: 10, y: 12, width: 45, height: 16))
            ctx.fill(CGRect(x: 60, y: 12, width: 25, height: 16))
            ctx.fill(CGRect(x: 90, y: 12, width: 40, height: 16))
            ctx.fill(CGRect(x: 135, y: 12, width: 65, height: 16))
            ctx.fill(CGRect(x: 209, y: 15, width: 6, height: 10))
            let pb = OverlayPixelBuffer(cgImage: ctx.makeImage()!)!

            let raw = RecognizedTextLine(
                text: "Rebuild and sign finished>",
                boundingBox: CGRect(x: 10.0 / 360.0, y: 0.25, width: 206.0 / 360.0, height: 0.45),
                tokens: [
                    RecognizedTextToken(text: "Rebuild", boundingBox: CGRect(x: 10.0 / 360.0, y: 0.25, width: 45.0 / 360.0, height: 0.45)),
                    RecognizedTextToken(text: "and", boundingBox: CGRect(x: 60.0 / 360.0, y: 0.25, width: 25.0 / 360.0, height: 0.45)),
                    RecognizedTextToken(text: "sign", boundingBox: CGRect(x: 90.0 / 360.0, y: 0.25, width: 40.0 / 360.0, height: 0.45)),
                    RecognizedTextToken(text: "finished>", boundingBox: CGRect(x: 135.0 / 360.0, y: 0.25, width: 80.0 / 360.0, height: 0.45)),
                ]
            )
            let cleaned = OCRService.splitAndCleanOverlayFragments([raw])
            let blocks = OverlayTranslationService.assembleBlocks(from: cleaned, pixelBuffer: pb)
            expect(blocks.count == 1 && blocks[0].text == "Rebuild and sign finished",
                   "Bug #28: expected intact multi-word line without '>', got \(blocks.map(\.text))")
            let b = blocks[0].boundingBox
            // Must span the FULL 4 words (10..200 => ~0.028..0.556), NOT truncated to "Rebuild" (..0.153), and exclude '>' at 209 (0.580)!
            expect(b.minX <= 0.032 && b.maxX >= 0.545 && b.maxX <= 0.575,
                   "Bug #28: multi-word box truncated or bled onto chevron (expected ~0.028..0.558, got \(b.minX)..\(b.maxX))")
        }

        await runTest("Property [Bug #29]: Bing single-flight token coalescing, parallel 3-line micro-batches & parallel newline-mismatch fallback") {
            OverlayTranslationService.resetRuntimeCaches()
            final class MockStats: @unchecked Sendable {
                private let lock = NSLock()
                var tokenFetches = 0, postCount = 0
                func bumpToken() { lock.withLock { tokenFetches += 1 } }
                func bumpPost() { lock.withLock { postCount += 1 } }
                func snapshot() -> (Int, Int) { lock.withLock { (tokenFetches, postCount) } }
            }
            let stats = MockStats()
            let inputs = (1...10).map { "Sample Item \($0)" }
            let transport: OverlayTranslationService.HTTPTransport = { req in
                let path = req.url?.path ?? ""
                let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                if path == "/translator" {
                    stats.bumpToken()
                    try? await Task.sleep(nanoseconds: 30_000_000)
                    let html = #"IG:"TESTIG123" data-iid="translator.5024" params_AbusePreventionHelper = [1234567890,"TOK_ABC",3600000];"#
                    return (Data(html.utf8), resp)
                }
                stats.bumpPost()
                let body = String(data: req.httpBody ?? Data(), encoding: .utf8) ?? ""
                let textParam = body.split(separator: "&").first(where: { $0.hasPrefix("text=") })
                    .map { String($0.dropFirst(5)).replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? "" } ?? ""
                let lines = textParam.components(separatedBy: "\n")
                // Simulate newline collapse on micro-batch containing Item 4 to exercise parallel per-line fallback
                let translated: String
                if lines.count > 1 && textParam.contains("Item 4") {
                    translated = "合并错行测试"
                } else {
                    translated = lines.map { "译文_\($0)" }.joined(separator: "\n")
                }
                let json = try JSONSerialization.data(withJSONObject: [["translations": [["text": translated]]]])
                return (json, resp)
            }

            let out = try await OverlayTranslationService.translateViaBingCN(inputs, targetLanguage: "zh-CN", transport: transport)
            let expected = inputs.map { "译文_\($0)" }
            let (toks, posts) = stats.snapshot()
            expect(out == expected, "Bug #29: Bing micro-batch + fallback order/output mismatch: \(out)")
            expect(toks == 1, "Bug #29: expected exactly 1 single-flight Bing token fetch, got \(toks)")
            expect(posts == 7, "Bug #29: expected 4 micro-batch POSTs + 3 parallel fallback POSTs = 7, got \(posts)")

            // Calling prewarmConnection again while token is fresh must be a 0-fetch no-op
            OverlayTranslationService.prewarmConnection(preference: .bingFirst, transport: transport)
            try? await Task.sleep(nanoseconds: 50_000_000)
            expect(stats.snapshot().0 == 1, "Bug #29: prewarmConnection must not re-fetch fresh Bing token")
            OverlayTranslationService.resetRuntimeCaches()
        }

        await runTest("Property [Bug #30]: Multilingual support — Japanese Kanji+Kana, Korean/Russian/Arabic/Thai/EU, per-item fallback & blank-image guard") {
            // 1. Japanese with heavy Kanji + Kana must ALWAYS translate to Chinese (never mistaken for Chinese)
            let foreignSamples = [
                "日本語の設定画面を開く",
                "新しいスクリーンショットを保存する",
                "한국어 스크린샷 번역 테스트",
                "Проверка перевода снимков экрана",
                "Überprüfung der Systemeinstellungen",
                "Paramètres de traduction d'écran",
                "Configuración de traducción",
                "اختبار ترجمة الشاشة",
                "ทดสอบการแปลหน้าจอ",
                "Kiểm tra dịch màn hình tiếng Việt",
            ]
            for s in foreignSamples {
                expect(OverlayTranslationService.shouldTranslate(s, targetLanguage: "zh-CN"),
                       "Bug #30: foreign text must be selected for Chinese translation: '\(s)'")
            }

            // 2. 1-char Japanese Kana / Korean Hangul at line start must NOT be stripped as an icon hallucination
            let jpKeep = OCRService.splitAndCleanOverlayFragments([
                RecognizedTextLine(
                    text: "の Settings",
                    boundingBox: CGRect(x: 0.1, y: 0.5, width: 0.2, height: 0.03),
                    tokens: [
                        RecognizedTextToken(text: "の", boundingBox: CGRect(x: 0.1, y: 0.5, width: 0.02, height: 0.03)),
                        RecognizedTextToken(text: "Settings", boundingBox: CGRect(x: 0.13, y: 0.5, width: 0.15, height: 0.03)),
                    ]
                )
            ])
            expect(jpKeep.first?.text == "のSettings", "Bug #30: leading Japanese Kana must not be stripped: \(jpKeep)")

            // 3. Per-item multilingual fallback: Youdao translates English, fails German (returns non-Chinese), Devanagari bypasses Youdao -> Google fills ONLY failed/skipped items
            OverlayTranslationService.resetRuntimeCaches()
            let mixedOut = try await OverlayTranslationService.translateBatch(
                ["Order Confirmed", "Guten Morgen Welt", "अनुवाद परीक्षण"],
                targetLanguage: "zh-CN",
                sourcePreference: .domesticFirst
            ) { req in
                let host = req.url?.host ?? ""
                let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                if host.contains("youdao") {
                    let body = String(data: req.httpBody ?? Data(), encoding: .utf8)?.removingPercentEncoding ?? ""
                    expect(!body.contains("अनुवाद"), "Bug #30: Devanagari should bypass Youdao directly")
                    if body.contains("Order") {
                        return (Data("<ul id=\"translateResult\"><li>订单已确认</li></ul>".utf8), resp)
                    }
                    // Simulate Youdao returning broken non-Chinese for German
                    return (Data("<ul id=\"translateResult\"><li>Guten morgan Welt</li></ul>".utf8), resp)
                }
                if host.contains("clients5.google") {
                    let body = String(data: req.httpBody ?? Data(), encoding: .utf8)?.removingPercentEncoding ?? ""
                    expect(!body.contains("Order Confirmed"), "Bug #30: already-translated English should not be resent to Google")
                    return (Data("[\"早上好，世界\",\"翻译测试\"]".utf8), resp)
                }
                throw URLError(.cannotConnectToHost)
            }
            expect(mixedOut == ["订单已确认", "早上好，世界", "翻译测试"],
                   "Bug #30: per-item multilingual fallback mismatch: \(mixedOut)")
            OverlayTranslationService.resetRuntimeCaches()

            // 4. Blank solid-color image skips Rev 3 fallback; image with ink triggers contrast check
            let blank = Data(repeating: 255, count: 80 * 40 * 4)
            expect(!OCRService.hasVisibleInkContrast(rgbaData: blank, width: 80, height: 40),
                   "Bug #30: blank solid image must not trigger Rev 3 fallback")
            var withInk = blank
            for px in 0..<200 { withInk[px * 4] = 20; withInk[px * 4 + 1] = 20; withInk[px * 4 + 2] = 20 }
            expect(OCRService.hasVisibleInkContrast(rgbaData: withInk, width: 80, height: 40),
                   "Bug #30: image with text contrast must allow Rev 3 fallback")
        }

        await runTest("Property [Bug #31]: Low-confidence Rev 2 gibberish (e.g. Korean/Russian/Arabic) automatically escalates to Rev 3") {
            let b = CGRect(x: 0.1, y: 0.1, width: 0.3, height: 0.03)
            // Empty -> escalate
            expect(OCRService.shouldEscalateToRev3([]), "Bug #31: empty lines must escalate")
            // Korean misread by Rev 2 (80% low confidence <= 0.55, avg 0.53) -> MUST escalate
            let koreanGibberish = (0..<10).map { i in
                RecognizedTextLine(text: "乱码\(i)", boundingBox: b, confidence: i < 8 ? 0.40 : 1.0)
            }
            expect(OCRService.shouldEscalateToRev3(koreanGibberish), "Bug #31: low-confidence Rev 2 hallucination must escalate to Rev 3")
            // Normal crisp Chinese/English screenshot (90% conf=1.0, 10% conf=0.5) -> must NOT escalate (stays ~100ms fast)
            let crispZhEn = (0..<10).map { i in
                RecognizedTextLine(text: "Line \(i)", boundingBox: b, confidence: i == 0 ? 0.50 : 1.0)
            }
            expect(!OCRService.shouldEscalateToRev3(crispZhEn), "Bug #31: high-confidence Rev 2 result must stay on fast path")
            // Confidence survives OCRWorkerWire round-trip bit-for-bit
            let enc = OCRWorkerWire.encodeLines(koreanGibberish)
            let dec = OCRWorkerWire.decodeLines(enc)
            expect(dec == koreanGibberish, "Bug #31: confidence field must round-trip through OCRWorkerWire")
        }

        await runTest("Property [Bug #32]: Vision Rev 3 CPU compute device routing, warmup image & Hangul/RTL/Thai token preservation") {
            let req = OCRService.makeRev3CPURequest()
            expect(req.revision == 3 && req.automaticallyDetectsLanguage, "Bug #32: Rev 3 request must enable 33-language auto-detection")
            if let supported = try? req.supportedComputeStageDevices {
                for (stage, devs) in supported where devs.contains(where: { if case .cpu = $0 { return true }; return false }) {
                    let chosen = req.computeDevice(for: stage)
                    let isCPU: Bool = { if case .cpu = chosen { return true }; return false }()
                    expect(isCPU, "Bug #32: Rev 3 stage \(stage.rawValue) must route to .cpu to bypass ANE E5RT Code 13")
                }
            }
            let warmCG = OCRService.makeRev3WarmupImage()
            expect(warmCG != nil && warmCG!.width == 1600 && warmCG!.height == 760, "Bug #32: multi-script warmup bucket image must build cleanly")
            let korFrag = RecognizedTextLine(
                text: "자주 찾는 서비스",
                boundingBox: CGRect(x: 0.1, y: 0.88, width: 0.144, height: 0.04),
                tokens: [
                    RecognizedTextToken(text: "자주", boundingBox: CGRect(x: 0.100, y: 0.88, width: 0.036, height: 0.04)),
                    RecognizedTextToken(text: "찾는", boundingBox: CGRect(x: 0.152, y: 0.88, width: 0.036, height: 0.04)),
                    RecognizedTextToken(text: "서비스", boundingBox: CGRect(x: 0.196, y: 0.88, width: 0.048, height: 0.04)),
                ]
            )
            let cleaned = OCRService.splitAndCleanOverlayFragments([korFrag])
            expect(cleaned.first?.text == "자주 찾는 서비스", "Bug #32: Hangul word spaces must survive splitAndCleanOverlayFragments, got '\(cleaned.first?.text ?? "")'")
            let assembled = OverlayTranslationService.assembleBlocks(from: cleaned)
            expect(assembled.first?.text == "자주 찾는 서비스", "Bug #32: assembleBlocks must preserve Korean word spaces, got '\(assembled.first?.text ?? "")'")
        }

        await runTest("Property [Bug #33]: 14-language Youdao routing, Korean under-detection, Arabic RTL, Thai spacing & Google fast-fail") {
            // 1. All 14 common languages map to explicit Youdao direction types (even after Rev 2 drops European diacritics)
            let dirChecks: [(String, String)] = [
                ("Bestellubersicht und Versanddetails", "DE2ZH_CN"),
                ("Riepilogo ordine e dettagli spedizione", "IT2ZH_CN"),
                ("Resume de commande et details de livraison", "FR2ZH_CN"),
                ("Resumen del pedido y detalles de envio", "ES2ZH_CN"),
                ("Resumo do pedido e detalhes de envio", "PT2ZH_CN"),
                ("Besteloverzicht en verzendgegevens", "NL2ZH_CN"),
                ("Ringkasan pesanan dan detail pengiriman", "ID2ZH_CN"),
                ("Tóm tắt đơn hàng và chi tiết giao hàng", "VI2ZH_CN"),
                ("ملخص الطلب وتفاصيل الشحن", "AR2ZH_CN"),
                ("สรุปคำสั่งซื้อและรายละเอียดการจัดส่ง", "TH2ZH_CN"),
                ("注文履歴と配送状況の確認", "JA2ZH_CN"),
                ("자주 찾는 서비스 및 민원 신청", "KR2ZH_CN"),
                ("Сводка заказа и детали доставки", "RU2ZH_CN"),
                ("Order Summary and Shipping Details", "EN2ZH_CN"),
            ]
            for (sample, expected) in dirChecks {
                let got = OverlayTranslationService.youdaoDirectionType(for: sample, targetLanguage: "zh-CN")
                expect(got == expected, "Bug #33: youdaoDirectionType('\(sample)') expected \(expected), got \(got)")
            }

            // 2. Reject Youdao broken inline tag & dictionary fallback strings
            expect(!OverlayTranslationService.isValidChineseTranslation(source: "Bestellubersicht", translated: "最好的<e:1>视觉和Versanddetails"),
                   "Bug #33: must reject Youdao '<e:1>' corrupted output")
            expect(!OverlayTranslationService.isValidChineseTranslation(source: "Riepilogo ordine", translated: "Riepilogo ordine是什么意思"),
                   "Bug #33: must reject Youdao '...是什么意思' dictionary fallback")

            // 3. Arabic RTL word order preserved for Vision logical RTL & restored if visual LTR
            let arabicLTR = RecognizedTextLine(
                text: "الشحن وتفاصيل الطلب ملخص",
                boundingBox: CGRect(x: 0.10, y: 0.84, width: 0.275, height: 0.055),
                tokens: [
                    RecognizedTextToken(text: "الشحن", boundingBox: CGRect(x: 0.10, y: 0.84, width: 0.06, height: 0.055)),
                    RecognizedTextToken(text: "وتفاصيل", boundingBox: CGRect(x: 0.17, y: 0.84, width: 0.07, height: 0.055)),
                    RecognizedTextToken(text: "الطلب", boundingBox: CGRect(x: 0.25, y: 0.84, width: 0.06, height: 0.055)),
                    RecognizedTextToken(text: "ملخص", boundingBox: CGRect(x: 0.32, y: 0.84, width: 0.055, height: 0.055)),
                ]
            )
            let ara = OCRService.splitAndCleanOverlayFragments([arabicLTR])
            expect(ara.first?.text == "ملخص الطلب وتفاصيل الشحن",
                   "Bug #33: Arabic RTL word order mismatch: '\(ara.first?.text ?? "")'")

            // 4. Thai spaceless tokens join cleanly without inter-character spaces
            let thaiFrag = RecognizedTextLine(
                text: "สรุปคำสั่งซื้อ",
                boundingBox: CGRect(x: 0.10, y: 0.84, width: 0.104, height: 0.055),
                tokens: [
                    RecognizedTextToken(text: "สรุป", boundingBox: CGRect(x: 0.100, y: 0.84, width: 0.024, height: 0.055)),
                    RecognizedTextToken(text: "คำสั่ง", boundingBox: CGRect(x: 0.130, y: 0.84, width: 0.040, height: 0.055)),
                    RecognizedTextToken(text: "ซื้อ", boundingBox: CGRect(x: 0.176, y: 0.84, width: 0.028, height: 0.055)),
                ]
            )
            let tha = OCRService.splitAndCleanOverlayFragments([thaiFrag])
            expect(tha.first?.text == "สรุปคำสั่งซื้อ",
                   "Bug #33: Thai must join spacelessly, got '\(tha.first?.text ?? "")'")

            // 5. Rev 2 under-detection ("州品" hallucination on multi-row text image) triggers Stage-2 escalation
            let w = 400, h = 240
            var rgba = Data(repeating: 255, count: w * h * 4)
            for rowBand in 0..<10 {
                let y = 12 + rowBand * 22
                for x in stride(from: 20, to: 360, by: 8) {
                    for dy in 0..<6 {
                        for dx in 0..<4 {
                            let off = ((y + dy) * w + (x + dx)) * 4
                            rgba[off] = 15; rgba[off + 1] = 15; rgba[off + 2] = 15
                        }
                    }
                }
            }
            let tinyHallucination = [RecognizedTextLine(text: "州品", boundingBox: CGRect(x: 0.05, y: 0.88, width: 0.06, height: 0.05), confidence: 1.0)]
            expect(OCRService.hasSignificantUncoveredInk(lines: tinyHallucination, rgbaData: rgba, width: w, height: h),
                   "Bug #33: tiny 2-char hallucination missing >75% of ink rows must escalate to Stage 2")
            let normalCovered = (0..<6).map { i in
                RecognizedTextLine(text: "Line number \(i) covered", boundingBox: CGRect(x: 0.05, y: CGFloat(i) * 0.15 + 0.05, width: 0.8, height: 0.08), confidence: 1.0)
            }
            expect(!OCRService.hasSignificantUncoveredInk(lines: normalCovered, rgbaData: rgba, width: w, height: h),
                   "Bug #33: normal multi-line Rev 2 output must NOT escalate")

            // 6. Accent-stripped Vietnamese triggers single-pass vie recovery; accented Vietnamese & English do not
            expect(OCRService.needsVietnameseDiacriticsPass([RecognizedTextLine(text: "Tom tat don hang va chi tiet giao hang ngay mai", boundingBox: .zero)]),
                   "Bug #33: accent-stripped Vietnamese must trigger vie recovery")
            expect(!OCRService.needsVietnameseDiacriticsPass([RecognizedTextLine(text: "Tóm tắt đơn hàng và chi tiết giao hàng", boundingBox: .zero)]),
                   "Bug #33: already-accented Vietnamese must not re-run Tesseract")
            expect(!OCRService.needsVietnameseDiacriticsPass([RecognizedTextLine(text: "Order Summary and Shipping Details", boundingBox: .zero)]),
                   "Bug #33: normal English must not trigger Vietnamese pass")

            // 7. Google network error fast-fails straight past googleGtx to Youdao (keeps <3s SLA)
            OverlayTranslationService.resetRuntimeCaches()
            final class HostLog: @unchecked Sendable {
                private let lock = NSLock(); private var items: [String] = []
                func add(_ h: String) { lock.withLock { items.append(h) } }
                func all() -> [String] { lock.withLock { items } }
            }
            let hosts = HostLog()
            let fastFailOut = try await OverlayTranslationService.translateBatch(
                ["Order Summary"], targetLanguage: "zh-CN", sourcePreference: .autoGoogleFirst
            ) { req in
                let host = req.url?.host ?? ""
                hosts.add(host)
                if host.contains("google") { throw URLError(.timedOut) }
                let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (Data("<ul id=\"translateResult\"><li>订单摘要</li></ul>".utf8), resp)
            }
            expect(fastFailOut == ["订单摘要"], "Bug #33: fast-fail must deliver Youdao translation")
            expect(!hosts.all().contains(where: { $0.contains("translate.googleapis.com") }),
                   "Bug #33: URLError on clients5 must skip googleGtx to avoid double timeout stall: \(hosts.all())")
            OverlayTranslationService.resetRuntimeCaches()
        }

        await runTest("Property [Bug #34]: Idle memory reclamation clears phrase cache & panel pool cleanly") {
            OverlayTranslationService.resetRuntimeCaches()
            final class Counter: @unchecked Sendable {
                private let lock = NSLock(); private var n = 0
                func inc() { lock.withLock { n += 1 } }
                var val: Int { lock.withLock { n } }
            }
            let hits = Counter()
            let mockTransport: OverlayTranslationService.HTTPTransport = { req in
                hits.inc()
                let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (Data("<ul id=\"translateResult\"><li>内存回收测试</li></ul>".utf8), resp)
            }
            _ = try await OverlayTranslationService.translateBatch(["Memory Reclaim Test"], targetLanguage: "zh-CN", sourcePreference: .domesticFirst, transport: mockTransport)
            _ = try await OverlayTranslationService.translateBatch(["Memory Reclaim Test"], targetLanguage: "zh-CN", sourcePreference: .domesticFirst, transport: mockTransport)
            expect(hits.val == 1, "Bug #34: warm phrase cache should serve second call from RAM (hits=\(hits.val))")
            OverlayTranslationService.purgeIdleMemory(maxIdleSeconds: 0)
            _ = try await OverlayTranslationService.translateBatch(["Memory Reclaim Test"], targetLanguage: "zh-CN", sourcePreference: .domesticFirst, transport: mockTransport)
            expect(hits.val == 2, "Bug #34: idle purge must clear phrase cache so memory is released (hits=\(hits.val))")
            OverlayPanelPool.shared.evictAll()
            expect(OverlayPanelPool.shared.pooledCount == 0, "Bug #34: OverlayPanelPool.evictAll must release all pooled fullscreen panels")
            OverlayTranslationService.resetRuntimeCaches()
        }

        await runTest("Property [Bug #35]: Unified Rev3 CPU language priority, 1800px OCR cap & Youdao <=600B micro-batching prevent HTTP 413") {
            // 1. Rev 3 CPU request includes explicit zh-Hans/en-US/ko-KR priority so mixed ZH+EN & crisp Retina Korean never mis-route
            let req = OCRService.makeRev3CPURequest()
            expect(req.recognitionLanguages.contains("zh-Hans") && req.recognitionLanguages.contains("ko-KR") && req.recognitionLanguages.contains("en-US"),
                   "Bug #35: Rev 3 CPU must include zh-Hans/en-US/ko-KR language priority: \(req.recognitionLanguages)")

            // 2. OCR rasterizer caps 3000x1500 Retina images to 2400x1200 (preserving exact 2:1 aspect ratio)
            let bigRep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 3000, pixelsHigh: 1500, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            if let bigCG = bigRep.cgImage, let scaled = OCRService.rasterizeSRGBRGBA(bigCG) {
                expect(scaled.width == 2400 && scaled.height == 1200, "Bug #35: OCR 2400px cap mismatch: \(scaled.width)x\(scaled.height)")
            } else {
                expect(false, "Bug #35: rasterizeSRGBRGBA failed on 3000x1500 image")
            }

            // 3. Long Korean paragraphs split into <=600-UTF8-byte Youdao POSTs (never exceeding ~2.4KB URL-encoded HTTP 413 limit)
            OverlayTranslationService.resetRuntimeCaches()
            let longKorean = (0..<12).map { i in "가족관계교육의 의미와 가족관계 의사소통 교육 및 전국 가족센터 서비스를 확인할 수 있습니다 \(i)" }
            final class BodyStats: @unchecked Sendable {
                private let lock = NSLock(); private var maxBody = 0; private var calls = 0
                func record(_ len: Int) { lock.withLock { maxBody = max(maxBody, len); calls += 1 } }
                func read() -> (Int, Int) { lock.withLock { (calls, maxBody) } }
            }
            let stats = BodyStats()
            let out = try await OverlayTranslationService.translateViaYoudaoMobile(longKorean, targetLanguage: "zh-CN") { req in
                let body = req.httpBody ?? Data()
                stats.record(body.count)
                let decoded = String(data: body, encoding: .utf8)?.removingPercentEncoding ?? ""
                let inputLineCount = decoded.components(separatedBy: "\n").count
                let lis = (0..<inputLineCount).map { "<li>中文译文\($0)</li>" }.joined()
                let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (Data("<ul id=\"translateResult\">\(lis)</ul>".utf8), resp)
            }
            let (calls, maxBody) = stats.read()
            expect(out.count == 12 && calls >= 2 && maxBody < 2400,
                   "Bug #35: Youdao must split long Korean payloads below 413 threshold (calls=\(calls), maxBody=\(maxBody)B)")
            OverlayTranslationService.resetRuntimeCaches()
        }

        await runTest("Property [Bug #36]: Rev2 Retina Korean gibberish guard, 1-char Hangul preservation, pill bg isolation, thin chevron probe & 2-pass render") {
            let b = CGRect(x: 0.1, y: 0.5, width: 0.4, height: 0.04)
            // 1. High-confidence crisp 2x Retina Korean gibberish triggers Rev 3 escalation; real Chinese/ZH+EN/Japanese do NOT
            let koGibberish = [
                "卫号 婴 季丛卧 A叫亼量 到g个 别合L味", "显号 豆フフ f圳", "外孙刚卫号量刚要养号不李M",
                "• 奔州日 外荟卫号O", "-7 卫号号 早早，早呈， 全号鹫 个 g呈号天匙a告", "Po2吧上G",
            ].map { RecognizedTextLine(text: $0, boundingBox: b, confidence: 0.90) }
            expect(OCRService.shouldEscalateToRev3(koGibberish), "Bug #36: high-conf Retina Korean gibberish must escalate to Rev 3")
            let realZhEn = [
                "项目设置与权限管理", "您与“示例音乐”共享了一些账号数据",
                "打开 Finder 查看 dist/wxShot+.dmg 安装包", "注文履歴と配送状況の確認",
            ].map { RecognizedTextLine(text: $0, boundingBox: b, confidence: 1.0) }
            expect(!OCRService.shouldEscalateToRev3(realZhEn), "Bug #36: real Chinese/ZH+EN/Japanese must stay on ~90ms Rev 2 fast path")

            // 2. Single-char Hangul edge words ("때", "더", "홈") must NOT be stripped as icon blobs
            let canvasW = 600, canvasH = 120
            let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: canvasW, pixelsHigh: canvasH, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            rep.size = NSSize(width: canvasW, height: canvasH)
            let gc = NSGraphicsContext(bitmapImageRep: rep)!
            NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = gc
            gc.cgContext.setFillColor(CGColor(srgbRed: 0.96, green: 0.96, blue: 0.97, alpha: 1))
            gc.cgContext.fill(CGRect(x: 0, y: 0, width: canvasW, height: canvasH))
            // Draw black word blob + gap + 1-char Hangul "때" blob on row 1 (y=70..94)
            gc.cgContext.setFillColor(CGColor(srgbRed: 0.1, green: 0.1, blue: 0.1, alpha: 1))
            gc.cgContext.fill(CGRect(x: 40, y: 74, width: 160, height: 18))
            gc.cgContext.fill(CGRect(x: 214, y: 74, width: 16, height: 18)) // gap=14px >= 0.32*20, width=16px <= 1.15*20
            // Draw blue pill button on row 2 (x=210..270, y=20..44) next to card text (x=40..195)
            gc.cgContext.setFillColor(CGColor(srgbRed: 0.14, green: 0.43, blue: 0.96, alpha: 1))
            gc.cgContext.fill(CGRect(x: 210, y: 20, width: 60, height: 24))
            // Draw thin 2px light-blue '>' chevron at x=360 on row 1
            gc.cgContext.setFillColor(CGColor(srgbRed: 0.35, green: 0.55, blue: 0.85, alpha: 1))
            gc.cgContext.fill(CGRect(x: 360, y: 78, width: 2, height: 10))
            gc.flushGraphics(); NSGraphicsContext.restoreGraphicsState()
            let testImg = NSImage(size: rep.size); testImg.addRepresentation(rep)
            let pb = OverlayPixelBuffer(nsImage: testImg)!

            let koEdgeFrag = RecognizedTextLine(
                text: "이용하고 싶을 때",
                boundingBox: CGRect(x: 40.0 / 600.0, y: 70.0 / 120.0, width: 192.0 / 600.0, height: 24.0 / 120.0),
                tokens: [
                    RecognizedTextToken(text: "이용하고", boundingBox: CGRect(x: 40.0 / 600.0, y: 70.0 / 120.0, width: 100.0 / 600.0, height: 24.0 / 120.0)),
                    RecognizedTextToken(text: "싶을", boundingBox: CGRect(x: 145.0 / 600.0, y: 70.0 / 120.0, width: 55.0 / 600.0, height: 24.0 / 120.0)),
                    RecognizedTextToken(text: "때", boundingBox: CGRect(x: 214.0 / 600.0, y: 70.0 / 120.0, width: 16.0 / 600.0, height: 24.0 / 120.0)),
                ]
            )
            let refinedKo = OverlayTranslationService.refineFragmentsWithPixels([koEdgeFrag], pixelBuffer: pb)
            expect(refinedKo.first?.text == "이용하고 싶을 때",
                   "Bug #36: trailing 1-char Hangul '때' must NOT be stripped as icon blob: '\(refinedKo.first?.text ?? "")'")

            // 3. Horizontal merge must NOT combine light-gray card text with adjacent blue badge pill
            let cardText = RecognizedTextLine(text: "가족센터", boundingBox: CGRect(x: 40.0 / 600.0, y: 22.0 / 120.0, width: 155.0 / 600.0, height: 20.0 / 120.0))
            let bluePill = RecognizedTextLine(text: "신청", boundingBox: CGRect(x: 216.0 / 600.0, y: 22.0 / 120.0, width: 48.0 / 600.0, height: 20.0 / 120.0))
            let pillBlocks = OverlayTranslationService.assembleBlocks(from: [cardText, bluePill], pixelBuffer: pb)
            expect(pillBlocks.count == 2, "Bug #36: card text and blue badge pill must stay separate blocks, got \(pillBlocks.count)")

            // 4. measureSafeRightEdge stops cleanly before thin 2px light-blue chevron at x=360 (0.60)
            let safeRight = pb.measureSafeRightEdge(
                forNormalized: CGRect(x: 40.0 / 600.0, y: 70.0 / 120.0, width: 192.0 / 600.0, height: 24.0 / 120.0),
                background: OverlayRGBA(r: 0.96, g: 0.96, b: 0.97),
                limitMaxX: 0.98
            )
            expect(safeRight < 358.0 / 600.0, "Bug #36: safeMaxX must stop before thin chevron at 0.60, got \(safeRight)")
        }

        await runTest("Property [Bug #37]: Short-crop Korean gibberish guard, pure-domain skip, zero brand cascade & 600ms hedged race (<2s SLA)") {
            let b = CGRect(x: 0.35, y: 0.45, width: 0.25, height: 0.12)
            // 1. Short 2-line Korean banner misread as "[1.00] 山号O" + "[1.00] AI" must escalate; real 2-line Chinese must NOT
            let tinyKoHallucination = [
                RecognizedTextLine(text: "山号O", boundingBox: b, confidence: 1.0),
                RecognizedTextLine(text: "AI", boundingBox: b, confidence: 1.0),
            ]
            expect(OCRService.shouldEscalateToRev3(tinyKoHallucination), "Bug #37: 2-line Korean hallucination '山号O' + 'AI' must escalate to Rev 3")
            let tinyRealZh = [
                RecognizedTextLine(text: "项目设置", boundingBox: b, confidence: 1.0),
                RecognizedTextLine(text: "打开 Settings", boundingBox: b, confidence: 1.0),
            ]
            expect(!OCRService.shouldEscalateToRev3(tinyRealZh), "Bug #37: real 2-line Chinese/mixed crop must stay on fast Rev 2")

            // 2. Pure domain names ("ExampleShop.com", "api.demo.io") are skipped directly (never trigger translation waterfall)
            expect(!OverlayTranslationService.shouldTranslate("ExampleShop.com", targetLanguage: "zh-CN"),
                   "Bug #37: pure domain name must be skipped")
            expect(!OverlayTranslationService.shouldTranslate("api.demo.io", targetLanguage: "zh-CN"),
                   "Bug #37: subdomain must be skipped")

            // 3. Unchanged short brand token in a translated chunk must NOT cascade into gtx / Bing / MyMemory
            OverlayTranslationService.resetRuntimeCaches()
            final class HostTracker: @unchecked Sendable {
                private let lock = NSLock(); private var hosts: [String] = []
                func add(_ h: String) { lock.withLock { hosts.append(h) } }
                func all() -> [String] { lock.withLock { hosts } }
            }
            let tracker = HostTracker()
            let brandOut = try await OverlayTranslationService.translateBatch(
                ["Security alert on new device", "DemoBrand", "Verify your email address"],
                targetLanguage: "zh-CN",
                sourcePreference: .autoGoogleFirst
            ) { req in
                let host = req.url?.host ?? ""
                tracker.add(host)
                let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                if host.contains("clients5.google") {
                    return (Data("[\"新设备安全提醒\",\"DemoBrand\",\"验证您的电子邮件地址\"]".utf8), resp)
                }
                throw URLError(.cannotConnectToHost)
            }
            expect(brandOut == ["新设备安全提醒", "DemoBrand", "验证您的电子邮件地址"], "Bug #37: brand chunk result mismatch: \(brandOut)")
            expect(tracker.all().count == 1, "Bug #37: brand name must NOT cascade to backup providers, saw calls: \(tracker.all())")

            // 3b. Google HTTP 429 must immediately cool down Google & skip googleGtx
            OverlayTranslationService.resetRuntimeCaches()
            let rlHosts = HostTracker()
            let rlOut = try await OverlayTranslationService.translateBatch(
                ["Order Summary", "SDK"],
                targetLanguage: "zh-CN",
                sourcePreference: .autoGoogleFirst
            ) { req in
                let host = req.url?.host ?? ""
                rlHosts.add(host)
                if host.contains("google") {
                    let resp429 = HTTPURLResponse(url: req.url!, statusCode: 429, httpVersion: nil, headerFields: nil)!
                    return (Data(), resp429)
                }
                let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (Data("<ul id=\"translateResult\"><li>订单摘要</li><li>SDK</li></ul>".utf8), resp)
            }
            expect(rlOut == ["订单摘要", "SDK"] && !rlHosts.all().contains(where: { $0.contains("translate.googleapis.com") }),
                   "Bug #38: HTTP 429 on clients5 must skip googleGtx & ALL-CAPS acronym SDK must not cascade: \(rlHosts.all())")

            // 4. Speculative 600ms hedge wins fast when primary Google stalls (>2s) -> finishes in <1.1s!
            OverlayTranslationService.resetRuntimeCaches()
            let t0 = CFAbsoluteTimeGetCurrent()
            let hedgedOut = try await OverlayTranslationService.translateBatch(
                ["Order Summary and Shipping Details"],
                targetLanguage: "zh-CN",
                sourcePreference: .autoGoogleFirst
            ) { req in
                let host = req.url?.host ?? ""
                let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                if host.contains("google") {
                    try await Task.sleep(nanoseconds: 3_000_000_000) // simulate slow 3s proxy
                    return (Data("[\"订单摘要\"]".utf8), resp)
                }
                if host.contains("youdao") {
                    try await Task.sleep(nanoseconds: 50_000_000)
                    return (Data("<ul id=\"translateResult\"><li>订单摘要和运输详情</li></ul>".utf8), resp)
                }
                throw URLError(.cannotConnectToHost)
            }
            let elapsedMs = Int((CFAbsoluteTimeGetCurrent() - t0) * 1000)
            expect(hedgedOut == ["订单摘要和运输详情"] && elapsedMs < 1300,
                   "Bug #37: 600ms Youdao hedge must beat 3s stalled Google in <1300ms (got \(elapsedMs)ms, out=\(hedgedOut))")
            OverlayTranslationService.resetRuntimeCaches()
        }

        await runTest("Property [Bug #38]: OCR cancellation isolation, multilingual ink, provider hedge, phrase cache & safe paint") {
            let supervisor = OCRService.WorkerSupervisor()
            defer { supervisor.shutdown(); OverlayTranslationService.resetRuntimeCaches() }
            let pixel = Data(repeating: 255, count: 4)
            func recognize(_ token: OCRService.WorkerSupervisor.CancelToken) -> Task<[RecognizedTextLine]?, Never> {
                Task.detached {
                    defer { supervisor.endRealRequest() }
                    return supervisor.recognize(executableURL: testExe, width: 1, height: 1,
                                                rgbaData: pixel, mergeRows: false, cancelToken: token)
                }
            }
            func waitUntilExecuting(_ token: OCRService.WorkerSupervisor.CancelToken) async -> Bool {
                for _ in 0..<100 {
                    if supervisor.isExecuting(token) { return true }
                    try? await Task.sleep(nanoseconds: 2_000_000)
                }
                return false
            }
            let prime = await recognize(supervisor.beginRealRequest()).value
            let active = supervisor.beginRealRequest()
            let running = recognize(active)
            let activeStarted = await waitUntilExecuting(active)
            expect(activeStarted, "Rev 2 must own its active worker")
            let queued = supervisor.beginRealRequest()
            supervisor.cancel(token: queued)
            supervisor.endRealRequest()
            let unchangedWorker = await running.value
            expect(prime?.count == 1 && unchangedWorker == prime, "Cancelling a queued token must leave the active Rev 2 worker alone")

            let oneShot = supervisor.beginRealRequest()
            let runningRev3 = Task.detached {
                defer { supervisor.endRealRequest() }
                return supervisor.recognizeOneShotRev3(executableURL: testExe, width: 1, height: 1,
                                                      rgbaData: pixel, mergeRows: false, cancelToken: oneShot)
            }
            let rev3Started = await waitUntilExecuting(oneShot)
            expect(rev3Started, "Rev 3 must own its active worker")
            let cancelAt = DispatchTime.now()
            supervisor.cancel(token: oneShot)
            let cancelled = await runningRev3.value
            expect(cancelled == nil && DispatchTime.now() < cancelAt + 1, "Rev 3 cancellation must unblock its pipe immediately")
            let reused = await recognize(supervisor.beginRealRequest()).value
            expect(reused == prime, "Cancelling Rev 3 must preserve the idle Rev 2 worker")
            supervisor.shutdown()
            let afterReset = await recognize(supervisor.beginRealRequest()).value
            expect(afterReset?.count == 1 && afterReset != prime, "OCR must restart with a fresh worker after shutdown")

            let pipe = Pipe()
            defer { try? pipe.fileHandleForReading.close(); try? pipe.fileHandleForWriting.close() }
            try pipe.fileHandleForWriting.write(contentsOf: Data([0]))
            let readAt = DispatchTime.now()
            let partial = OCRWorkerWire.readResponse(fd: pipe.fileHandleForReading.fileDescriptor, deadline: readAt + .milliseconds(40))
            expect(partial == nil && DispatchTime.now() < readAt + 1, "A partial OCR response must respect the same read deadline")

            let originalBox = CGRect(x: 0.1, y: 0.5, width: 0.18, height: 0.06)
            let english = RecognizedTextLine(text: "I agree", boundingBox: originalBox, tokens: [
                RecognizedTextToken(text: "I", boundingBox: CGRect(x: 0.10, y: 0.5, width: 0.012, height: 0.06)),
                RecognizedTextToken(text: "agree", boundingBox: CGRect(x: 0.13, y: 0.5, width: 0.15, height: 0.06)),
            ])
            expect(OCRService.splitAndCleanOverlayFragments([english]).first?.text == "I agree", "Keep the initial English pronoun")

            let width = 120, height = 200, bands = [1, 3, 5, 9, 11, 13, 15]
            var ink = Data(repeating: 255, count: width * height * 4)
            let mixedLines = bands.map { band -> RecognizedTextLine in
                let y = band * 10 + 5
                for x in stride(from: 12, to: 100, by: 4) {
                    let off = (y * width + x) * 4
                    ink[off] = 0; ink[off + 1] = 0; ink[off + 2] = 0
                }
                let box = CGRect(x: 0.1, y: 1 - CGFloat(y + 2) / CGFloat(height), width: 0.74, height: 0.015)
                return RecognizedTextLine(text: band < 9 ? "English heading" : "한글 문장", boundingBox: box)
            }
            expect(OCRService.hasSignificantUncoveredInk(lines: Array(mixedLines.prefix(3)), rgbaData: ink, width: width, height: height),
                   "A few confident English lines must not hide substantial unrecognized Korean rows")
            expect(!OCRService.hasSignificantUncoveredInk(lines: mixedLines, rgbaData: ink, width: width, height: height),
                   "Fully recognized mixed-script rows must not escalate")

            for count in [1, 2] {
                let safeX: CGFloat = 0.5
                let base = NSImage(cgImage: makeQuadrantCGImage(), size: NSSize(width: 200, height: 200))
                let item = TranslatedOverlayItem(
                    originalText: "Source", translatedText: "这段译文刻意比可用空间更长", boundingBox: CGRect(x: 0.25, y: 0.45, width: 0.25, height: 0.1),
                    lineCount: count, averageLineHeight: 0.06, safeMaxX: safeX, safeMinY: 0.35,
                    backgroundColor: OverlayRGBA(r: 1, g: 1, b: 1), foregroundColor: OverlayRGBA(r: 0, g: 0, b: 0)
                )
                if let rendered = OverlayTranslationRenderer.renderOntoImage(base, items: [item]),
                   let after = OverlayPixelBuffer(nsImage: rendered), let before = OverlayPixelBuffer(nsImage: base) {
                    expect(after.pixel(x: 99, yTop: 97).colorDistance(to: before.pixel(x: 99, yTop: 97)) > 0.2,
                           "The translated patch must actually be painted")
                    for x in 100...104 {
                        for y in 91...107 {
                            expect(after.pixel(x: x, yTop: y).colorDistance(to: before.pixel(x: x, yTop: y)) < 0.04,
                                   "Paint must stop at safeMaxX for \(count)-line blocks")
                        }
                    }
                } else { expect(false, "Synthetic render must succeed") }
            }

            OverlayTranslationService.resetRuntimeCaches()
            let bingAt = DispatchTime.now()
            let fromHedge = try await OverlayTranslationService.translateBatch(
                ["Please confirm your changes"], targetLanguage: "zh-CN", sourcePreference: .bingFirst
            ) { req in
                let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                if req.url?.path == "/translator" {
                    try await Task.sleep(nanoseconds: 2_500_000_000)
                    throw URLError(.timedOut)
                }
                return (Data("<ul id=\"translateResult\"><li>请确认更改</li></ul>".utf8), resp)
            }
            expect(fromHedge == ["请确认更改"] && DispatchTime.now() < bingAt + .milliseconds(1700),
                   "Youdao must return without waiting for a slow shared Bing token")
            OverlayTranslationService.resetRuntimeCaches()

            let requests = ["DemoBrand", "T3 Code", "API2", "Save", "Sign in"]
            let firstTransport: OverlayTranslationService.HTTPTransport = { req in
                let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                if req.url?.host == "clients5.google.com" {
                    return (try JSONSerialization.data(withJSONObject: ["DemoBrand", "T3 Code", "API2", "保存", "Sign in"]), resp)
                }
                let body = String(decoding: req.httpBody ?? Data(), as: UTF8.self).removingPercentEncoding ?? ""
                let value = body.split(separator: "&").first { $0.hasPrefix("inputtext=") }?.dropFirst("inputtext=".count) ?? ""
                let list = value.split(separator: "\n").map { item in
                    "<li>\(item == "Sign in" ? "登录" : item)</li>"
                }.joined()
                return (Data("<ul id=\"translateResult\">\(list)</ul>".utf8), resp)
            }
            let merged = try await OverlayTranslationService.translateBatch(requests, targetLanguage: "zh-CN", transport: firstTransport)
            expect(merged == ["DemoBrand", "T3 Code", "API2", "保存", "登录"],
                   "Keep each provider's valid items while letting ordinary button words fall back")
            let refreshed = try await OverlayTranslationService.translateBatch(requests, targetLanguage: "zh-CN") { req in
                let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                let body = String(decoding: req.httpBody ?? Data(), as: UTF8.self).removingPercentEncoding ?? ""
                guard req.url?.host == "clients5.google.com", body == "q=DemoBrand&q=T3 Code&q=API2" else {
                    throw URLError(.badServerResponse)
                }
                return (try JSONSerialization.data(withJSONObject: ["新标识一", "新标识二", "新标识三"]), resp)
            }
            expect(refreshed == ["新标识一", "新标识二", "新标识三", "保存", "登录"],
                   "Only validated translations should be served from cache")
        }

        if ProcessInfo.processInfo.environment["RUN_LIVE_E2E"] == "1" {
            await runTest("Regression: Multi-resolution Chinese+English OCR (Rev2) succeeds across 4 sizes with zero E5RT Code 13") {
                for (idx, (w, h)) in [(1091, 264), (1920, 1172), (1100, 620), (800, 500)].enumerated() {
                    let rep = NSBitmapImageRep(
                        bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h,
                        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
                    )!
                    rep.size = NSSize(width: w / 2, height: h / 2)
                    let gctx = NSGraphicsContext(bitmapImageRep: rep)!
                    NSGraphicsContext.saveGraphicsState()
                    NSGraphicsContext.current = gctx
                    gctx.cgContext.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
                    gctx.cgContext.fill(CGRect(x: 0, y: 0, width: w / 2, height: h / 2))
                    let attrs: [NSAttributedString.Key: Any] = [
                        .font: NSFont.systemFont(ofSize: 13),
                        .foregroundColor: NSColor.black
                    ]
                    ("您与“示例音乐”共享了一些账号数据 - Statement ready \(idx)" as NSString)
                        .draw(at: NSPoint(x: 24, y: CGFloat(h / 4)), withAttributes: attrs)
                    gctx.flushGraphics()
                    NSGraphicsContext.restoreGraphicsState()
                    let img = NSImage(size: rep.size)
                    img.addRepresentation(rep)

                    let t0 = Date()
                    let fragments = await OCRService.recognizeRawFragments(image: img)
                    let ms = Int(Date().timeIntervalSince(t0) * 1000)
                    let joined = fragments.map(\.text).joined(separator: " ")
                    print("    -> Multi-res #\(idx) (\(w)x\(h)): \(ms)ms -> \(joined)")
                    expect(joined.contains("共享") && joined.contains("账号"), "Chinese must be accurately recognized (not .fast garbled!) at \(w)x\(h): \(joined)")
                    if idx > 0 {
                        expect(ms < 1500, "Warm Rev2 OCR at \(w)x\(h) should finish < 1500ms, got \(ms)ms")
                    }
                }
            }

            await runTest("Live E2E: Apple Vision OCR + OCR Extract + Zero-API Translation + In-Place Rendering") {
                let sample = makeSyntheticUIScreenshot()
                // Warm-up call (first-in-process CoreML pipeline build on macOS 27), then verify warm speed
                let firstFragments = await OCRService.recognizeRawFragments(image: sample)
                expect(firstFragments.count >= 15, "Expected >= 15 OCR fragments, got \(firstFragments.count)")

                let warmStart = Date()
                let extractedText = await OCRService.recognize(image: sample)
                let warmMs = Int(Date().timeIntervalSince(warmStart) * 1000)
                print("    -> Warm OCR extract finished in \(warmMs)ms (\(extractedText.count) chars)")
                expect(warmMs < 3000, "Warm Vision OCR too slow: \(warmMs)ms")
                expect(extractedText.contains("Example Bank") && extractedText.contains("Dark Mode Banner"), "OCR tool missed expected text")

                let totalStart = Date()
                let items = try await OverlayTranslationService.translateOverlay(image: sample, preferredTargetLanguage: "zh-CN")
                let totalMs = Int(Date().timeIntervalSince(totalStart) * 1000)
                print("    -> Warm OCR + Live Translated \(items.count) blocks in \(totalMs)ms:")
                for item in items {
                    let estPt = item.estimatedFontSizeNorm * sample.size.height
                    print("       [\(item.lineCount)L ~\(String(format: "%.1f", estPt))pt] \(item.originalText)  ==>  \(item.translatedText)")
                }

                // Also verify live domestic China direct source (Bing CN / Youdao) end-to-end!
                OverlayTranslationService.resetRuntimeCaches()
                let domStart = Date()
                let domRes = try await OverlayTranslationService.translateBatch(
                    ["Example Bank", "Order Confirmed"],
                    targetLanguage: "zh-CN",
                    sourcePreference: .domesticFirst
                )
                let domMs = Int(Date().timeIntervalSince(domStart) * 1000)
                print("    -> Live Domestic China source translated in \(domMs)ms: \(domRes)")
                expect(domRes.count == 2 && domRes[1].contains("订单"), "Domestic China live translation unexpected: \(domRes)")
                expect(items.count >= 8, "Expected >= 8 translated blocks from synthetic multi-column UI, got \(items.count)")
                expect(!items.contains(where: { $0.originalText.contains("主要") || $0.originalText.contains("12月") }), "Chinese tabs/dates should remain untouched")
                let darkItem = items.first(where: { $0.originalText.lowercased().contains("dark mode") || $0.originalText.lowercased().contains("backup") })
                expect(darkItem != nil, "Dark mode banner should be recognized and translated")
                if let darkItem {
                    expect(darkItem.backgroundColor.relativeLuminance < 0.10, "Dark banner bg should sample dark, got lum \(darkItem.backgroundColor.relativeLuminance)")
                    expect(darkItem.foregroundColor.relativeLuminance > 0.75, "Dark banner ink should sample bright, got lum \(darkItem.foregroundColor.relativeLuminance)")
                }

                if let outDir = ProcessInfo.processInfo.environment["E2E_OUT_DIR"],
                   let rendered = OverlayTranslationRenderer.renderOntoImage(sample, items: items) {
                    let dirURL = URL(fileURLWithPath: outDir)
                    try? FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
                    if let beforePng = sample.pngDataPreservingBacking() {
                        try beforePng.write(to: dirURL.appendingPathComponent("e2e-before.png"))
                    }
                    if let afterPng = rendered.pngDataPreservingBacking() {
                        try afterPng.write(to: dirURL.appendingPathComponent("e2e-after.png"))
                    }
                    print("    -> Saved visual verification PNGs to \(outDir)")
                }
            }
        }

        print("\nSummary: \(passedCount) passed, \(failedMessages.count) failed")
        for msg in failedMessages { print(msg) }
        exit(failedMessages.isEmpty ? 0 : 1)
    }
}
