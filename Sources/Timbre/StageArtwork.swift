import AppKit
import AirPodsKit
import os
import UniformTypeIdentifiers
import CoreAudio
import SonyHeadphonesKit

/// The picture on the stage and where its speakers are, so the playback motion
/// (pumping cups, sound waves) stays attached to the right spots.
///
/// Sony headphones use Timbre's own render. AirPods use the product images macOS
/// itself ships for its headphone settings, read from the system at run time:
/// they are never copied into Timbre or its repository.
struct StageArtwork: Equatable, Sendable {
    enum Kind: Equatable, Sendable { case sony, earbuds, overEar, mac }

    let id: String
    let kind: Kind
    let label: String
    /// Width over height of the (cropped) image.
    let aspect: Double
    /// How much of the usual stage the picture takes: earbuds are small and wide.
    let size: Double
    /// Speaker centres and radii, as fractions of the image width/height (radius: of width).
    let cups: [HeadphoneStage.Cup]
    private let source: Source

    private enum Source: Equatable, Sendable {
        case bundled(String)
        case system(String)
        /// This Mac's own picture, as Finder shows it.
        case thisMac
    }

    static func == (a: Self, b: Self) -> Bool { a.id == b.id }

    /// Sony's finishes recolour this render; Apple's images already show the real colour.
    var tintable: Bool { kind == .sony }
    /// Earbuds come out of their case when the app opens.
    var hasCase: Bool { kind == .earbuds }

    var image: NSImage? { Self.cache.image(for: self) }

    fileprivate var imageSource: (path: String, bundled: Bool) {
        switch source {
        case .bundled(let name): (name, true)
        case .system(let path): (path, false)
        case .thisMac: ("", false)
        }
    }

    fileprivate var isThisMac: Bool { source == .thisMac }

    // MARK: Catalogue

    static let sony = StageArtwork(
        id: "sony", kind: .sony, label: "Sony headphones", aspect: 1312.0 / 1199.0, size: 1,
        cups: [.init(x: 0.309, y: 0.705, radius: 0.156, side: -1), .init(x: 0.655, y: 0.697, radius: 0.204, side: 1)],
        source: .bundled("headphones-hero"))

    private static let assets = "/System/Library/PrivateFrameworks/HeadphoneAssets.framework/Versions/A/Resources/"

    static let airPodsPro = StageArtwork(
        id: "airpods-pro", kind: .earbuds, label: "AirPods Pro", aspect: 722.0 / 364.0, size: 0.8,
        cups: [.init(x: 0.16, y: 0.30, radius: 0.12, side: -1), .init(x: 0.84, y: 0.30, radius: 0.12, side: 1)],
        source: .system(assets + "B698_Translate.ca/assets/AirPodsPro1-2_translator_996x702.png"))

    static let airPodsPro3 = StageArtwork(
        id: "airpods-pro-3", kind: .earbuds, label: "AirPods Pro 3", aspect: 828.0 / 395.0, size: 0.8,
        cups: [.init(x: 0.17, y: 0.27, radius: 0.13, side: -1), .init(x: 0.83, y: 0.27, radius: 0.13, side: 1)],
        source: .system(assets + "B788_Translate.ca/assets/AirPodsPro1-3_translate.png"))

    static let airPods = StageArtwork(
        id: "airpods", kind: .earbuds, label: "AirPods", aspect: 712.0 / 370.0, size: 0.78,
        cups: [.init(x: 0.16, y: 0.24, radius: 0.13, side: -1), .init(x: 0.84, y: 0.24, radius: 0.13, side: 1)],
        source: .system(assets + "B768_Translate.ca/assets/AirPods1-4_translator_996x702.png"))

    static let airPodsMax = StageArtwork(
        id: "airpods-max", kind: .overEar, label: "AirPods Max", aspect: 476.0 / 622.0, size: 1,
        cups: [.init(x: 0.27, y: 0.80, radius: 0.25, side: -1), .init(x: 0.72, y: 0.78, radius: 0.24, side: 1)],
        // Starlight: the light finish, closest to Timbre's palette.
        source: .system(assets + "B515d-Translate-CL19.ca/assets/AirPodsMax1-2_CL-19_Translate_v14.png"))

    /// This Mac, for when it plays through its own speakers: Apple's picture of this exact
    /// model, as Finder shows it. The sound comes from either side of the keyboard.
    @MainActor static let mac: StageArtwork = {
        let picture = ImageCache.thisMac()
        let aspect = picture.map { $0.size.width / max(1, $0.size.height) } ?? 1.6
        return StageArtwork(id: "mac", kind: .mac, label: ImageCache.thisMacName ?? "Mac", aspect: aspect, size: 0.88,
                            cups: [.init(x: 0.05, y: 0.9, radius: 0.06, side: -1), .init(x: 0.95, y: 0.9, radius: 0.06, side: 1)],
                            source: .thisMac)
    }()

    static func forAirPods(productID: UInt16) -> StageArtwork {
        switch productID {
        case 0x200a, 0x201f: airPodsMax
        case 0x2027: airPodsPro3
        case 0x200e, 0x2014, 0x2024: airPodsPro
        default: airPods
        }
    }

    /// What the stage shows: the headphones the Mac plays through, or the Mac itself.
    /// Nil while that's not known yet (Sony output before Timbre has connected).
    @MainActor static func current(for headphones: HeadphonesController, playback: PlaybackMonitor) -> StageArtwork? {
        switch playback.outputKind {
        case .other: return mac
        case .sony: return sony
        case .airPods(let productID):
            if headphones.brand == .apple, let model = headphones.airPodsModel { return forAirPods(productID: model.productID) }
            return productID.map(forAirPods)
        }
    }

    /// Before anything has connected: what the Mac is playing through. A Bluetooth
    /// output's ID carries the device's address, which identifies the exact product,
    /// from what Timbre saw there before or from the IDs macOS keeps for it.
    @MainActor static func atLaunch() -> StageArtwork {
        let start = Date()
        let artwork = launchArtwork()
        Logger(subsystem: "app.timbre.mac", category: "Stage")
            .debug("launch artwork \(artwork.id) in \(Int(Date().timeIntervalSince(start) * 1000)) ms")
        return artwork
    }

    @MainActor private static func launchArtwork() -> StageArtwork {
        let defaults = UserDefaults.standard
        let remembered = defaults.string(forKey: "stageArtwork").flatMap(named)
        guard let output = AudioDevices.defaultOutput() else { return remembered ?? sony }
        if let address = HeadphonesRegistry.bluetoothAddress(in: output.uid),
           let known = (defaults.dictionary(forKey: "stageArtworkByAddress")?[address] as? String).flatMap(named) {
            return known
        }
        switch HeadphonesRegistry.kind(name: output.name, uid: output.uid) {
        case .other: return mac
        case .sony: return sony
        case .airPods(let productID?): return forAirPods(productID: productID)
        case .airPods(nil):
            if output.name.localizedCaseInsensitiveContains("Max") { return airPodsMax }
            if output.name.localizedCaseInsensitiveContains("Pro") { return remembered?.id == airPodsPro3.id ? airPodsPro3 : airPodsPro }
            return airPods
        }
    }

    /// Remembers this artwork for the next launch, and for the device at `address`.
    func remember(address: String?) {
        let defaults = UserDefaults.standard
        defaults.set(id, forKey: "stageArtwork")
        guard let address else { return }
        var known = defaults.dictionary(forKey: "stageArtworkByAddress") ?? [:]
        known[Self.normalized(address)] = id
        defaults.set(known, forKey: "stageArtworkByAddress")
    }

    private static func normalized(_ address: String) -> String {
        address.lowercased().replacingOccurrences(of: ":", with: "-")
    }

    @MainActor static func named(_ id: String) -> StageArtwork? {
        [sony, airPodsPro, airPodsPro3, airPods, airPodsMax, mac].first { $0.id == id }
    }

    private static let cache = ImageCache()
}

/// Loads each picture once. System images are cropped to their visible pixels,
/// so they sit on the stage exactly like Timbre's own render.
private final class ImageCache: @unchecked Sendable {
    private var images: [String: NSImage] = [:]
    private var missing: Set<String> = []
    private let lock = NSLock()

    func image(for artwork: StageArtwork) -> NSImage? {
        lock.lock(); defer { lock.unlock() }
        if let image = images[artwork.id] { return image }
        if missing.contains(artwork.id) { return StageArtwork.sony.id == artwork.id ? nil : fallback(artwork) }
        let source = artwork.imageSource
        let loaded: NSImage? = artwork.isThisMac ? Self.thisMac() : source.bundled
            ? Bundle.main.url(forResource: source.path, withExtension: "png").flatMap(NSImage.init(contentsOf:))
            : NSImage(contentsOfFile: source.path).flatMap(Self.cropped)
        guard let loaded else { missing.insert(artwork.id); return fallback(artwork) }
        images[artwork.id] = loaded
        return loaded
    }

    /// This Mac's model, e.g. "MacBook Pro (14-inch, 2023)", from its device type.
    static var thisMacType: UTType? {
        var size = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        var model = [CChar](repeating: 0, count: max(1, size))
        sysctlbyname("hw.model", &model, &size, nil, 0)
        return UTType(tag: String(cString: model), tagClass: UTTagClass(rawValue: "com.apple.device-model-code"), conformingTo: nil)
    }

    static var thisMacName: String? {
        guard let type = thisMacType else { return nil }
        // The family's name ("MacBook Pro"), from the most specific type that has one.
        return ([type] + type.supertypes.sorted { $0.identifier.count > $1.identifier.count })
            .lazy.compactMap(\.localizedDescription).first { !$0.isEmpty }
    }

    /// Finder's picture of this Mac, large and cropped to the visible pixels.
    static func thisMac() -> NSImage? {
        let icon = NSWorkspace.shared.icon(for: thisMacType ?? UTType("public.computer") ?? .item)
        let side: CGFloat = 1024
        let canvas = NSImage(size: NSSize(width: side, height: side))
        canvas.lockFocus()
        icon.draw(in: NSRect(x: 0, y: 0, width: side, height: side))
        canvas.unlockFocus()
        return cropped(canvas)
    }

    /// If a macOS update moves Apple's images, show the matching SF Symbol rather than nothing.
    private func fallback(_ artwork: StageArtwork) -> NSImage? {
        let symbol = switch artwork.kind {
        case .overEar: "airpodsmax"
        case .earbuds: artwork.id == "airpods" ? "airpods" : "airpodspro"
        case .sony: "headphones"
        case .mac: "laptopcomputer"
        }
        let config = NSImage.SymbolConfiguration(pointSize: 400, weight: .ultraLight)
            .applying(.init(paletteColors: [NSColor(white: 0.8, alpha: 1)]))
        return NSImage(systemSymbolName: symbol, accessibilityDescription: artwork.label)?.withSymbolConfiguration(config)
    }

    /// Trims the transparent margin around a picture.
    private static func cropped(_ image: NSImage) -> NSImage? {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let width = cg.width, height = cg.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        guard let context = CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
        var minX = width, minY = height, maxX = -1, maxY = -1
        for y in 0..<height {
            let row = y * width * 4
            for x in 0..<width where pixels[row + x * 4 + 3] > 8 {
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
            }
        }
        guard maxX > minX, maxY > minY,
              let crop = cg.cropping(to: CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)) else { return nil }
        return NSImage(cgImage: crop, size: NSSize(width: crop.width, height: crop.height))
    }
}
