import AppKit
import ScreenCaptureKit

struct ScreenCapturer {
    private final class Box<T>: @unchecked Sendable {
        private let lock = NSLock()
        private var val: T?
        func set(_ v: T?) { lock.withLock { val = v } }
        func get() -> T? { lock.withLock { val } }
    }

    static func capture(
        rect: CGRect, screen: NSScreen, excludingWindowNumbers: [CGWindowID] = [],
        timeout: TimeInterval? = nil, preparedContent: SCShareableContent? = nil
    ) -> NSImage? {
        guard rect.width > 0, rect.height > 0, AppPermissions.screenRecordingGranted else { return nil }
        let excluded = Set((excludingWindowNumbers + ToastWindow.captureExcludedWindowNumbers).filter { $0 > 0 })
        let reqID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
        let scale = max(screen.backingScaleFactor, 1)
        let box = Box<NSImage>()
        let sem = DispatchSemaphore(value: 0)
        let task = Task.detached {
            do {
                let content = try await (preparedContent != nil ? preparedContent! : SCShareableContent.current)
                guard let display = content.displays.first(where: { $0.displayID == reqID }) ?? content.displays.first else {
                    sem.signal(); return
                }
                let exWins = excluded.isEmpty ? [] : content.windows.filter { excluded.contains($0.windowID) }
                let db = CGDisplayBounds(display.displayID)
                let filter = SCContentFilter(display: display, excludingWindows: exWins)
                let effectiveScale = max(scale, CGFloat(filter.pointPixelScale))
                let cfg = SCStreamConfiguration()
                cfg.ignoreShadowsDisplay = false; cfg.ignoreShadowsSingleWindow = false
                cfg.captureResolution = .best; cfg.scalesToFit = false
                cfg.pixelFormat = kCVPixelFormatType_32BGRA
                cfg.sourceRect = CGRect(x: rect.origin.x - db.origin.x, y: rect.origin.y - db.origin.y, width: rect.width, height: rect.height)
                cfg.width = max(Int(round(rect.width * effectiveScale)), 1)
                cfg.height = max(Int(round(rect.height * effectiveScale)), 1)
                cfg.capturesAudio = false; cfg.showsCursor = false
                let cg = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
                box.set(Self.retinaImage(from: cg, scale: effectiveScale))
            } catch {}
            sem.signal()
        }
        if let timeout {
            if sem.wait(timeout: .now() + .milliseconds(max(1, Int(timeout * 1000)))) == .timedOut { task.cancel(); return nil }
        } else { sem.wait() }
        return box.get()
    }

    static func prepareShareableContent(timeout: TimeInterval = 3) -> SCShareableContent? {
        guard AppPermissions.screenRecordingGranted else { return nil }
        let box = Box<SCShareableContent>(), sem = DispatchSemaphore(value: 0)
        let task = Task.detached { box.set(try? await SCShareableContent.current); sem.signal() }
        if sem.wait(timeout: .now() + timeout) == .timedOut { task.cancel(); return nil }
        return box.get()
    }

    static func crop(from snapshot: CGImage, captureRect: CGRect, screen: NSScreen) -> NSImage? {
        guard captureRect.width > 0, captureRect.height > 0,
              let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else { return nil }
        let db = CGDisplayBounds(id)
        let sx = CGFloat(snapshot.width) / db.width, sy = CGFloat(snapshot.height) / db.height
        let fullBounds = CGRect(x: 0, y: 0, width: snapshot.width, height: snapshot.height)
        let cropRect = CGRect(x: (captureRect.origin.x - db.origin.x) * sx, y: (captureRect.origin.y - db.origin.y) * sy,
                              width: captureRect.width * sx, height: captureRect.height * sy).integral.intersection(fullBounds)
        guard !cropRect.isNull, cropRect.width >= 1, cropRect.height >= 1,
              let cg = snapshot.cropping(to: cropRect) else { return nil }
        let pointSize = NSSize(width: CGFloat(cg.width) / sx, height: CGFloat(cg.height) / sy)
        return retinaImage(from: cg, pointSize: pointSize)
    }

    static func retinaImage(from cg: CGImage, scale: CGFloat) -> NSImage {
        let s = max(scale, 1)
        return retinaImage(from: cg, pointSize: NSSize(width: CGFloat(cg.width) / s, height: CGFloat(cg.height) / s))
    }

    static func retinaImage(from cg: CGImage, pointSize: NSSize) -> NSImage {
        let rep = NSBitmapImageRep(cgImage: cg)
        rep.size = pointSize
        let img = NSImage(size: pointSize)
        img.addRepresentation(rep)
        return img
    }
}
