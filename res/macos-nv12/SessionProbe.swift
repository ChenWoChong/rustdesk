// Only compiled into a disposable copy of the macOS texture plugin.
import AppKit
import AVFoundation

enum SessionProbe {
    private static let flag = ProcessInfo.processInfo.environment["RD_PROBE_FLAG"]
    private static let peer = ProcessInfo.processInfo.environment["RUSTDESK_THUNDERBOLT_PEER"]
    private static var layer: AVSampleBufferDisplayLayer?
    private static var observer: NSObjectProtocol?

    private static func detach() {
        layer?.removeFromSuperlayer()
        layer = nil
        if let token = observer {
            NotificationCenter.default.removeObserver(token)
            observer = nil
        }
    }

    // Read only the 18-bit clock inside the two colored test delimiters.
    static func mark(_ buffer: CVPixelBuffer, _ phase: String) {
        guard flag != nil, CVPixelBufferGetWidth(buffer) == 5120,
              CVPixelBufferGetHeight(buffer) == 2880,
              CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
              CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let uv = CVPixelBufferGetBaseAddressOfPlane(buffer, 1),
              let y = CVPixelBufferGetBaseAddressOfPlane(buffer, 0) else { return }
        let chroma = uv.advanced(by: 950 * CVPixelBufferGetBytesPerRowOfPlane(buffer, 1))
            .assumingMemoryBound(to: UInt8.self)
        guard chroma[614] > 150, chroma[615] > 150,
              chroma[4506] > 130, chroma[4507] < 95 else { return }
        let row = y.advanced(by: 1900 * CVPixelBufferGetBytesPerRowOfPlane(buffer, 0))
            .assumingMemoryBound(to: UInt8.self)
        var value = 0
        for i in 0..<18 {
            let luma = row[512 * (8 + 2 * i) / 5]
            if luma > 190 { value |= 1 << i }
            else if luma > 65 { return }
        }
        let time = Double(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1e6
        fputs("probe \(phase) \(time) \(value)\n", stderr)
    }

    static func present(_ buffer: CVPixelBuffer) -> Bool {
        guard let flag = flag, let peer = peer else { return false }
        mark(buffer, "receive")
        guard !Thread.isMainThread, FileManager.default.fileExists(atPath: flag),
              CVPixelBufferGetWidth(buffer) == 5120, CVPixelBufferGetHeight(buffer) == 2880,
              CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        else {
            DispatchQueue.main.async { if layer != nil { detach() } }
            return false
        }
        var format: CMVideoFormatDescription?
        var sample: CMSampleBuffer?
        var timing = CMSampleTimingInfo(duration: .invalid,
            presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()), decodeTimeStamp: .invalid)
        guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: buffer,
                  formatDescriptionOut: &format) == 0,
              let format = format,
              CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: buffer,
                  formatDescription: format, sampleTiming: &timing, sampleBufferOut: &sample) == 0,
              let sample = sample else {
            DispatchQueue.main.async { detach() }
            return false
        }
        sample.sampleAttachments[0][.displayImmediately] = true
        return DispatchQueue.main.sync {
            guard let window = NSApp.keyWindow, window.title.contains(peer),
                  window.styleMask.contains(.fullScreen), let view = window.contentView,
                  let parent = view.layer, view.convertToBacking(view.bounds).size == CGSize(width: 5120, height: 2880)
            else { detach(); return false }
            if layer?.superlayer !== parent {
                detach()
                let video = AVSampleBufferDisplayLayer()
                video.frame = parent.bounds
                video.contentsScale = window.backingScaleFactor
                video.zPosition = 1000
                parent.addSublayer(video)
                layer = video
                observer = NotificationCenter.default.addObserver(
                    forName: NSWindow.didResignKeyNotification, object: window, queue: .main
                ) { _ in detach() }
                fputs("probe attached\n", stderr)
            }
            guard let video = layer, video.status != .failed else { detach(); return false }
            if video.isReadyForMoreMediaData {
                video.enqueue(sample)
                mark(buffer, "native")
            } else { fputs("probe skip\n", stderr) }
            return true
        }
    }
}
