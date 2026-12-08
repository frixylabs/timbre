import CoreGraphics
import Foundation
import ImageIO

/// Artwork from places Timbre doesn't control (a website, a player's image host): fetched
/// with a hard size limit and decoded without trusting what the file says about itself.
public enum WebArtwork {
    /// Bytes downloaded at most.
    public static let maxBytes = 5_000_000
    /// Pictures larger than this a side aren't album art; they're refused before decoding.
    public static let maxSide = 4_096
    /// Album-art formats; anything else (and ImageIO's rarer decoders) is refused.
    static let allowedTypes: Set<String> = ["public.jpeg", "public.png", "org.webmproject.webp", "public.heic", "com.compuserve.gif"]

    /// No cookies, no cache, no credentials, and a time limit on the whole download.
    public static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 20
        return URLSession(configuration: configuration)
    }()

    /// Downloads an image over HTTPS, giving up as soon as it's clearly not one or passes
    /// `maxBytes` (instead of downloading everything first and checking afterwards).
    public static func fetch(_ url: URL, session: URLSession = session) async -> Data? {
        guard url.scheme?.lowercased() == "https" else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.httpShouldHandleCookies = false
        guard let (bytes, response) = try? await session.bytes(for: request) else { return nil }
        guard (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? false,
              (response.mimeType ?? "").hasPrefix("image/"), response.expectedContentLength <= Int64(maxBytes) else {
            bytes.task.cancel()
            return nil
        }
        var data = Data()
        data.reserveCapacity(Int(max(0, response.expectedContentLength)))
        do {
            for try await byte in bytes {
                data.append(byte)
                if data.count > maxBytes { bytes.task.cancel(); return nil }
            }
        } catch {
            return nil
        }
        return data
    }

    /// The bytes of a `data:` URL of at most `maxBytes`.
    public static func decodeDataURL(_ address: String) -> Data? {
        guard address.count <= maxBytes * 2, address.lowercased().hasPrefix("data:"), let url = URL(string: address) else { return nil }
        guard let data = try? Data(contentsOf: url), data.count <= maxBytes else { return nil }
        return data
    }

    /// A picture of at most `side` pixels a side, or nil for anything that isn't a
    /// reasonably sized JPEG, PNG, WebP, HEIC or GIF. The header is read first, so a small
    /// file that claims to be enormous (a decompression bomb) is never decoded.
    public static func image(from data: Data, side: Int = 600) -> CGImage? {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard data.count <= maxBytes, let source = CGImageSourceCreateWithData(data as CFData, options),
              let type = CGImageSourceGetType(source) as String?, allowedTypes.contains(type),
              CGImageSourceGetCount(source) >= 1,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, options) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width <= maxSide, height <= maxSide else { return nil }
        let thumbnail = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                         kCGImageSourceThumbnailMaxPixelSize: side, kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        return CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnail)
    }
}
