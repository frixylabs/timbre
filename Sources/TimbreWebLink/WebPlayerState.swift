import Foundation

/// What a website in Safari is playing, as Timbre for Safari reads it from the site's
/// Media Session (the same details the site gives macOS for its own Now Playing).
///
/// Everything here comes from a web page (or anything else on the Mac that reaches the
/// port), so decoding bounds it: short texts, finite times within eleven days, and an
/// artwork address that is https or data only.
public struct WebPlayerState: Decodable, Equatable, Sendable {
    public var title: String
    public var artist: String
    public var album: String
    /// The artwork's address: https, or a data: URL for artwork the page made itself.
    public var artwork: String?
    /// Seconds; 0 when the site doesn't say (a live stream).
    public var duration: Double
    public var position: Double
    public var playing: Bool
    /// "YouTube Music", "Spotify"…
    public var site: String
    /// Safari's ID for the tab, so commands reach the right one.
    public var tab: Int

    /// Longer than any track or stream a site reports; keeps times printable as minutes.
    public static let maxSeconds: Double = 1_000_000
    /// A data: URL's share of a 2 MB message.
    public static let maxArtworkAddress = 2_000_000

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        func text(_ key: CodingKeys, limit: Int = 300) -> String {
            String(((try? values.decodeIfPresent(String.self, forKey: key)) ?? "").prefix(limit))
        }
        func seconds(_ key: CodingKeys) -> Double {
            let value = (try? values.decodeIfPresent(Double.self, forKey: key)) ?? 0
            return value.isFinite ? min(Self.maxSeconds, max(0, value)) : 0
        }
        title = text(.title)
        guard !title.isEmpty else { throw DecodingError.dataCorruptedError(forKey: .title, in: values, debugDescription: "No title") }
        artist = text(.artist)
        album = text(.album)
        artwork = (try? values.decodeIfPresent(String.self, forKey: .artwork)).flatMap { address in
            let scheme = address.prefix(8).lowercased()
            guard address.count <= Self.maxArtworkAddress, scheme.hasPrefix("https://") || scheme.hasPrefix("data:") else { return nil }
            return address
        }
        duration = seconds(.duration)
        position = seconds(.position)
        playing = (try? values.decodeIfPresent(Bool.self, forKey: .playing)) ?? false
        site = text(.site, limit: 60)
        tab = try values.decode(Int.self, forKey: .tab)
    }

    private enum CodingKeys: String, CodingKey { case title, artist, album, artwork, duration, position, playing, site, tab }
}
