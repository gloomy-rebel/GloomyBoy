import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Box art, cached on disk by ROM SHA-1 and downloaded from libretro-thumbnails, a free
/// collection of game covers on GitHub. Cached covers are never removed, so a game added again
/// gets its cover without a download.
public final class CoverStore: @unchecked Sendable {
    /// Where the Game Boy Advance covers are; the other consoles have repositories of their own.
    public static let baseURL = baseURL(for: .gba)

    static func baseURL(for platform: GamePlatform) -> URL {
        URL(string: "https://raw.githubusercontent.com/libretro-thumbnails/\(platform.thumbnailRepository)/master/Named_Boxarts/")!
    }
    static let maxDownloadSize = 10 << 20
    static let maxPixels = 4096

    public let directory: URL
    private let session: URLSession

    public init(directory: URL, session: URLSession = .shared) {
        self.directory = directory
        self.session = session
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    /// Where the cover for the ROM with this SHA-1 is kept.
    public func url(for sha1: String) -> URL {
        directory.appendingPathComponent(sha1.uppercased() + ".png")
    }

    /// The cached cover, if there is one.
    public func cachedCover(for sha1: String) -> URL? {
        let url = url(for: sha1)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// The download address of the cover for a No-Intro name.
    public static func remoteURL(for noIntroName: String, platform: GamePlatform = .gba) -> URL {
        baseURL(for: platform).appendingPathComponent(GameDatabase.thumbnailName(noIntroName) + ".png")
    }

    /// Returns the cached cover, or downloads it, checks that it is an image and caches it.
    @discardableResult
    public func cover(for sha1: String, noIntroName: String, platform: GamePlatform = .gba) async throws -> URL {
        if let cached = cachedCover(for: sha1) { return cached }
        // Game Boy covers are often filed with a compatibility tag the database name lacks.
        var names = [noIntroName]
        if platform != .gba {
            names += [noIntroName + " (GB Compatible)", noIntroName + " (SGB Enhanced) (GB Compatible)"]
        }
        var data: Data?
        var failure: Error = GameDatabaseError.download("no cover")
        for name in names {
            do {
                data = try await GameDatabase.fetch(Self.remoteURL(for: name, platform: platform), maxSize: Self.maxDownloadSize, session: session)
                break
            } catch { failure = error }
        }
        guard let data else { throw failure }
        guard let png = Self.validatedPNG(data) else { throw GameDatabaseError.download("the cover is not a readable image") }
        let url = url(for: sha1)
        try png.write(to: url, options: .atomic)
        return url
    }

    /// Decodes downloaded image data and re-encodes it as PNG, so only a picture that decodes
    /// is ever stored. Returns nil for anything else.
    public static func validatedPNG(_ data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              (1...maxPixels).contains(width), (1...maxPixels).contains(height),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? output as Data : nil
    }
}
