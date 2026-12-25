import XCTest
#if canImport(UIKit) && canImport(AVFoundation)
import AVFoundation
import UIKit
@testable import VaultCore

/// A real two second .mov, written by AVAssetWriter, run through MediaProbe:
/// the capture date, the poster frame and the dimensions after the preferred
/// transform. This is the only path that turns a video into a vault item, and
/// nothing tested it before. It needs AVFoundation, so it runs on the runner
/// and not in the Linux harness.
final class VideoProbeTests: XCTestCase {

    private var directory: URL!

    override func setUpWithError() throws {
        directory = try Fixture.makeTemporaryDirectory()
    }

    override func tearDownWithError() throws {
        if let directory = directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    func testARealVideoKeepsItsDateAndGetsAPoster() throws {
        let url = directory.appendingPathComponent("clip.mov")
        let created = Date(timeIntervalSince1970: 1_700_000_000)
        try writeVideo(to: url, seconds: 2, created: created)

        let info = MediaProbe.videoInfo(from: url)
        XCTAssertEqual(info.pixelWidth, 1080, "the probe has to report what the person sees")
        XCTAssertEqual(info.pixelHeight, 1920)
        XCTAssertNotNil(info.poster, "a video with no poster shows as a blank tile")
        XCTAssertGreaterThan(info.poster?.count ?? 0, 0)
        // The length is measured here, once, so no screen has to open the film
        // again to print it under the tile.
        let seconds = try XCTUnwrap(info.duration, "the probe has to report how long the film runs")
        XCTAssertEqual(seconds, 2, accuracy: 0.5)

        // The date is checked against what the asset itself carries, not
        // against what this test hoped to write: if the writer stored the
        // metadata, the probe has to read the same value, and if the writer
        // stored none, the probe has to say so rather than invent one.
        let asset = AVURLAsset(url: url)
        if let stored = asset.creationDate?.dateValue {
            let read = try XCTUnwrap(info.creationDate, "the probe missed a date the asset carries")
            XCTAssertEqual(read.timeIntervalSince1970, stored.timeIntervalSince1970, accuracy: 1)
        } else {
            XCTAssertNil(info.creationDate, "the probe invented a date the asset does not carry")
        }
    }

    /// Portrait 1080x1920 frames stored as landscape with a 90 degree transform,
    /// which is how a phone records them: the probe has to report what the
    /// person sees, not the storage orientation.
    private func writeVideo(to url: URL, seconds: Int, created: Date) throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let dateItem = AVMutableMetadataItem()
        dateItem.keySpace = .common
        dateItem.key = AVMetadataKey.commonKeyCreationDate as NSString
        dateItem.value = ISO8601DateFormatter().string(from: created) as NSString
        writer.metadata = [dateItem]
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: 1920,
            AVVideoHeightKey: 1080
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.transform = CGAffineTransform(rotationAngle: .pi / 2)
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input,
                                                           sourcePixelBufferAttributes: [
                                                            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                                                            kCVPixelBufferWidthKey as String: 1920,
                                                            kCVPixelBufferHeightKey as String: 1080
                                                           ])
        writer.add(input)
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)

        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, 1920, 1080, kCVPixelFormatType_32BGRA, nil, &buffer)
        guard let pixelBuffer = buffer else {
            XCTFail("could not make a pixel buffer")
            return
        }
        for frame in 0..<(seconds * 30) {
            while !input.isReadyForMoreMediaData { usleep(2_000) }
            adaptor.append(pixelBuffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 30))
        }
        input.markAsFinished()
        let finished = expectation(description: "writer finished")
        writer.finishWriting { finished.fulfill() }
        wait(for: [finished], timeout: 30)

        try FileManager.default.setAttributes([.creationDate: created], ofItemAtPath: url.path)
    }
}
#endif
