import CoreGraphics
import Foundation
import ScreenCaptureKit

struct ScreenSnapshotTarget: Sendable {
    let displayID: CGDirectDisplayID
    let bounds: CGRect
    let scale: CGFloat
}

enum ScreenSnapshotEvent: @unchecked Sendable {
    case image(displayID: CGDirectDisplayID, image: CGImage)
    case failure(displayID: CGDirectDisplayID, error: Error)
    case finished
}

typealias ScreenSnapshotCancellation = () -> Void

final class ScreenSnapshotProvider: @unchecked Sendable {
    static let shared = ScreenSnapshotProvider()

    private let lock = NSLock()
    private var cachedContent: SCShareableContent?
    private let cacheTTL: TimeInterval = 30
    private var epoch = 0
    private var cacheVersion = 0
    private var cacheEviction: DispatchWorkItem?
    private let permissionCheck: @Sendable () -> Bool
    private let fetchContent: @Sendable () async throws -> SCShareableContent

    init(
        permissionCheck: @escaping @Sendable () -> Bool = { AppPermissions.screenRecordingGranted },
        fetchContent: @escaping @Sendable () async throws -> SCShareableContent = {
            try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        }
    ) {
        self.permissionCheck = permissionCheck
        self.fetchContent = fetchContent
    }

    func invalidateCache() {
        lock.withLock { epoch += 1; clearCache() }
    }

    func prewarm() {
        guard permissionCheck() else { return }
        let ep = lock.withLock { epoch }
        Task.detached(priority: .utility) { _ = try? await self.content(required: [], epoch: ep) }
    }

    func invalidateAndPrewarm(displayIDs: Set<CGDirectDisplayID>) {
        let ep = lock.withLock { epoch += 1; clearCache(); return epoch }
        guard permissionCheck() else { return }
        Task.detached(priority: .utility) { _ = try? await self.content(required: displayIDs, epoch: ep) }
    }

    private final class Delivery: @unchecked Sendable {
        private let lock = NSLock()
        private var handler: ((ScreenSnapshotEvent) -> Void)?
        init(_ handler: @escaping (ScreenSnapshotEvent) -> Void) { self.handler = handler }
        func send(_ ev: ScreenSnapshotEvent) {
            let h = lock.withLock { handler }
            h?(ev)
        }
        func cancel() { lock.withLock { handler = nil } }
    }

    @discardableResult
    func capture(
        targets: [ScreenSnapshotTarget], excludingWindowNumbers: [CGWindowID] = [],
        eventHandler: @escaping (ScreenSnapshotEvent) -> Void
    ) -> ScreenSnapshotCancellation {
        let ep = lock.withLock { epoch }
        let reqIDs = Set(targets.map(\.displayID))
        let excluded = Set(excludingWindowNumbers)
        let delivery = Delivery(eventHandler)
        let task = Task.detached(priority: .userInitiated) {
            guard !Task.isCancelled else { return }
            do {
                let content = try await self.content(required: reqIDs, requiredWindows: excluded, epoch: ep)
                guard !Task.isCancelled else { return }
                await withTaskGroup(of: ScreenSnapshotEvent.self) { group in
                    for target in targets {
                        group.addTask { await Self.captureOne(target: target, content: content, excluded: excluded) }
                    }
                    for await ev in group {
                        if Task.isCancelled { group.cancelAll(); return }
                        delivery.send(ev)
                    }
                }
            } catch {
                guard !Task.isCancelled else { return }
                targets.forEach { delivery.send(.failure(displayID: $0.displayID, error: error)) }
            }
            if !Task.isCancelled { delivery.send(.finished) }
        }
        return {
            delivery.cancel()
            task.cancel()
        }
    }

    private func clearCache() {
        cacheVersion += 1
        cacheEviction?.cancel(); cacheEviction = nil
        cachedContent = nil
    }

    private func scheduleCacheEviction() {
        cacheEviction?.cancel()
        cacheVersion += 1
        let version = cacheVersion
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.lock.withLock {
                if self.cacheVersion == version { self.clearCache() }
            }
        }
        cacheEviction = work
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + cacheTTL, execute: work)
    }

    private func content(
        required: Set<CGDirectDisplayID>, requiredWindows: Set<CGWindowID> = [], epoch ep: Int
    ) async throws -> SCShareableContent {
        guard permissionCheck() else { throw CancellationError() }
        if let cached = lock.withLock({ () -> SCShareableContent? in
            guard epoch == ep, let c = cachedContent,
                  required.isSubset(of: Set(c.displays.map(\.displayID))),
                  requiredWindows.isEmpty || requiredWindows.isSubset(of: Set(c.windows.map(\.windowID))) else { return nil }
            scheduleCacheEviction()
            return c
        }) { return cached }
        let fresh = try await fetchContent()
        try Task.checkCancellation()
        lock.withLock {
            if epoch == ep {
                cachedContent = fresh
                scheduleCacheEviction()
            }
        }
        return fresh
    }

    private static func captureOne(
        target: ScreenSnapshotTarget, content: SCShareableContent, excluded: Set<CGWindowID>
    ) async -> ScreenSnapshotEvent {
        guard !Task.isCancelled, target.bounds.width > 0, target.bounds.height > 0, target.scale > 0,
              let display = content.displays.first(where: { $0.displayID == target.displayID }) else {
            return .failure(displayID: target.displayID, error: CancellationError())
        }
        let windows = excluded.isEmpty ? [] : content.windows.filter { excluded.contains($0.windowID) }
        let filter = SCContentFilter(display: display, excludingWindows: windows)
        let effectiveScale = max(target.scale, CGFloat(filter.pointPixelScale))
        let mode = CGDisplayCopyDisplayMode(target.displayID)
        let nativeW = mode.map { max($0.pixelWidth, Int(round(target.bounds.width * effectiveScale))) } ?? Int(round(target.bounds.width * effectiveScale))
        let nativeH = mode.map { max($0.pixelHeight, Int(round(target.bounds.height * effectiveScale))) } ?? Int(round(target.bounds.height * effectiveScale))
        let cfg = SCStreamConfiguration()
        cfg.width = max(nativeW, 1)
        cfg.height = max(nativeH, 1)
        cfg.capturesAudio = false; cfg.showsCursor = false; cfg.captureResolution = .best
        cfg.scalesToFit = false; cfg.pixelFormat = kCVPixelFormatType_32BGRA
        cfg.ignoreShadowsDisplay = false; cfg.ignoreShadowsSingleWindow = false; cfg.queueDepth = 1
        do {
            return .image(displayID: target.displayID, image: try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg))
        } catch {
            return .failure(displayID: target.displayID, error: error)
        }
    }
}
