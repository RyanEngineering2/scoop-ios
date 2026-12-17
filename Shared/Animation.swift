import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Something that moves, which Scoop saves as a GIF.
struct Animation: Hashable {
    enum Source: Hashable {
        /// X's "GIFs", which X keeps as short, silent MP4 videos.
        case video(URL)
        /// A pixiv animation ("ugoira"): a zip of pictures, shown in this order, each for so many milliseconds.
        case frames(zip: URL, files: [String], delays: [Int])
    }

    var source: Source
}

/// Makes GIFs. ImageIO writes a GIF all at once and holds on to every frame until the end, which a
/// long animation can't afford (the share button only gets a little memory). So each frame becomes
/// a GIF of its own, with its own colours, and the frames are joined here one at a time.
enum GIFMaker {
    enum GIFError: LocalizedError {
        case noFrames
        case unreadable

        var errorDescription: String? {
            switch self {
            case .noFrames: "Scoop couldn't read the animation's frames."
            case .unreadable: "Scoop couldn't make a GIF of this animation."
            }
        }
    }

    /// GIFs keep every frame whole, so large ones get very big: frames are made at most this wide or tall.
    static let largestSide = 1000
    /// A video is turned into at most this many frames a second, plenty for what started out as a GIF.
    static let framesPerSecond = 25.0
    static let mostFrames = 600

    /// Says how far along making a GIF is, from 0 to 1.
    typealias Progress = @Sendable (Double) -> Void

    /// A GIF of a short video.
    static func gif(fromVideo file: URL, progress: Progress? = nil) async throws -> (file: URL, width: Int, height: Int) {
        let asset = AVURLAsset(url: file)
        let duration = try await asset.load(.duration).seconds
        guard let track = try await asset.loadTracks(withMediaType: .video).first, duration.isFinite, duration > 0
        else { throw GIFError.noFrames }
        let rate = try await Double(track.load(.nominalFrameRate))
        let perSecond = min(rate > 0 ? rate : 15, framesPerSecond)
        let count = min(max(Int((duration * perSecond).rounded()), 1), mostFrames)
        let step = duration / Double(count)

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        generator.maximumSize = CGSize(width: largestSide, height: largestSide)

        let writer = try Writer()
        do {
            for index in 0..<count {
                try Task.checkCancellation()
                let (image, _) = try await generator.image(at: CMTime(seconds: Double(index) * step, preferredTimescale: 600))
                try writer.add(image, seconds: step)
                progress?(Double(index + 1) / Double(count))
            }
            return try writer.finish()
        } catch {
            writer.discard()
            throw error
        }
    }

    /// A GIF of pictures in a zip, in the order given, each shown for so many milliseconds.
    static func gif(
        fromZip file: URL, files: [String], delays: [Int], progress: Progress? = nil
    ) async throws -> (file: URL, width: Int, height: Int) {
        let zip = try Zip(Data(contentsOf: file, options: .mappedIfSafe))
        let writer = try Writer()
        do {
            for (index, name) in files.enumerated() {
                try Task.checkCancellation()
                let milliseconds = index < delays.count ? delays[index] : 100
                try autoreleasepool {
                    guard let data = try zip.file(named: name), let image = fitted(data) else { throw GIFError.noFrames }
                    try writer.add(image, seconds: Double(milliseconds) / 1000)
                }
                progress?(Double(index + 1) / Double(files.count))
            }
            return try writer.finish()
        } catch {
            writer.discard()
            throw error
        }
    }

    /// The picture, made smaller if it's larger than `largestSide`.
    private static func fitted(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: largestSide,
        ] as CFDictionary
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options)
    }

    /// Writes a GIF that loops forever, a frame at a time.
    final class Writer {
        let file: URL
        private let handle: FileHandle
        private var size: (width: Int, height: Int)?

        init() throws {
            file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".gif")
            guard FileManager.default.createFile(atPath: file.path, contents: nil) else { throw GIFError.unreadable }
            handle = try FileHandle(forWritingTo: file)
        }

        func add(_ image: CGImage, seconds: Double) throws {
            // ImageIO leaves things to be let go of later, which a long loop mustn't pile up.
            let frame = try autoreleasepool { try Frame(gifOf: image) }
            var bytes = Data()
            if size == nil {
                size = (frame.width, frame.height)
                bytes.append(contentsOf: Array("GIF89a".utf8))
                bytes.appendNumber(frame.width)
                bytes.appendNumber(frame.height)
                // No colour table for the whole GIF (each frame brings its own), background 0, square pixels.
                bytes.append(contentsOf: [0, 0, 0])
                // Loop forever: the "NETSCAPE2.0" extension.
                bytes.append(contentsOf: [0x21, 0xFF, 0x0B])
                bytes.append(contentsOf: Array("NETSCAPE2.0".utf8))
                bytes.append(contentsOf: [0x03, 0x01, 0x00, 0x00, 0x00])
            }
            // How long the frame shows, in hundredths of a second. Browsers make anything under 2 into 10.
            let delay = min(max(Int((seconds * 100).rounded()), 2), 65_535)
            // A frame with see-through parts clears the one before it; any other covers it whole.
            let disposal: UInt8 = frame.transparent == nil ? 1 : 2
            bytes.append(contentsOf: [0x21, 0xF9, 0x04, disposal << 2 | (frame.transparent == nil ? 0 : 1)])
            bytes.appendNumber(delay)
            bytes.append(contentsOf: [frame.transparent ?? 0, 0x00])
            // The frame itself, at the top left, with its colour table.
            bytes.append(0x2C)
            bytes.appendNumber(0)
            bytes.appendNumber(0)
            bytes.appendNumber(frame.width)
            bytes.appendNumber(frame.height)
            bytes.append(0x80 | (frame.interlaced ? 0x40 : 0) | frame.tableBits)
            bytes.append(frame.table)
            bytes.append(frame.pixels)
            try handle.write(contentsOf: bytes)
        }

        func finish() throws -> (file: URL, width: Int, height: Int) {
            guard let size else { throw GIFError.noFrames }
            try handle.write(contentsOf: Data([0x3B]))
            try handle.close()
            return (file, size.width, size.height)
        }

        func discard() {
            try? handle.close()
            try? FileManager.default.removeItem(at: file)
        }
    }

    /// The first frame of a GIF, as the parts that go into another GIF.
    struct Frame {
        var width: Int
        var height: Int
        /// The frame's colours, three bytes each: 2^(tableBits + 1) of them.
        var table: Data
        var tableBits: UInt8
        var interlaced: Bool
        /// The colour that stands for see-through, if any.
        var transparent: UInt8?
        /// The compressed pixels: the LZW code size, then blocks of data, then a 0.
        var pixels: Data

        /// A frame of the picture, as ImageIO makes a GIF of it.
        init(gifOf image: CGImage) throws {
            let data = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(
                data as CFMutableData, UTType.gif.identifier as CFString, 1, nil)
            else { throw GIFError.unreadable }
            CGImageDestinationAddImage(destination, image, nil)
            guard CGImageDestinationFinalize(destination) else { throw GIFError.unreadable }
            try self.init(gif: data as Data)
        }

        /// Reads the first frame of a GIF. See https://www.w3.org/Graphics/GIF/spec-gif89a.txt
        init(gif data: Data) throws {
            let bytes = [UInt8](data)
            func byte(_ index: Int) throws -> UInt8 {
                guard index >= 0, index < bytes.count else { throw GIFError.unreadable }
                return bytes[index]
            }
            func number(_ index: Int) throws -> Int {
                try Int(byte(index)) | Int(byte(index + 1)) << 8
            }
            func colors(at index: Int, bits: UInt8) throws -> Data {
                let end = index + (3 << (Int(bits) + 1))
                guard end <= bytes.count else { throw GIFError.unreadable }
                return Data(bytes[index..<end])
            }
            /// Past a run of data blocks: each starts with its length, and a 0 ends the run.
            func skipBlocks(from start: Int) throws -> Int {
                var index = start
                while true {
                    let length = Int(try byte(index))
                    index += 1
                    if length == 0 { return index }
                    index += length
                }
            }

            guard bytes.starts(with: Array("GIF".utf8)) else { throw GIFError.unreadable }
            let screen = try byte(10)
            var index = 13
            var global: Data?
            if screen & 0x80 != 0 {
                let table = try colors(at: index, bits: screen & 7)
                global = table
                index += table.count
            }
            var transparent: UInt8?
            while index < bytes.count {
                switch try byte(index) {
                case 0x21:
                    // An extension. The one that matters says which colour is see-through.
                    if try byte(index + 1) == 0xF9, try byte(index + 3) & 1 != 0 { transparent = try byte(index + 6) }
                    index = try skipBlocks(from: index + 2)
                case 0x2C:
                    let packed = try byte(index + 9)
                    var start = index + 10
                    var table = global
                    var bits = screen & 7
                    if packed & 0x80 != 0 {
                        bits = packed & 7
                        let own = try colors(at: start, bits: bits)
                        table = own
                        start += own.count
                    }
                    guard let table else { throw GIFError.unreadable }
                    let end = try skipBlocks(from: start + 1)
                    width = try number(index + 5)
                    height = try number(index + 7)
                    self.table = table
                    tableBits = bits
                    interlaced = packed & 0x40 != 0
                    self.transparent = transparent
                    pixels = Data(bytes[start..<end])
                    return
                default:
                    throw GIFError.unreadable
                }
            }
            throw GIFError.unreadable
        }
    }
}

extension Data {
    /// A number the way GIFs and zips keep them: two bytes, the low one first.
    mutating func appendNumber(_ value: Int) {
        append(UInt8(value & 0xFF))
        append(UInt8((value >> 8) & 0xFF))
    }
}

/// Reads the files in a zip, the way pixiv packs an animation's frames: stored as they are, or
/// compressed the usual way ("deflate").
struct Zip {
    private struct Entry {
        var method: Int
        var start: Int
        var length: Int
    }

    private let data: Data
    private var entries: [String: Entry] = [:]

    init(_ data: Data) throws {
        self.data = data
        // The list of files is at the end, found through the record after it, which only a comment can follow.
        guard data.count >= 22 else { throw GIFMaker.GIFError.noFrames }
        var end = data.count - 22
        let lowest = Swift.max(0, end - 65_535)
        while try end >= lowest && number(end, 4) != 0x0605_4b50 { end -= 1 }
        guard end >= lowest else { throw GIFMaker.GIFError.noFrames }
        let count = try number(end + 10, 2)
        var index = try number(end + 16, 4)
        for _ in 0..<count {
            guard try number(index, 4) == 0x0201_4b50 else { throw GIFMaker.GIFError.noFrames }
            let method = try number(index + 10, 2)
            let length = try number(index + 20, 4)
            let nameLength = try number(index + 28, 2)
            let extraLength = try number(index + 30, 2)
            let commentLength = try number(index + 32, 2)
            let header = try number(index + 42, 4)
            guard index + 46 + nameLength <= data.count else { throw GIFMaker.GIFError.noFrames }
            let nameStart = data.startIndex + index + 46
            let name = String(decoding: data[nameStart..<nameStart + nameLength], as: UTF8.self)
            // The file's own header comes first, and its name and extra field can differ from the list's.
            let start = try header + 30 + number(header + 26, 2) + number(header + 28, 2)
            entries[name] = Entry(method: method, start: start, length: length)
            index += 46 + nameLength + extraLength + commentLength
        }
    }

    var names: [String] { entries.keys.sorted() }

    /// The file's contents, or nil if the zip has no file of that name.
    func file(named name: String) throws -> Data? {
        guard let entry = entries[name] else { return nil }
        guard entry.start >= 0, entry.start + entry.length <= data.count else { throw GIFMaker.GIFError.noFrames }
        let stored = data.subdata(in: data.startIndex + entry.start..<data.startIndex + entry.start + entry.length)
        switch entry.method {
        case 0:
            return stored
        case 8:
            // Zip's "deflate" is what Apple calls zlib: deflate without a header.
            return try (stored as NSData).decompressed(using: .zlib) as Data
        default:
            throw GIFMaker.GIFError.noFrames
        }
    }

    /// A number of so many bytes, the low one first.
    private func number(_ index: Int, _ size: Int) throws -> Int {
        guard index >= 0, index + size <= data.count else { throw GIFMaker.GIFError.noFrames }
        var value = 0
        for offset in (0..<size).reversed() { value = value << 8 | Int(data[data.startIndex + index + offset]) }
        return value
    }
}
