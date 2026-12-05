import CoreGraphics
import Foundation
import XCTest
@testable import ScrollProbeCore

final class LiveScrollingCaptureTests: XCTestCase {
    private let width = 164
    private let viewport = 180

    func testSlowAndFastScrollAddOnlyNewRowsAcrossRepeatedRuns() throws {
        for seed in 1...5 {
            let document = try makeDocument(seed: UInt64(seed))
            let stitcher = LiveScrollingCaptureStitcher()
            let offsets = [0, 1, 9, 22, 36, 164, 305, 332, 298, 149, 83, 218, 332, 354]
            var frontier = 0
            for (index, y) in offsets.enumerated() {
                let update = stitcher.consume(try crop(document, y: y, height: viewport))
                if index == 0 {
                    assertStrip(update, edge: .initial, height: viewport)
                } else if y > frontier {
                    assertStrip(update, edge: .bottom, height: y - frontier)
                    frontier = y
                } else if case .tracked = update {
                    // No preview update while revisiting already accepted rows.
                } else {
                    XCTFail("Revisiting offset \(y) unexpectedly modified the preview.")
                }
            }
            try assertOutput(stitcher, equals: crop(document, y: 0, height: viewport + frontier))
        }
    }

    func testLostOverlapCannotExportAndRollingBackRecovers() throws {
        for seed in 6...10 {
            let document = try makeDocument(seed: UInt64(seed))
            let stitcher = LiveScrollingCaptureStitcher()
            for (y, edge, count) in [(0, ScrollingCaptureEdge.initial, viewport), (65, .bottom, 65)] {
                assertStrip(
                    stitcher.consume(try crop(document, y: y, height: viewport)), edge: edge, height: count
                )
            }
            for y in [390, 435] {
                guard case .unaligned = stitcher.consume(try crop(document, y: y, height: viewport)) else {
                    XCTFail("A non-overlapping frame was accepted."); return
                }
                XCTAssertNil(stitcher.finish())
            }
            guard case .tracked = stitcher.consume(try crop(document, y: 46, height: viewport)) else {
                XCTFail("The session did not recover when scrolling back."); return
            }
            assertStrip(stitcher.consume(try crop(document, y: 106, height: viewport)), edge: .bottom, height: 41)
            try assertOutput(stitcher, equals: crop(document, y: 0, height: viewport + 106))
        }
    }

    func testUpwardsScrollPrependsOnlyNewRows() throws {
        let document = try makeDocument(seed: 11)
        let stitcher = LiveScrollingCaptureStitcher()
        assertStrip(stitcher.consume(try crop(document, y: 319, height: viewport)), edge: .initial, height: viewport)
        XCTAssertNil(stitcher.finish(), "A single viewport is not a long screenshot.")
        assertStrip(stitcher.consume(try crop(document, y: 188, height: viewport)), edge: .top, height: 131)
        guard case .tracked = stitcher.consume(try crop(document, y: 251, height: viewport)) else {
            XCTFail("Revisiting rows changed the preview."); return
        }
        assertStrip(stitcher.consume(try crop(document, y: 120, height: viewport)), edge: .top, height: 68)
        try assertOutput(stitcher, equals: crop(document, y: 120, height: viewport + 199))
    }

    private func makeDocument(seed: UInt64) throws -> CGImage {
        var state = seed
        let height = 840
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width where x > 19 && x < 140 && y % 17 < 12 {
                state = state &* 6364136223846793005 &+ 1
                let i = (y * width + x) * 4
                bytes[i] = UInt8(truncatingIfNeeded: state >> 32)
                bytes[i + 1] = UInt8(truncatingIfNeeded: state >> 40)
                bytes[i + 2] = UInt8(truncatingIfNeeded: state >> 56)
            }
        }
        let provider = try XCTUnwrap(CGDataProvider(data: Data(bytes) as CFData))
        return try XCTUnwrap(CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        ))
    }

    private func crop(_ document: CGImage, y: Int, height: Int) throws -> CGImage {
        try XCTUnwrap(document.cropping(to: CGRect(x: 0, y: y, width: width, height: height)))
    }

    private func assertStrip(
        _ update: LiveScrollingCaptureStitcher.Update, edge: ScrollingCaptureEdge, height: Int,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        guard case .strip(let image, let actualEdge) = update else {
            XCTFail("Expected a new strip of \(height) rows.", file: file, line: line); return
        }
        XCTAssertEqual(actualEdge, edge, file: file, line: line)
        XCTAssertEqual(image.width, width, file: file, line: line)
        XCTAssertEqual(image.height, height, file: file, line: line)
    }

    private func assertOutput(_ stitcher: LiveScrollingCaptureStitcher, equals expected: CGImage) throws {
        let image = try XCTUnwrap(stitcher.finish())
        XCTAssertEqual(image.height, expected.height)
        XCTAssertEqual(image.width, expected.width)
        func pixels(_ image: CGImage) throws -> Data {
            let context = try XCTUnwrap(CGContext(
                data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            ))
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return Data(bytes: try XCTUnwrap(context.data), count: image.width * image.height * 4)
        }
        XCTAssertTrue(try pixels(image) == pixels(expected), "At least one pixel was duplicated, lost or displaced.")
    }
}
