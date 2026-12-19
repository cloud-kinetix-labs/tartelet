import Compression
import Foundation

/// Reads stored and deflated files from a zip. Caps uncompressed size so a hostile artifact cannot
/// fill the disk. Directories and non-file entries are skipped.
enum ZipArchive {
    static let maximumUncompressedBytes = 8 * 1_024 * 1_024

    struct Entry {
        var name: String
        var data: Data
    }

    static func entries(in zip: Data) -> [Entry] {
        guard zip.count >= 22, let eocd = endOfCentralDirectory(in: zip) else {
            return []
        }
        var offset = eocd.centralDirectoryOffset
        var files: [Entry] = []
        var uncompressed = 0
        for _ in 0 ..< eocd.entryCount {
            guard offset + 46 <= zip.count, u32(zip, offset) == 0x0201_4b50 else {
                break
            }
            let method = Int(u16(zip, offset + 10))
            let compressedSize = Int(u32(zip, offset + 20))
            let uncompressedSize = Int(u32(zip, offset + 24))
            let nameLength = Int(u16(zip, offset + 28))
            let extraLength = Int(u16(zip, offset + 30))
            let commentLength = Int(u16(zip, offset + 32))
            let localOffset = Int(u32(zip, offset + 42))
            let nameStart = offset + 46
            let nameEnd = nameStart + nameLength
            guard nameEnd <= zip.count else {
                break
            }
            let name = String(data: zip.subdata(in: nameStart ..< nameEnd), encoding: .utf8) ?? ""
            offset = nameEnd + extraLength + commentLength
            guard !name.hasSuffix("/"), uncompressedSize > 0 else {
                continue
            }
            uncompressed += uncompressedSize
            guard uncompressed <= maximumUncompressedBytes else {
                return files
            }
            if let data = extract(
                zip, localOffset: localOffset, method: method, compressedSize: compressedSize, uncompressedSize: uncompressedSize
            ) {
                files.append(Entry(name: name, data: data))
            }
        }
        return files
    }

    static func xmlFiles(in zip: Data) -> [Entry] {
        entries(in: zip).filter { $0.name.lowercased().hasSuffix(".xml") }
    }
}

private extension ZipArchive {
    struct EndRecord {
        var entryCount: Int
        var centralDirectoryOffset: Int
    }

    static func endOfCentralDirectory(in zip: Data) -> EndRecord? {
        let minimum = 22
        let maxComment = 65_535
        let start = max(0, zip.count - minimum - maxComment)
        var index = zip.count - minimum
        while index >= start {
            if u32(zip, index) == 0x0605_4b50 {
                return EndRecord(entryCount: Int(u16(zip, index + 10)), centralDirectoryOffset: Int(u32(zip, index + 16)))
            }
            index -= 1
        }
        return nil
    }

    static func extract(
        _ zip: Data, localOffset: Int, method: Int, compressedSize: Int, uncompressedSize: Int
    ) -> Data? {
        guard localOffset + 30 <= zip.count, u32(zip, localOffset) == 0x0403_4b50 else {
            return nil
        }
        let nameLength = Int(u16(zip, localOffset + 26))
        let extraLength = Int(u16(zip, localOffset + 28))
        let dataStart = localOffset + 30 + nameLength + extraLength
        let dataEnd = dataStart + compressedSize
        guard dataEnd <= zip.count else {
            return nil
        }
        let payload = zip.subdata(in: dataStart ..< dataEnd)
        switch method {
        case 0:
            return payload
        case 8:
            return inflate(payload, uncompressedSize: uncompressedSize)
        default:
            return nil
        }
    }

    static func inflate(_ payload: Data, uncompressedSize: Int) -> Data? {
        var destination = Data(count: uncompressedSize)
        let decoded: Int = destination.withUnsafeMutableBytes { dest in
            payload.withUnsafeBytes { src in
                guard let destBase = dest.bindMemory(to: UInt8.self).baseAddress,
                      let srcBase = src.bindMemory(to: UInt8.self).baseAddress else {
                    return 0
                }
                return compression_decode_buffer(
                    destBase, uncompressedSize, srcBase, payload.count, nil, COMPRESSION_ZLIB
                )
            }
        }
        guard decoded == uncompressedSize else {
            return nil
        }
        return destination
    }

    static func u16(_ data: Data, _ offset: Int) -> UInt16 {
        UInt16(data[offset]) | UInt16(data[offset + 1]) << 8
    }

    static func u32(_ data: Data, _ offset: Int) -> UInt32 {
        UInt32(data[offset])
            | UInt32(data[offset + 1]) << 8
            | UInt32(data[offset + 2]) << 16
            | UInt32(data[offset + 3]) << 24
    }
}
