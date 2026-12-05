import Compression
import Foundation

enum ZipArchiveError: LocalizedError {
    case invalidArchive
    case unsupportedCompression(UInt16)
    case decompressionFailed
    case crcMismatch
    case unsafePath(String)

    var errorDescription: String? {
        switch self {
        case .invalidArchive: "The .papervoice file is not a valid archive."
        case .unsupportedCompression(let method): "Unsupported zip compression method (\(method))."
        case .decompressionFailed: "Could not decompress archive contents."
        case .crcMismatch: "Archive integrity check failed."
        case .unsafePath(let path): "Archive contains an unsafe file path: \(path)."
        }
    }
}

enum ZipArchive {
    /// Creates a standard ZIP archive containing all files inside `sourceDirectory`.
    /// Entries are stored with paths relative to `sourceDirectory`.
    static func createZip(from sourceDirectory: URL, to destinationZipURL: URL) throws {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: sourceDirectory,
            includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            throw ZipArchiveError.invalidArchive
        }

        var fileURLs: [URL] = []
        for case let itemURL as URL in enumerator {
            let values = try itemURL.resourceValues(forKeys: [.isRegularFileKey])
            if values.isRegularFile == true {
                fileURLs.append(itemURL)
            }
        }
        fileURLs.sort { $0.path < $1.path }

        let basePath = sourceDirectory.standardizedFileURL.path
        var archiveData = Data()
        var centralDirectory = Data()
        var entryCount: UInt16 = 0

        for fileURL in fileURLs {
            let fullPath = fileURL.standardizedFileURL.path
            var relative = fullPath
            if relative.hasPrefix(basePath) {
                relative = String(relative.dropFirst(basePath.count))
                if relative.hasPrefix("/") {
                    relative = String(relative.dropFirst())
                }
            }
            guard !relative.isEmpty, let nameData = relative.data(using: .utf8) else { continue }

            let rawData = try Data(contentsOf: fileURL)
            let crc = crc32(rawData)
            let uncompressedSize = UInt32(rawData.count)

            let compressed = rawData.isEmpty ? nil : rawDeflate(rawData)
            let useDeflate: Bool
            let payload: Data
            if let compressed, compressed.count < rawData.count {
                useDeflate = true
                payload = compressed
            } else {
                useDeflate = false
                payload = rawData
            }

            let method: UInt16 = useDeflate ? 8 : 0
            let compressedSize = UInt32(payload.count)
            let localOffset = UInt32(archiveData.count)

            // Local file header (30 bytes + name)
            archiveData.appendLE(UInt32(0x04034B50))
            archiveData.appendLE(UInt16(20)) // version needed
            archiveData.appendLE(UInt16(0x0800)) // UTF-8 flag
            archiveData.appendLE(method)
            archiveData.appendLE(UInt16(0)) // mod time
            archiveData.appendLE(UInt16(0x5421)) // mod date
            archiveData.appendLE(crc)
            archiveData.appendLE(compressedSize)
            archiveData.appendLE(uncompressedSize)
            archiveData.appendLE(UInt16(nameData.count))
            archiveData.appendLE(UInt16(0)) // extra length
            archiveData.append(nameData)
            archiveData.append(payload)

            // Central directory header (46 bytes + name)
            centralDirectory.appendLE(UInt32(0x02014B50))
            centralDirectory.appendLE(UInt16(20)) // version made by
            centralDirectory.appendLE(UInt16(20)) // version needed
            centralDirectory.appendLE(UInt16(0x0800)) // UTF-8 flag
            centralDirectory.appendLE(method)
            centralDirectory.appendLE(UInt16(0)) // mod time
            centralDirectory.appendLE(UInt16(0x5421)) // mod date
            centralDirectory.appendLE(crc)
            centralDirectory.appendLE(compressedSize)
            centralDirectory.appendLE(uncompressedSize)
            centralDirectory.appendLE(UInt16(nameData.count))
            centralDirectory.appendLE(UInt16(0)) // extra length
            centralDirectory.appendLE(UInt16(0)) // comment length
            centralDirectory.appendLE(UInt16(0)) // disk number
            centralDirectory.appendLE(UInt16(0)) // internal attrs
            centralDirectory.appendLE(UInt32(0)) // external attrs
            centralDirectory.appendLE(localOffset)
            centralDirectory.append(nameData)

            entryCount &+= 1
        }

        let cdOffset = UInt32(archiveData.count)
        let cdSize = UInt32(centralDirectory.count)
        archiveData.append(centralDirectory)

        // End of central directory record (22 bytes)
        archiveData.appendLE(UInt32(0x06054B50))
        archiveData.appendLE(UInt16(0)) // disk number
        archiveData.appendLE(UInt16(0)) // cd start disk
        archiveData.appendLE(entryCount)
        archiveData.appendLE(entryCount)
        archiveData.appendLE(cdSize)
        archiveData.appendLE(cdOffset)
        archiveData.appendLE(UInt16(0)) // comment length

        try fm.createDirectory(at: destinationZipURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try archiveData.write(to: destinationZipURL, options: .atomic)
    }

    /// Extracts a ZIP archive into `destinationDirectory`.
    static func extractZip(at archiveURL: URL, to destinationDirectory: URL) throws {
        let data = try Data(contentsOf: archiveURL)
        guard data.count >= 22 else { throw ZipArchiveError.invalidArchive }

        // Locate End of Central Directory (0x06054B50) scanning backwards from the end.
        let searchStart = max(0, data.count - 65_557)
        var eocdOffset: Int?
        var cursor = data.count - 22
        while cursor >= searchStart {
            if data.readLE32(at: cursor) == 0x06054B50 {
                eocdOffset = cursor
                break
            }
            cursor -= 1
        }
        guard let eocd = eocdOffset else { throw ZipArchiveError.invalidArchive }

        let entryCount = Int(data.readLE16(at: eocd + 10))
        let cdOffset = Int(data.readLE32(at: eocd + 16))
        guard cdOffset >= 0, cdOffset < data.count else { throw ZipArchiveError.invalidArchive }

        let fm = FileManager.default
        let destRoot = destinationDirectory.standardizedFileURL
        try fm.createDirectory(at: destRoot, withIntermediateDirectories: true)

        var pos = cdOffset
        for _ in 0 ..< entryCount {
            guard pos + 46 <= data.count, data.readLE32(at: pos) == 0x02014B50 else {
                throw ZipArchiveError.invalidArchive
            }

            let method = data.readLE16(at: pos + 10)
            let expectedCRC = data.readLE32(at: pos + 16)
            let compressedSize = Int(data.readLE32(at: pos + 20))
            let uncompressedSize = Int(data.readLE32(at: pos + 24))
            let nameLen = Int(data.readLE16(at: pos + 28))
            let extraLen = Int(data.readLE16(at: pos + 30))
            let commentLen = Int(data.readLE16(at: pos + 32))
            let localHeaderOffset = Int(data.readLE32(at: pos + 42))

            let nameStart = pos + 46
            let nameEnd = nameStart + nameLen
            guard nameEnd <= data.count else { throw ZipArchiveError.invalidArchive }
            let entryName = String(data: data[nameStart..<nameEnd], encoding: .utf8) ?? ""
            pos = nameEnd + extraLen + commentLen

            if entryName.isEmpty || entryName.hasPrefix("__MACOSX/") {
                continue
            }

            let components = entryName.split(separator: "/").map(String.init)
            if entryName.hasPrefix("/") || components.contains("..") || components.contains(".") {
                throw ZipArchiveError.unsafePath(entryName)
            }

            let targetURL = destRoot.appendingPathComponent(entryName).standardizedFileURL
            guard targetURL.path == destRoot.path || targetURL.path.hasPrefix(destRoot.path + "/") else {
                throw ZipArchiveError.unsafePath(entryName)
            }

            if entryName.hasSuffix("/") {
                try fm.createDirectory(at: targetURL, withIntermediateDirectories: true)
                continue
            }

            guard localHeaderOffset + 30 <= data.count,
                  data.readLE32(at: localHeaderOffset) == 0x04034B50 else {
                throw ZipArchiveError.invalidArchive
            }
            let localNameLen = Int(data.readLE16(at: localHeaderOffset + 26))
            let localExtraLen = Int(data.readLE16(at: localHeaderOffset + 28))
            let dataStart = localHeaderOffset + 30 + localNameLen + localExtraLen
            let dataEnd = dataStart + compressedSize
            guard dataEnd <= data.count else { throw ZipArchiveError.invalidArchive }

            let compressedSlice = Data(data[dataStart..<dataEnd])
            let outputData: Data
            switch method {
            case 0:
                outputData = compressedSlice
            case 8:
                if uncompressedSize == 0 {
                    outputData = Data()
                } else {
                    outputData = try rawInflate(compressedSlice, expectedSize: uncompressedSize)
                }
            default:
                throw ZipArchiveError.unsupportedCompression(method)
            }

            if crc32(outputData) != expectedCRC {
                throw ZipArchiveError.crcMismatch
            }

            try fm.createDirectory(at: targetURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try outputData.write(to: targetURL, options: .atomic)
        }
    }

    // MARK: - Raw Deflate / Inflate via Compression

    private static func rawDeflate(_ input: Data) -> Data? {
        let capacity = max(64, input.count + 64)
        var dst = Data(count: capacity)
        let written = input.withUnsafeBytes { srcBuf -> Int in
            guard let srcPtr = srcBuf.bindMemory(to: UInt8.self).baseAddress else { return 0 }
            return dst.withUnsafeMutableBytes { dstBuf -> Int in
                guard let dstPtr = dstBuf.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_encode_buffer(
                    dstPtr,
                    capacity,
                    srcPtr,
                    input.count,
                    nil,
                    COMPRESSION_ZLIB
                )
            }
        }
        guard written > 0 else { return nil }
        dst.count = written
        return dst
    }

    private static func rawInflate(_ input: Data, expectedSize: Int) throws -> Data {
        let capacity = max(1, expectedSize)
        var dst = Data(count: capacity)
        let decoded = input.withUnsafeBytes { srcBuf -> Int in
            guard let srcPtr = srcBuf.bindMemory(to: UInt8.self).baseAddress else { return 0 }
            return dst.withUnsafeMutableBytes { dstBuf -> Int in
                guard let dstPtr = dstBuf.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_decode_buffer(
                    dstPtr,
                    capacity,
                    srcPtr,
                    input.count,
                    nil,
                    COMPRESSION_ZLIB
                )
            }
        }
        guard decoded == expectedSize else {
            throw ZipArchiveError.decompressionFailed
        }
        return dst
    }

    // MARK: - CRC-32 (IEEE 802.3)

    private static let crcTable: [UInt32] = {
        (0 ..< 256).map { idx in
            var c = UInt32(idx)
            for _ in 0 ..< 8 {
                c = (c & 1) != 0 ? (0xEDB88320 ^ (c >> 1)) : (c >> 1)
            }
            return c
        }
    }()

    private static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFFFFFF
        for byte in data {
            let index = Int((crc ^ UInt32(byte)) & 0xFF)
            crc = crcTable[index] ^ (crc >> 8)
        }
        return crc ^ 0xFFFFFFFF
    }
}

private extension Data {
    mutating func appendLE(_ value: UInt16) {
        var le = value.littleEndian
        Swift.withUnsafeBytes(of: &le) { append(contentsOf: $0) }
    }

    mutating func appendLE(_ value: UInt32) {
        var le = value.littleEndian
        Swift.withUnsafeBytes(of: &le) { append(contentsOf: $0) }
    }

    func readLE16(at offset: Int) -> UInt16 {
        UInt16(self[offset]) | (UInt16(self[offset + 1]) << 8)
    }

    func readLE32(at offset: Int) -> UInt32 {
        UInt32(self[offset])
            | (UInt32(self[offset + 1]) << 8)
            | (UInt32(self[offset + 2]) << 16)
            | (UInt32(self[offset + 3]) << 24)
    }
}
