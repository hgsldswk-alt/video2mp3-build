import AVFoundation
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct AudioTags: Equatable {
    var title = ""
    var artist = ""
    var album = ""
    var artwork: Data?

    var isEmpty: Bool { title.isEmpty && artist.isEmpty && album.isEmpty && artwork == nil }

    static func supports(_ kind: AudioKind) -> Bool { [.mp3, .m4a, .alac].contains(kind) }

    static func read(_ url: URL) async -> Self {
        let asset = MediaFiles.localAsset(url)
        let isMP3 = url.pathExtension.lowercased() == "mp3"
        let format: AVMetadataFormat = isMP3 ? .id3Metadata : .iTunesMetadata
        var tags = Self()
        if let items = try? await asset.loadMetadata(for: format) { await tags.fill(from: items) }
        if !tags.isComplete, let items = try? await asset.load(.commonMetadata) { await tags.fill(from: items) }
        if isMP3, !tags.isComplete { try? tags.fillFromID3Header(url) }
        return tags
    }

    private var isComplete: Bool { !title.isEmpty && !artist.isEmpty && !album.isEmpty && artwork != nil }

    private mutating func fill(from items: [AVMetadataItem]) async {
        for item in items {
            guard let identifier = item.identifier else { continue }
            switch identifier {
            case .commonIdentifierTitle, .id3MetadataTitleDescription, .iTunesMetadataSongName:
                if title.isEmpty { title = (try? await item.load(.stringValue)) ?? "" }
            case .commonIdentifierArtist, .id3MetadataLeadPerformer, .iTunesMetadataArtist:
                if artist.isEmpty { artist = (try? await item.load(.stringValue)) ?? "" }
            case .commonIdentifierAlbumName, .id3MetadataAlbumTitle, .iTunesMetadataAlbum:
                if album.isEmpty { album = (try? await item.load(.stringValue)) ?? "" }
            case .commonIdentifierArtwork, .id3MetadataAttachedPicture, .iTunesMetadataCoverArt:
                if artwork == nil, let data = try? await item.load(.dataValue) { artwork = try? Self.cover(from: data) }
            default: break
            }
        }
    }

    static func cover(from data: Data) throws -> Data {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 1_200
              ] as CFDictionary) else { throw MediaProblem.artwork }
        let jpeg = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(jpeg, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw MediaProblem.artwork }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.87] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw MediaProblem.artwork }
        return jpeg as Data
    }

    var mp4Items: [AVMetadataItem] {
        let fields: [(AVMetadataIdentifier, String)] = [
            (.iTunesMetadataSongName, title), (.iTunesMetadataArtist, artist), (.iTunesMetadataAlbum, album)
        ]
        var items: [AVMetadataItem] = fields.filter { !$0.1.isEmpty }.map { identifier, value in
            let item = AVMutableMetadataItem()
            item.identifier = identifier
            item.value = value as NSString
            item.dataType = kCMMetadataBaseDataType_UTF8 as String
            return item
        }
        if let artwork {
            let item = AVMutableMetadataItem()
            item.identifier = .iTunesMetadataCoverArt
            item.value = artwork as NSData
            item.dataType = kCMMetadataBaseDataType_JPEG as String
            items.append(item)
        }
        return items
    }

    var id3: Data {
        var frames = Data()
        for (name, text) in [("TIT2", title), ("TPE1", artist), ("TALB", album)] where !text.isEmpty {
            var payload = Data([1, 0xff, 0xfe])
            payload.append(text.data(using: .utf16LittleEndian) ?? Data())
            Self.appendFrame(name, payload: payload, to: &frames)
        }
        if let artwork {
            var payload = Data([0])
            payload.append(contentsOf: "image/jpeg".utf8)
            payload.append(contentsOf: [0, 3, 0])
            payload.append(artwork)
            Self.appendFrame("APIC", payload: payload, to: &frames)
        }
        guard !frames.isEmpty else { return Data() }
        var tag = Data([0x49, 0x44, 0x33, 3, 0, 0])
        tag.append(contentsOf: Self.synchsafe(frames.count))
        tag.append(frames)
        return tag
    }

    private static func appendFrame(_ name: String, payload: Data, to frames: inout Data) {
        frames.append(contentsOf: name.utf8)
        frames.append(contentsOf: [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: payload.count >> $0) })
        frames.append(contentsOf: [0, 0])
        frames.append(payload)
    }

    private static func synchsafe(_ length: Int) -> [UInt8] {
        [21, 14, 7, 0].map { UInt8((length >> $0) & 0x7f) }
    }

    private mutating func fillFromID3Header(_ url: URL) throws {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        guard let header = try file.read(upToCount: 10), header.count == 10,
              header.prefix(3) == Data("ID3".utf8), (3...4).contains(header[3]), header[5] == 0,
              header.suffix(4).allSatisfy({ $0 < 128 }) else { return }
        let size = header.suffix(4).reduce(0) { ($0 << 7) | Int($1) }
        guard (10...16_777_216).contains(size), let frames = try file.read(upToCount: size),
              frames.count == size else { return }
        var offset = 0
        while offset <= frames.count - 10, frames[offset] != 0, !isComplete {
            let start = offset + 10
            let sizeBytes = frames[(offset + 4)..<(offset + 8)]
            let shift = header[3] == 3 ? 8 : 7
            guard shift == 8 || sizeBytes.allSatisfy({ $0 < 128 }) else { break }
            let length = sizeBytes.reduce(0) { ($0 << shift) | Int($1) }
            guard length > 0, length <= frames.count - start else { break }
            let name = String(decoding: frames[offset..<(offset + 4)], as: UTF8.self)
            let hasFormatFlags = frames[offset + 9] != 0
            offset = start + length
            if hasFormatFlags { continue }

            let payload = frames[start..<offset]
            switch name {
            case "TIT2" where title.isEmpty: title = Self.id3Text(payload)
            case "TPE1" where artist.isEmpty: artist = Self.id3Text(payload)
            case "TALB" where album.isEmpty: album = Self.id3Text(payload)
            case "APIC" where artwork == nil:
                if let image = Self.id3Picture(payload) { artwork = try? Self.cover(from: image) }
            default: break
            }
        }
    }

    private static func id3Text(_ payload: Data) -> String {
        let encodings: [String.Encoding] = [.isoLatin1, .utf16, .utf16BigEndian, .utf8]
        guard let marker = payload.first, Int(marker) < encodings.count,
              let value = String(data: payload.dropFirst(), encoding: encodings[Int(marker)]) else { return "" }
        return value.trimmingCharacters(in: CharacterSet(charactersIn: "\0"))
    }

    private static func id3Picture(_ payload: Data) -> Data? {
        guard let marker = payload.first, marker < 4,
              let mimeEnd = payload.dropFirst().firstIndex(of: 0) else { return nil }
        let width = marker == 1 || marker == 2 ? 2 : 1
        for index in stride(from: mimeEnd + 2, to: payload.endIndex - width + 1, by: width) {
            let end = index + width
            if payload[index..<end].allSatisfy({ $0 == 0 }) { return Data(payload[end...]) }
        }
        return nil
    }
}
