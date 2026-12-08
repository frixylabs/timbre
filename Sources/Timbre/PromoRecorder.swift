import AppKit
@preconcurrency import ScreenCaptureKit

/// Records Timbre's own window to a movie for promo mode, using ScreenCaptureKit
/// (needs Screen Recording permission the first time). No cursor, no audio.
@MainActor
final class PromoRecorder: NSObject, SCRecordingOutputDelegate, SCStreamDelegate {
    private var stream: SCStream?
    private var filter: SCContentFilter?
    private var shotConfig: SCStreamConfiguration?
    private var shotIndex = 0
    let url: URL

    override init() {
        let desktop = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        url = desktop.appendingPathComponent("Timbre Promo.mov")
        super.init()
    }

    func start(window: NSWindow) async throws {
        try? FileManager.default.removeItem(at: url)
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let target = content.windows.first(where: { $0.windowID == CGWindowID(window.windowNumber) }) else {
            throw CocoaError(.featureUnsupported)
        }
        let filter = SCContentFilter(desktopIndependentWindow: target)
        let config = SCStreamConfiguration()
        config.width = Int(filter.contentRect.width * CGFloat(filter.pointPixelScale))
        config.height = Int(filter.contentRect.height * CGFloat(filter.pointPixelScale))
        config.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        config.showsCursor = false
        config.capturesAudio = false
        config.ignoreShadowsSingleWindow = true

        let recording = SCRecordingOutputConfiguration()
        recording.outputURL = url
        recording.outputFileType = .mov
        recording.videoCodecType = .hevc
        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addRecordingOutput(SCRecordingOutput(configuration: recording, delegate: self))
        try await stream.startCapture()
        self.stream = stream
        self.filter = filter
        self.shotConfig = config
        Self.log("capture started: window \(window.windowNumber), \(config.width)×\(config.height) → \(url.path)")
    }

    /// Appends a line to ~/Library/Logs/Timbre-promo.log.
    static func log(_ message: String) {
        let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Timbre-promo.log")
        let line = "\(Date()) \(message)\n"
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile(); handle.write(Data(line.utf8)); try? handle.close()
        } else {
            try? Data(line.utf8).write(to: url)
        }
    }

    nonisolated func recordingOutputDidStartRecording(_ recordingOutput: SCRecordingOutput) {
        Task { @MainActor in Self.log("recording started") }
    }

    nonisolated func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: Error) {
        let text = "\(error)"
        Task { @MainActor in Self.log("recording failed: \(text)") }
    }

    nonisolated func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) {
        Task { @MainActor in Self.log("recording finished") }
    }

    /// Saves a lossless PNG of the window to ~/Desktop/Timbre Screenshots.
    func snapshot(_ name: String) {
        guard let filter, let shotConfig else { return }
        shotIndex += 1
        let index = shotIndex
        let folder = url.deletingLastPathComponent().appendingPathComponent("Timbre Screenshots", isDirectory: true)
        Task {
            do {
                let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: shotConfig)
                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let file = folder.appendingPathComponent(String(format: "%02d %@.png", index, name))
                try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: file)
                Self.log("screenshot \(file.lastPathComponent)")
            } catch {
                Self.log("screenshot \(name) failed: \(error)")
            }
        }
    }

    nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
        let text = "\(error)"
        Task { @MainActor in Self.log("stream stopped with error: \(text)") }
    }

    func stop() async {
        Self.log("stopping; visible windows: \(NSApp.windows.filter(\.isVisible).map(\.windowNumber))")
        try? await stream?.stopCapture()
        stream = nil
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
}
