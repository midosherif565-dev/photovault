import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import AVFoundation

/// Reads what the vault needs to know about a file without loading it whole:
/// the size of a picture, the date the camera wrote into it, a small preview,
/// and for a video its real capture date and a poster frame.
public enum MediaProbe {

    public struct ImageInfo: Equatable {
        public var width: Int
        public var height: Int

        public init(width: Int, height: Int) {
            self.width = width
            self.height = height
        }
    }

    public struct VideoInfo: Equatable {
        public var creationDate: Date?
        public var poster: Data?
        public var pixelWidth: Int
        public var pixelHeight: Int
        /// Seconds. Read here, once, so no screen ever has to open the film
        /// again to print its length.
        public var duration: Double?

        public init(creationDate: Date?, poster: Data?, pixelWidth: Int, pixelHeight: Int,
                    duration: Double? = nil) {
            self.creationDate = creationDate
            self.poster = poster
            self.pixelWidth = pixelWidth
            self.pixelHeight = pixelHeight
            self.duration = duration
        }
    }

    /// Built once. A formatter per photo showed up in the profiler.
    private static let exifDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        return formatter
    }()

    // MARK: - Pictures

    public static func imageInfo(from data: Data) -> ImageInfo? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return imageInfo(from: source)
    }

    public static func imageInfo(fromURL url: URL) -> ImageInfo? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return imageInfo(from: source)
    }

    private static func imageInfo(from source: CGImageSource) -> ImageInfo? {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
            return nil
        }
        let width = (properties[kCGImagePropertyPixelWidth] as? Int) ?? 0
        let height = (properties[kCGImagePropertyPixelHeight] as? Int) ?? 0
        guard width > 0, height > 0 else { return nil }
        return ImageInfo(width: width, height: height)
    }

    public static func creationDate(from data: Data) -> Date? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return creationDate(from: source)
    }

    public static func creationDate(fromURL url: URL) -> Date? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return creationDate(from: source)
    }

    private static func creationDate(from source: CGImageSource) -> Date? {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any],
              let text = exif[kCGImagePropertyExifDateTimeOriginal] as? String else {
            return nil
        }
        return exifDateFormatter.date(from: text)
    }

    /// The grid cell is 290 pt at 3x, so 320 px covers it with margin and the
    /// record stays around 12 KB. Quality 0.55 is the point where a 4 column
    /// grid stops showing artefacts.
    public static let thumbnailMaxPixel = 320
    public static let thumbnailQuality: CGFloat = 0.55
    /// A film poster is the same record, so it is made at the same size.
    public static let posterMaxPixel = 320

    public static func thumbnailJPEG(from data: Data,
                                     maxPixelSize: Int = MediaProbe.thumbnailMaxPixel,
                                     quality: CGFloat = MediaProbe.thumbnailQuality) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return thumbnailJPEG(from: source, maxPixelSize: maxPixelSize, quality: quality)
    }

    public static func thumbnailJPEG(fromURL url: URL,
                                     maxPixelSize: Int = MediaProbe.thumbnailMaxPixel,
                                     quality: CGFloat = MediaProbe.thumbnailQuality) -> Data? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return thumbnailJPEG(from: source, maxPixelSize: maxPixelSize, quality: quality)
    }

    private static func thumbnailJPEG(from source: CGImageSource, maxPixelSize: Int, quality: CGFloat) -> Data? {
        guard let image = thumbnailImage(from: source, maxPixelSize: maxPixelSize) else { return nil }
        return jpeg(from: image, quality: quality)
    }

    /// Camera HEICs already carry a thumbnail, and using it skips the full
    /// 12 MP decode at import. ImageIO will not upscale it, so a thumbnail that
    /// comes back too small is thrown away and the real downscale runs instead.
    static func thumbnailImage(from source: CGImageSource, maxPixelSize: Int) -> CGImage? {
        let base: [CFString: Any] = [
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceShouldCacheImmediately: true
        ]
        var options = base
        options[kCGImageSourceCreateThumbnailFromImageIfAbsent] = true
        if let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
           image.width >= maxPixelSize * 9 / 10 {
            return image
        }
        options.removeValue(forKey: kCGImageSourceCreateThumbnailFromImageIfAbsent)
        options[kCGImageSourceCreateThumbnailFromImageAlways] = true
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// Decodes at the size it will be shown, so a grid of tiles never expands a
    /// full size photo into memory.
    public static func downsampledImage(_ data: Data, maxPixelSize: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return downsampledImage(from: source, maxPixelSize: maxPixelSize)
    }

    private static func downsampledImage(from source: CGImageSource, maxPixelSize: Int) -> CGImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceShouldCacheImmediately: true
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    public static func jpeg(from image: CGImage, quality: CGFloat = 0.8) -> Data? {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output as CFMutableData,
                                                                UTType.jpeg.identifier as CFString,
                                                                1,
                                                                nil) else {
            return nil
        }
        let properties: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }

    // MARK: - Videos

    /// A video's real capture date and a poster frame, so the grid shows when
    /// it was filmed instead of when it was imported, and is not blank.
    public static func videoInfo(from url: URL, posterMaxPixelSize: Int = MediaProbe.posterMaxPixel) -> VideoInfo {
        let asset = AVURLAsset(url: url)
        var creationDate: Date?
        var width = 0
        var height = 0

        creationDate = asset.creationDate?.dateValue
        if let track = asset.tracks(withMediaType: .video).first {
            let size = track.naturalSize.applying(track.preferredTransform)
            width = Int(abs(size.width).rounded())
            height = Int(abs(size.height).rounded())
        }

        var poster: Data?
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: posterMaxPixelSize, height: posterMaxPixelSize)
        // Any nearby keyframe will do: this runs once per import and only has
        // to be the film's own opening image, not a frame-exact one.
        generator.requestedTimeToleranceBefore = .positiveInfinity
        generator.requestedTimeToleranceAfter = .positiveInfinity
        let moment = CMTime(value: 1, timescale: 10)
        if let image = try? generator.copyCGImage(at: moment, actualTime: nil) {
            poster = jpeg(from: image)
        }

        var seconds: Double?
        if let loaded = try? asset.load(.duration) {
            let value = loaded.seconds
            if value.isFinite, value > 0 { seconds = value }
        }
        return VideoInfo(creationDate: creationDate,
                         poster: poster,
                         pixelWidth: width,
                         pixelHeight: height,
                         duration: seconds)
    }
}
