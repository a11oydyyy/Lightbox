import AppKit
import Darwin
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import LightboxNative

// Large TIFF and PSD files: how long the first thumbnail and the preview take,
// and how much memory they need. Fixtures are generated here, never committed.
//
//   LIGHTBOX_BENCH_LARGE=1 swift test --no-parallel --filter largeImageDecodeBenchmark
//
// prints one line per file and tier. The normal run checks one large TIFF
// against `PerformanceBudget` (see PerformanceBudget.swift).

enum LargeImageFixtures {
    struct TIFFSpec: CustomStringConvertible {
        var width: Int
        var height: Int
        var sixteenBit: Bool
        var lzw: Bool
        var embedThumbnail: Bool
        var fileName: String {
            "\(width)x\(height)-\(sixteenBit ? "16" : "8")bit-\(lzw ? "lzw" : "raw")\(embedThumbnail ? "-thumb" : "").tif"
        }
        var description: String { fileName }
    }

    /// A gradient with sensor-like noise on top, built in place: a drawn scene compresses far
    /// better than a photo, which would flatter LZW decoding.
    private static func drawScene(width: Int, height: Int, sixteenBit: Bool) -> (image: CGImage, buffer: UnsafeMutableRawPointer)? {
        let bytesPerPixel = sixteenBit ? 8 : 4
        let bytesPerRow = width * bytesPerPixel
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: bytesPerRow * height, alignment: 16)
        var noise = [UInt8](repeating: 0, count: 1 << 16)
        var state: UInt64 = 0x9E3779B97F4A7C15
        for index in noise.indices {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            noise[index] = UInt8(truncatingIfNeeded: state >> 59) // 0...31
        }
        for y in 0..<height {
            let row = buffer.advanced(by: y * bytesPerRow)
            let offset = (y &* 7919) & 0xFFFF
            if sixteenBit {
                let pixels = row.bindMemory(to: UInt16.self, capacity: width * 4)
                for x in 0..<width {
                    let n = Int(noise[(offset &+ x) & 0xFFFF])
                    let base = (x * 40000 / width) + (y * 20000 / height)
                    pixels[x * 4] = UInt16(min(65535, base + n * 40))
                    pixels[x * 4 + 1] = UInt16(min(65535, 65535 - base / 2 + n * 30))
                    pixels[x * 4 + 2] = UInt16(min(65535, base / 3 + n * 50))
                    pixels[x * 4 + 3] = 65535
                }
            } else {
                let pixels = row.bindMemory(to: UInt8.self, capacity: width * 4)
                for x in 0..<width {
                    let n = Int(noise[(offset &+ x) & 0xFFFF])
                    let base = (x * 160 / width) + (y * 80 / height)
                    pixels[x * 4] = UInt8(min(255, base + n))
                    pixels[x * 4 + 1] = UInt8(min(255, 255 - base / 2 + n / 2))
                    pixels[x * 4 + 2] = UInt8(min(255, base / 3 + n))
                    pixels[x * 4 + 3] = 255
                }
            }
        }
        guard let context = CGContext(
            data: buffer, width: width, height: height, bitsPerComponent: sixteenBit ? 16 : 8, bytesPerRow: bytesPerRow,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | (sixteenBit ? CGBitmapInfo.byteOrder16Little.rawValue : 0)
        ), let image = context.makeImage() else { buffer.deallocate(); return nil }
        return (image, buffer)
    }

    @discardableResult
    static func writeTIFF(_ spec: TIFFSpec, in folder: URL) throws -> URL {
        let url = folder.appendingPathComponent(spec.fileName)
        if FileManager.default.fileExists(atPath: url.path) { return url }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        guard let scene = drawScene(width: spec.width, height: spec.height, sixteenBit: spec.sixteenBit) else {
            throw CocoaError(.fileWriteUnknown)
        }
        defer { scene.buffer.deallocate() }
        let image = scene.image
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.tiff.identifier as CFString, 1, nil)
        else { throw CocoaError(.fileWriteUnknown) }
        var options: [CFString: Any] = [
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFCompression: spec.lzw ? 5 : 1] as CFDictionary
        ]
        if spec.embedThumbnail { options[kCGImageDestinationEmbedThumbnail] = true }
        CGImageDestinationAddImage(destination, image, options as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
        return url
    }

    /// A flat 8-bit RGB Photoshop file (uncompressed composite), with the JPEG
    /// thumbnail resource Photoshop writes when `thumbnail` is set. ImageIO cannot write PSD.
    @discardableResult
    static func writePSD(width: Int, height: Int, thumbnail: Bool, in folder: URL) throws -> URL {
        let url = folder.appendingPathComponent("\(width)x\(height)\(thumbnail ? "-thumb" : "").psd")
        if FileManager.default.fileExists(atPath: url.path) { return url }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        func be32(_ value: Int) -> [UInt8] { [UInt8((value >> 24) & 255), UInt8((value >> 16) & 255), UInt8((value >> 8) & 255), UInt8(value & 255)] }
        func be16(_ value: Int) -> [UInt8] { [UInt8((value >> 8) & 255), UInt8(value & 255)] }
        var header = Data("8BPS".utf8)
        header.append(contentsOf: be16(1) + [0, 0, 0, 0, 0, 0] + be16(3) + be32(height) + be32(width) + be16(8) + be16(3))
        header.append(contentsOf: be32(0)) // colour mode data
        var resources = Data()
        if thumbnail {
            let thumbWidth = 160, thumbHeight = max(1, 160 * height / width)
            let jpeg = ExternalWriteFixtures.jpeg(color: .init(r: 200, g: 120, b: 40), noiseSeed: 1,
                                                  size: CGSize(width: thumbWidth, height: thumbHeight))
            var body = Data(be32(1) + be32(thumbWidth) + be32(thumbHeight) + be32((thumbWidth * 3 + 3) & ~3)
                            + be32(thumbWidth * thumbHeight * 3) + be32(jpeg.count) + be16(24) + be16(1))
            body.append(jpeg)
            resources.append(Data("8BIM".utf8))
            resources.append(contentsOf: be16(1036) + [0, 0] + be32(body.count))
            resources.append(body)
            if body.count % 2 == 1 { resources.append(0) }
        }
        header.append(contentsOf: be32(resources.count))
        header.append(resources)
        header.append(contentsOf: be32(0)) // layer and mask information
        header.append(contentsOf: be16(0)) // raw composite
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.write(contentsOf: header)
        var row = [UInt8](repeating: 0, count: width)
        for channel in 0..<3 {
            for y in stride(from: 0, to: height, by: 1) {
                if y % 64 == 0 {
                    for x in 0..<width { row[x] = UInt8(truncatingIfNeeded: (x * (3 + channel) / 40) + y / (2 + channel)) }
                }
                try handle.write(contentsOf: row)
            }
        }
        return url
    }
}

/// The process's physical footprint, polled while work runs, for a rough peak.
final class FootprintSampler: @unchecked Sendable {
    private let lock = NSLock()
    private var running = true
    private var peak: UInt64 = 0
    private let baseline: UInt64
    private var thread: Thread?

    static func footprint() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? info.phys_footprint : 0
    }

    init() {
        baseline = Self.footprint()
        peak = baseline
        let thread = Thread { [self] in
            while lock.withLock({ running }) {
                let now = Self.footprint()
                lock.withLock { peak = max(peak, now) }
                usleep(2_000)
            }
        }
        thread.qualityOfService = .userInitiated
        self.thread = thread
        thread.start()
    }

    /// Peak growth over the footprint at start, in megabytes.
    func finish() -> Double {
        lock.withLock { running = false }
        return Double(lock.withLock { peak } &- baseline) / 1_048_576
    }
}

struct DecodeTiming {
    var milliseconds: Double
    var peakMB: Double
    var pixels: CGSize?
}

func measureDecode(_ body: () -> CGSize?) -> DecodeTiming {
    let sampler = FootprintSampler()
    let start = ContinuousClock.now
    let size = autoreleasepool { body() }
    let elapsed = start.duration(to: .now)
    let peak = sampler.finish()
    return DecodeTiming(
        milliseconds: Double(elapsed.components.seconds) * 1000 + Double(elapsed.components.attoseconds) / 1e15,
        peakMB: peak, pixels: size
    )
}

private let largeBenchEnabled = ProcessInfo.processInfo.environment["LIGHTBOX_BENCH_LARGE"] != nil

@Test(.enabled(if: largeBenchEnabled), .timeLimit(.minutes(20)))
func largeImageDecodeBenchmark() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("LightboxLargeBench")
    defer { if ProcessInfo.processInfo.environment["LIGHTBOX_BENCH_KEEP"] == nil { try? FileManager.default.removeItem(at: folder) } }
    var urls: [URL] = []
    for sixteen in [false, true] {
        for lzw in [false, true] {
            for thumb in [false, true] {
                let spec = LargeImageFixtures.TIFFSpec(width: sixteen ? 6000 : 8000, height: sixteen ? 4000 : 6000,
                                                       sixteenBit: sixteen, lzw: lzw, embedThumbnail: thumb)
                urls.append(try LargeImageFixtures.writeTIFF(spec, in: folder))
            }
        }
    }
    urls.append(try LargeImageFixtures.writePSD(width: 6000, height: 4000, thumbnail: false, in: folder))
    urls.append(try LargeImageFixtures.writePSD(width: 6000, height: 4000, thumbnail: true, in: folder))
    let tiers: [ImageCacheQuality] = [.thumbnailEmbedded, .thumbnailFast, .thumbnailBalanced, .thumbnail, .preview, .comparison]
    for url in urls {
        let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        for tier in tiers {
            let timing = measureDecode {
                ImageCache.downsampledImage(for: url, quality: tier).map { CGSize(width: $0.size.width, height: $0.size.height) }
            }
            let size = timing.pixels.map { "\(Int($0.width))x\(Int($0.height))" } ?? "nil"
            print("LARGE_DECODE file=\(url.lastPathComponent) fileMB=\(bytes / 1_048_576) tier=\(tier.rawValue) ms=\(String(format: "%.0f", timing.milliseconds)) peakMB=\(String(format: "%.0f", timing.peakMB)) out=\(size)")
        }
        let full = measureDecode { PreviewLoupeView.decodeFullResolution(url).map { CGSize(width: $0.width, height: $0.height) } }
        print("LARGE_DECODE file=\(url.lastPathComponent) fileMB=\(bytes / 1_048_576) tier=fullResolution ms=\(String(format: "%.0f", full.milliseconds)) peakMB=\(String(format: "%.0f", full.peakMB)) out=\(full.pixels.map { "\(Int($0.width))x\(Int($0.height))" } ?? "nil")")
    }
}

private final class DecodeLog: @unchecked Sendable {
    private let lock = NSLock()
    private var qualities: [ImageCacheQuality] = []
    func record(_ quality: ImageCacheQuality) { lock.withLock { qualities.append(quality) } }
    var all: [ImageCacheQuality] { lock.withLock { qualities } }
}

// A big LZW TIFF has no embedded preview and costs a full decode at any size. The first
// thumbnail and the preview must arrive within budget, and the first decode must leave the
// next gallery tier ready, in memory and on disk, instead of decoding the file again.
@Test @MainActor func largeTIFFThumbnailAndPreviewStayWithinTheBudget() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("LightboxLargeTIFF-\(UUID())")
    defer { try? FileManager.default.removeItem(at: folder) }
    let url = try LargeImageFixtures.writeTIFF(
        .init(width: 8000, height: 6000, sixteenBit: false, lzw: true, embedThumbnail: false), in: folder)

    // Time to the first gallery thumbnail and to the preview, straight from the decoder.
    let first = measureDecode { ImageCache.downsampledImage(for: url, quality: .thumbnailBalanced).map(\.size) }
    #expect(first.pixels != nil)
    #expect(first.milliseconds < PerformanceBudget.largeTIFFFirstThumbnail, "first thumbnail took \(first.milliseconds) ms")
    let preview = measureDecode { ImageCache.downsampledImage(for: url, quality: .preview).map(\.size) }
    #expect(preview.pixels != nil)
    #expect(preview.milliseconds < PerformanceBudget.largeTIFFPreview, "preview took \(preview.milliseconds) ms")
    print("LARGE_TIFF first=\(Int(first.milliseconds))ms preview=\(Int(preview.milliseconds))ms")

    // Through the cache: the fast tier's decode also serves the sharp tier and a restart.
    let diskFolder = folder.appendingPathComponent("thumbs")
    let log = DecodeLog()
    func makeCache() -> ImageCache {
        ImageCache(diskCache: ThumbnailDiskCache(folder: diskFolder), memoryProfile: .init(),
                   decodeImage: { url, quality in
                       log.record(quality)
                       return ImageCache.downsampledImage(for: url, quality: quality)
                   })
    }
    func request(_ cache: ImageCache, _ quality: ImageCacheQuality) async -> (image: NSImage?, ms: Double) {
        let start = ContinuousClock.now
        var done = false
        var result: NSImage?
        cache.image(for: url, quality: quality) { image in result = image; done = true }
        await waitWhile { !done }
        let elapsed = start.duration(to: .now)
        return (result, Double(elapsed.components.seconds) * 1000 + Double(elapsed.components.attoseconds) / 1e15)
    }
    let cache = makeCache()
    let fast = await request(cache, .thumbnailFast)
    #expect(fast.image != nil)
    let sharp = await request(cache, .thumbnail)
    #expect(sharp.image != nil)
    #expect(log.all == [.thumbnailFast], "a second decode ran for \(log.all)")
    #expect(sharp.ms < fast.ms * PerformanceBudget.secondTierDecodeFraction + 20,
            "the sharp tier took \(sharp.ms) ms after \(fast.ms) ms for the first")
    cache.waitForPendingDiskWrites()

    // A restart: nothing in memory, the disk copy serves every gallery tier.
    let restarted = makeCache()
    for quality in [ImageCacheQuality.thumbnailEmbedded, .thumbnailFast, .thumbnailBalanced, .thumbnail] {
        #expect(await request(restarted, quality).image != nil)
    }
    #expect(log.all == [.thumbnailFast], "the disk cache missed: \(log.all)")
}

@Test func photoshopFilesDecodeThroughImageIO() throws {
    // PSD is not a gallery image type (it is opened in Photoshop), but ImageIO decodes a
    // flat PSD, so a type added later would not need a decoder of its own.
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("LightboxPSD-\(UUID())")
    defer { try? FileManager.default.removeItem(at: folder) }
    let url = try LargeImageFixtures.writePSD(width: 1200, height: 800, thumbnail: true, in: folder)
    let thumbnail = try #require(ImageCache.downsampledImage(for: url, quality: .thumbnailBalanced))
    #expect(max(thumbnail.size.width, thumbnail.size.height) >= 480)
    #expect(!LightboxAsset.isImageName("shot.psd"))
}
