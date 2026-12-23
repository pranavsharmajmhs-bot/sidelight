import AppKit
import ImageIO
import ScreenCaptureKit
import SidelightCore
import UniformTypeIdentifiers

/// Takes single pictures on request. There is no continuous recording and nothing is written to disk.
public final class MacScreenCapturer: ScreenCapturer, @unchecked Sendable {
    private let lock = NSLock()
    private var excluded: Set<String> = []

    public init() {}

    /// Apps left out of every picture, by bundle id. Sidelight's own windows are always left out.
    public func exclude(_ bundleIDs: Set<String>) { lock.withLock { excluded = bundleIDs } }

    public func displays() async -> [DisplayInfo] {
        await MainActor.run {
            NSScreen.screens.compactMap { screen in
                guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else { return nil }
                return DisplayInfo(id: id, name: screen.localizedName, frame: CGDisplayBounds(id), scale: screen.backingScaleFactor,
                                   isMain: CGDisplayIsMain(id) != 0)
            }
        }
    }

    public func capture(_ display: DisplayInfo, region: CGRect?) async throws -> Screenshot {
        guard CGPreflightScreenCaptureAccess() else { throw CaptureError.notPermitted }
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let target = content.displays.first(where: { $0.displayID == display.id }) else { throw CaptureError.displayMissing }
            let hidden = lock.withLock { excluded }
            let own = ProcessInfo.processInfo.processIdentifier
            let apps = content.applications.filter { $0.processID == own || hidden.contains($0.bundleIdentifier) }
            let filter = SCContentFilter(display: target, excludingApplications: apps, exceptingWindows: [])

            let area = region ?? display.frame
            let native = PixelSize(width: max(1, Int(area.width * display.scale)), height: max(1, Int(area.height * display.scale)))
            let size = ImageSizer.fit(native)
            let config = SCStreamConfiguration()
            config.width = size.width
            config.height = size.height
            config.showsCursor = true
            if region != nil { config.sourceRect = area.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY) }
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            return Screenshot(image: ImageData(data: try Self.jpeg(image), mediaType: "image/jpeg"),
                              size: PixelSize(width: image.width, height: image.height), display: display)
        } catch let error as CaptureError {
            throw error
        } catch {
            throw CGPreflightScreenCaptureAccess() ? CaptureError.failed(error.localizedDescription) : CaptureError.notPermitted
        }
    }

    private static func jpeg(_ image: CGImage) throws -> Data {
        let data = NSMutableData()
        guard let out = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw CaptureError.failed("The picture could not be encoded.")
        }
        CGImageDestinationAddImage(out, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        guard CGImageDestinationFinalize(out) else { throw CaptureError.failed("The picture could not be encoded.") }
        return data as Data
    }
}
