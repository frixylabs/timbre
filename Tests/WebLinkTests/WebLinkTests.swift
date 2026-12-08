import CoreGraphics
import Foundation
import ImageIO
import Network
import Testing
@testable import TimbreWebLink

// MARK: - The wire

/// Runs `WebPlayerLink.receive` on a listener of its own (never Timbre's port 52731).
@MainActor
final class LinkServer {
    let listener: NWListener
    var results: [Data?] = []

    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        listener = try NWListener(using: parameters, on: .any)
        listener.newConnectionHandler = { [weak self] connection in
            connection.start(queue: .main)
            WebPlayerLink.receive(on: connection) { data in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.results.append(data) }; connection.cancel() }
            }
        }
        listener.start(queue: .main)
    }

    /// Sends `bytes`, then closes the sending side; returns what `receive` delivered.
    func deliver(_ bytes: Data) async throws -> Data?? {
        while listener.state != .ready || (listener.port?.rawValue ?? 0) == 0 { try await Task.sleep(for: .milliseconds(10)) }
        let before = results.count
        let client = NWConnection(host: "127.0.0.1", port: listener.port!, using: .tcp)
        client.start(queue: .main)
        client.send(content: bytes, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in })
        for _ in 0..<300 where results.count == before { try await Task.sleep(for: .milliseconds(10)) }
        client.cancel()
        return results.count > before ? .some(results[before]) : .none
    }
}

let junkMessages: [Data] = {
    let magic = Data("TMBW".utf8)
    var list: [Data] = []
    list.append(Data("GET / HTTP/1.1\r\nHost: 127.0.0.1\r\nOrigin: https://evil.example\r\n\r\n".utf8))
    list.append(Data("POST /x HTTP/1.1\r\nContent-Length: 4\r\n\r\nTMBW".utf8))
    list.append(Data("TMBX".utf8) + Data([0, 0, 0, 2]) + Data("{}".utf8))
    list.append(magic + Data([0xff, 0xff, 0xff, 0xff]))
    list.append(magic + Data([0x00, 0x20, 0x00, 0x01]))
    list.append(magic + Data([0x00, 0x00, 0x00, 0x10]) + Data("{}".utf8))
    list.append(Data("TMB".utf8))
    return list
}()

@Suite("Timbre for Safari link: the wire")
@MainActor
struct WebLinkWireTests {
    @Test("A framed message arrives whole")
    func valid() async throws {
        let server = try LinkServer()
        let json = Data(#"{"kind":"wait"}"#.utf8)
        #expect(try await server.deliver(WebPlayerLink.frame(json)) == .some(json))
        #expect(try await server.deliver(WebPlayerLink.frame(Data())) == .some(Data()))
    }

    @Test("HTTP, other magic, oversized and truncated messages are refused on their first bytes", arguments: junkMessages.indices)
    func junk(index: Int) async throws {
        let server = try LinkServer()
        #expect(try await server.deliver(junkMessages[index]) == .some(nil))
    }
}

// MARK: - What a page reports

@Suite("Timbre for Safari link: what a page reports")
struct WebPlayerStateTests {
    func decode(_ json: String) -> WebPlayerState? { try? JSONDecoder().decode(WebPlayerState.self, from: Data(json.utf8)) }

    @Test("Times are finite, not negative, and small enough to print as minutes")
    func times() throws {
        let huge = try #require(decode(#"{"title":"T","duration":1e300,"position":1e300,"tab":1}"#))
        #expect(huge.duration == WebPlayerState.maxSeconds && huge.position == WebPlayerState.maxSeconds)
        let negative = try #require(decode(#"{"title":"T","duration":-5,"position":-1e308,"tab":1}"#))
        #expect(negative.duration == 0 && negative.position == 0)
        let wrongTypes = try #require(decode(#"{"title":"T","duration":"long","position":[1],"tab":1}"#))
        #expect(wrongTypes.duration == 0 && wrongTypes.position == 0)
        #expect(decode(#"{"title":"T","duration":NaN,"tab":1}"#) == nil) // not JSON
        // Whatever arrives, a time Int() can hold.
        #expect(Double(Int(huge.duration.rounded())) == WebPlayerState.maxSeconds)
    }

    @Test("Texts are cut to size; a report needs a title and a tab")
    func texts() throws {
        let long = String(repeating: "x", count: 100_000)
        let state = try #require(decode(#"{"title":"\#(long)","artist":"\#(long)","album":"\#(long)","site":"\#(long)","tab":3}"#))
        #expect(state.title.count == 300 && state.artist.count == 300 && state.album.count == 300 && state.site.count == 60)
        #expect(decode(#"{"title":"","tab":1}"#) == nil)
        #expect(decode(#"{"title":"T"}"#) == nil)
        #expect(decode(#"{"title":"T","tab":1e30}"#) == nil)
    }

    @Test("Artwork is an https or data: address, nothing else", arguments: [
        ("https://i.ytimg.com/vi/x/hq.jpg", true), ("HTTPS://example.com/a.png", true), ("data:image/png;base64,AAAA", true),
        ("http://example.com/a.png", false), ("file:///etc/passwd", false), ("blob:https://music.youtube.com/x", false),
        ("javascript:alert(1)", false), ("ftp://x/y", false), ("/relative.png", false), ("smb://nas/share", false),
    ])
    func artwork(address: String, kept: Bool) throws {
        let state = try #require(decode(#"{"title":"T","tab":1,"artwork":"\#(address)"}"#))
        #expect((state.artwork != nil) == kept)
    }
}

// MARK: - Artwork

/// A PNG of `width`×`height` drawn here.
func png(width: Int, height: Int, type: String = "public.png") -> Data {
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.6, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let data = NSMutableData()
    let destination = CGImageDestinationCreateWithData(data, type as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, context.makeImage()!, nil)
    CGImageDestinationFinalize(destination)
    return data as Data
}

/// A real decompression bomb: a grey PNG of `side`×`side` zeros, a few hundred KB on disk.
func bombPNG(side: Int) -> Data {
    let raw = (side + 1) * side // a filter byte, then the row
    let deflated = try! (Data(count: raw) as NSData).compressed(using: .zlib) as Data
    // zlib framing around the raw DEFLATE stream; Adler-32 of n zeros is (n mod 65521) << 16 | 1.
    var zlib = Data([0x78, 0x9c]) + deflated
    withUnsafeBytes(of: (UInt32(raw % 65521) << 16 | 1).bigEndian) { zlib.append(contentsOf: $0) }
    func chunk(_ type: String, _ body: Data) -> Data {
        var out = withUnsafeBytes(of: UInt32(body.count).bigEndian) { Data($0) }
        let typed = Data(type.utf8) + body
        out += typed
        withUnsafeBytes(of: crc32(typed).bigEndian) { out.append(contentsOf: $0) }
        return out
    }
    var header = Data()
    withUnsafeBytes(of: UInt32(side).bigEndian) { header.append(contentsOf: $0) }
    withUnsafeBytes(of: UInt32(side).bigEndian) { header.append(contentsOf: $0) }
    header += Data([8, 0, 0, 0, 0]) // 8-bit grey
    return Data([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]) + chunk("IHDR", header) + chunk("IDAT", zlib) + chunk("IEND", Data())
}

func crc32(_ data: Data) -> UInt32 {
    var crc: UInt32 = 0xffff_ffff
    for byte in data {
        crc ^= UInt32(byte)
        for _ in 0..<8 { crc = crc & 1 == 1 ? (crc >> 1) ^ 0xedb8_8320 : crc >> 1 }
    }
    return ~crc
}

@Suite("Timbre for Safari link: artwork")
struct WebArtworkTests {
    @Test("Album art decodes, scaled to the size asked")
    func ordinary() throws {
        let image = try #require(WebArtwork.image(from: png(width: 3000, height: 3000)))
        #expect(max(image.width, image.height) == 600)
        let small = try #require(WebArtwork.image(from: png(width: 64, height: 64)))
        #expect(small.width == 64)
    }

    @Test("A picture that claims to be enormous is refused before it's decoded")
    func bomb() throws {
        let bomb = bombPNG(side: 5_000) // 25 MB of pixels in about 25 KB
        #expect(bomb.count < 100_000)
        // ImageIO reads the claimed size from the header (it's refused for its size, not as a broken file)…
        let source = try #require(CGImageSourceCreateWithData(bomb as CFData, nil))
        let properties = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        #expect(properties[kCGImagePropertyPixelWidth] as? Int == 5_000)
        #expect(WebArtwork.image(from: bomb) == nil)
        // …while the same kind of picture within the limit decodes.
        #expect(WebArtwork.image(from: bombPNG(side: 1_000)) != nil)
    }

    @Test("Formats album art doesn't come in are refused", arguments: ["public.tiff", "com.microsoft.bmp", "com.adobe.pdf"])
    func formats(type: String) {
        #expect(WebArtwork.image(from: png(width: 32, height: 32, type: type)) == nil)
    }

    @Test("Junk isn't a picture")
    func junk() {
        #expect(WebArtwork.image(from: Data()) == nil)
        #expect(WebArtwork.image(from: Data(repeating: 0x89, count: 4_096)) == nil)
        #expect(WebArtwork.image(from: Data(count: WebArtwork.maxBytes + 1)) == nil)
    }

    @Test("data: addresses decode up to the size limit")
    func dataURL() throws {
        let picture = png(width: 8, height: 8)
        let decoded = try #require(WebArtwork.decodeDataURL("data:image/png;base64," + picture.base64EncodedString()))
        #expect(decoded == picture)
        #expect(WebArtwork.decodeDataURL("https://x/y.png") == nil)
        #expect(WebArtwork.decodeDataURL("data:image/png;base64," + Data(count: WebArtwork.maxBytes + 3).base64EncodedString()) == nil)
    }
}

// MARK: - Downloads, against a stub server

/// Answers every request with what the test set for its path.
final class StubServer: URLProtocol, @unchecked Sendable {
    struct Reply: Sendable { var status = 200; var mime = "image/png"; var body: Data; var declaresLength = true }
    nonisolated(unsafe) static var replies: [String: Reply] = [:]
    nonisolated(unsafe) static var bytesSent: [String: Int] = [:]
    static let lock = NSLock()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let path = request.url?.path ?? ""
        guard let reply = Self.lock.withLock({ Self.replies[path] }) else { return client!.urlProtocol(self, didFailWithError: URLError(.badURL)) }
        var headers = ["Content-Type": reply.mime]
        if reply.declaresLength { headers["Content-Length"] = String(reply.body.count) }
        let response = HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client!.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        var offset = 0
        while offset < reply.body.count {
            let end = min(reply.body.count, offset + 256 << 10)
            client!.urlProtocol(self, didLoad: reply.body.subdata(in: offset..<end))
            Self.lock.withLock { Self.bytesSent[path, default: 0] = end }
            offset = end
        }
        client!.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}

    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubServer.self]
        return URLSession(configuration: configuration)
    }()
}

@Suite("Timbre for Safari link: artwork downloads", .serialized)
struct WebArtworkFetchTests {
    func fetch(_ path: String, _ reply: StubServer.Reply, scheme: String = "https") async -> Data? {
        StubServer.lock.withLock { StubServer.replies[path] = reply }
        return await WebArtwork.fetch(URL(string: "\(scheme)://art.example\(path)")!, session: StubServer.session)
    }

    @Test("An ordinary image downloads")
    func ordinary() async {
        let body = png(width: 16, height: 16)
        #expect(await fetch("/ok.png", .init(body: body)) == body)
    }

    @Test("More than 5 MB is refused, whether or not the server says so up front")
    func tooBig() async {
        let big = Data(count: 6_000_000)
        #expect(await fetch("/declared.png", .init(body: big)) == nil)
        #expect(await fetch("/undeclared.png", .init(body: big, declaresLength: false)) == nil)
    }

    @Test("Not an image, not a success, or not HTTPS: nothing")
    func refused() async {
        #expect(await fetch("/page.html", .init(mime: "text/html", body: Data("<html>".utf8))) == nil)
        #expect(await fetch("/missing.png", .init(status: 404, body: png(width: 4, height: 4))) == nil)
        #expect(await fetch("/plain.png", .init(body: png(width: 4, height: 4)), scheme: "http") == nil)
    }
}
