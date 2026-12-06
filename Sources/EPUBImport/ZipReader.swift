import Compression
import Foundation
import PaperModel
import zlib

/// Lazy ZIP reader that indexes the Central Directory via `FileHandle` without loading
/// the entire archive into memory, and decompresses individual entries on demand.
final class ZipReader {
    struct Entry {
        let path: String
        let method: UInt16
        let flags: UInt16
        let crc32: UInt32
        let compressedSize: UInt64
        let uncompressedSize: UInt64
        let localHeaderOffset: UInt64
        let isDirectory: Bool
    }

    private let fileHandle: FileHandle
    private let fileSize: UInt64
    private let entries: [Entry]
    private let entriesByPath: [String: Entry]
    private let entriesByLowerPath: [String: Entry]

    init(url: URL) throws {
        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: url)
        } catch {
            throw ImportError.parse("Could not open EPUB file: \(error.localizedDescription)")
        }
        self.fileHandle = handle

        let totalSize: UInt64
        do {
            totalSize = try handle.seekToEnd()
        } catch {
            try? handle.close()
            throw ImportError.parse("Could not read EPUB file size: \(error.localizedDescription)")
        }
        self.fileSize = totalSize

        guard totalSize >= 22 else {
            try? handle.close()
            throw ImportError.parse("Invalid EPUB archive: file is too small to be a ZIP.")
        }

        let tailSize = Int(min(totalSize, 65_557))
        let tailOffset = totalSize - UInt64(tailSize)
        let tailData = try Self.readExact(from: handle, offset: tailOffset, count: tailSize)

        guard let eocdIdx = Self.locateEOCD(in: tailData) else {
            try? handle.close()
            throw ImportError.parse("Invalid EPUB archive: missing ZIP end-of-central-directory record.")
        }

        var entryCount = UInt64(tailData.readLE16(at: eocdIdx + 10))
        var cdSize = UInt64(tailData.readLE32(at: eocdIdx + 12))
        var cdOffset = UInt64(tailData.readLE32(at: eocdIdx + 16))

        // Handle ZIP64 EOCD if sentinel values are present.
        if entryCount == 0xFFFF || cdSize == 0xFFFFFFFF || cdOffset == 0xFFFFFFFF {
            let locatorIdx = eocdIdx - 20
            if locatorIdx >= 0, tailData.readLE32(at: locatorIdx) == 0x07064B50 {
                let zip64EOCDOffset = tailData.readLE64(at: locatorIdx + 8)
                if zip64EOCDOffset + 56 <= totalSize {
                    let z64 = try Self.readExact(from: handle, offset: zip64EOCDOffset, count: 56)
                    if z64.readLE32(at: 0) == 0x06064B50 {
                        entryCount = z64.readLE64(at: 32)
                        cdSize = z64.readLE64(at: 40)
                        cdOffset = z64.readLE64(at: 48)
                    }
                }
            }
        }

        guard cdOffset <= totalSize,
              cdSize <= totalSize - cdOffset,
              cdSize <= UInt64(Int.max) else {
            try? handle.close()
            throw ImportError.parse("Invalid EPUB archive: corrupt central directory bounds.")
        }

        let cdData = try Self.readExact(from: handle, offset: cdOffset, count: Int(cdSize))
        var parsedEntries: [Entry] = []
        parsedEntries.reserveCapacity(Int(min(entryCount, 8192)))
        var byPath: [String: Entry] = [:]
        var byLower: [String: Entry] = [:]

        var pos = 0
        for _ in 0 ..< entryCount {
            guard pos + 46 <= cdData.count, cdData.readLE32(at: pos) == 0x02014B50 else {
                try? handle.close()
                throw ImportError.parse("Invalid EPUB archive: corrupt central directory header.")
            }

            let flags = cdData.readLE16(at: pos + 8)
            let method = cdData.readLE16(at: pos + 10)
            let crc = cdData.readLE32(at: pos + 16)
            var compSize = UInt64(cdData.readLE32(at: pos + 20))
            var uncompSize = UInt64(cdData.readLE32(at: pos + 24))
            let nameLen = Int(cdData.readLE16(at: pos + 28))
            let extraLen = Int(cdData.readLE16(at: pos + 30))
            let commentLen = Int(cdData.readLE16(at: pos + 32))
            var localOffset = UInt64(cdData.readLE32(at: pos + 42))

            let nameStart = pos + 46
            let nameEnd = nameStart + nameLen
            let extraEnd = nameEnd + extraLen
            let recordEnd = extraEnd + commentLen
            guard recordEnd <= cdData.count else {
                try? handle.close()
                throw ImportError.parse("Invalid EPUB archive: truncated central directory entry.")
            }

            let nameData = cdData[nameStart..<nameEnd]
            let rawName: String
            if (flags & 0x0800) != 0 {
                rawName = String(data: nameData, encoding: .utf8)
                    ?? String(data: nameData, encoding: .isoLatin1)
                    ?? ""
            } else {
                rawName = String(data: nameData, encoding: .utf8)
                    ?? String(data: nameData, encoding: .isoLatin1)
                    ?? ""
            }

            if compSize == 0xFFFFFFFF || uncompSize == 0xFFFFFFFF || localOffset == 0xFFFFFFFF {
                Self.parseZIP64Extra(
                    data: cdData,
                    start: nameEnd,
                    end: extraEnd,
                    uncompressedSize: &uncompSize,
                    compressedSize: &compSize,
                    localOffset: &localOffset
                )
            }

            pos = recordEnd

            let normalized = Self.normalizePath(rawName)
            guard !normalized.isEmpty, !normalized.hasPrefix("__MACOSX/") else { continue }
            let isDir = rawName.hasSuffix("/")

            let entry = Entry(
                path: normalized,
                method: method,
                flags: flags,
                crc32: crc,
                compressedSize: compSize,
                uncompressedSize: uncompSize,
                localHeaderOffset: localOffset,
                isDirectory: isDir
            )
            parsedEntries.append(entry)
            if !isDir {
                byPath[normalized] = entry
                let lower = normalized.lowercased()
                if byLower[lower] == nil {
                    byLower[lower] = entry
                }
            }
        }

        self.entries = parsedEntries
        self.entriesByPath = byPath
        self.entriesByLowerPath = byLower
    }

    deinit {
        try? fileHandle.close()
    }

    var allFilePaths: [String] {
        entries.filter { !$0.isDirectory }.map(\.path)
    }

    var hasAnyEncryptedZipEntry: Bool {
        entries.contains { !$0.isDirectory && ($0.flags & 0x0001) != 0 }
    }

    func contains(_ path: String) -> Bool {
        entry(at: path) != nil
    }

    func entry(at rawPath: String) -> Entry? {
        let normalized = Self.normalizePath(rawPath)
        if let hit = entriesByPath[normalized] {
            return hit
        }
        if let decoded = normalized.removingPercentEncoding {
            let decodedNorm = Self.normalizePath(decoded)
            if let hit = entriesByPath[decodedNorm] {
                return hit
            }
            if let hit = entriesByLowerPath[decodedNorm.lowercased()] {
                return hit
            }
        }
        return entriesByLowerPath[normalized.lowercased()]
    }

    func readData(at path: String) throws -> Data {
        guard let entry = entry(at: path) else {
            throw ImportError.parse("Missing archive entry: \(path)")
        }
        return try readData(for: entry)
    }

    func readString(at path: String) throws -> String {
        let data = try readData(at: path)
        if let utf8 = String(data: data, encoding: .utf8) {
            return utf8
        }
        if let utf16 = String(data: data, encoding: .utf16) {
            return utf16
        }
        if let latin1 = String(data: data, encoding: .isoLatin1) {
            return latin1
        }
        throw ImportError.parse("Could not decode text file in EPUB: \(path)")
    }

    func readData(for entry: Entry) throws -> Data {
        if (entry.flags & 0x0001) != 0 {
            throw ImportError.parse("This EPUB is DRM-protected or encrypted and cannot be imported.")
        }

        guard entry.localHeaderOffset + 30 <= fileSize else {
            throw ImportError.parse("Corrupt ZIP entry offset for \(entry.path)")
        }

        let localHeader = try Self.readExact(from: fileHandle, offset: entry.localHeaderOffset, count: 30)
        guard localHeader.readLE32(at: 0) == 0x04034B50 else {
            throw ImportError.parse("Invalid local ZIP header for \(entry.path)")
        }

        let localNameLen = UInt64(localHeader.readLE16(at: 26))
        let localExtraLen = UInt64(localHeader.readLE16(at: 28))
        let dataOffset = entry.localHeaderOffset + 30 + localNameLen + localExtraLen

        guard dataOffset <= fileSize,
              entry.compressedSize <= fileSize - dataOffset,
              entry.compressedSize <= UInt64(Int.max) else {
            throw ImportError.parse("Corrupt compressed payload bounds for \(entry.path)")
        }

        let payload = entry.compressedSize == 0
            ? Data()
            : try Self.readExact(from: fileHandle, offset: dataOffset, count: Int(entry.compressedSize))

        let output: Data
        switch entry.method {
        case 0:
            output = payload
        case 8:
            if entry.uncompressedSize == 0 && payload.isEmpty {
                output = Data()
            } else {
                output = try Self.rawInflate(payload, expectedSize: entry.uncompressedSize, path: entry.path)
            }
        default:
            throw ImportError.parse("Unsupported ZIP compression method (\(entry.method)) in EPUB for \(entry.path)")
        }

        let actualCRC = Self.computeCRC32(output)
        if actualCRC != entry.crc32 {
            throw ImportError.parse("CRC integrity check failed for EPUB entry \(entry.path)")
        }

        return output
    }

    // MARK: - Helpers

    static func normalizePath(_ raw: String) -> String {
        var s = raw.replacingOccurrences(of: "\\", with: "/")
        while s.hasPrefix("/") {
            s.removeFirst()
        }
        var parts: [String] = []
        for segment in s.split(separator: "/", omittingEmptySubsequences: true) {
            if segment == "." { continue }
            if segment == ".." {
                if !parts.isEmpty { parts.removeLast() }
            } else {
                parts.append(String(segment))
            }
        }
        return parts.joined(separator: "/")
    }

    static func resolvePath(_ href: String, relativeTo baseFile: String) -> String {
        let strippedFragment = href.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? href
        let strippedQuery = strippedFragment.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? strippedFragment
        let trimmed = strippedQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("/") {
            return normalizePath(trimmed)
        }
        let baseDir: String
        if let slash = baseFile.lastIndex(of: "/") {
            baseDir = String(baseFile[..<slash])
        } else {
            baseDir = ""
        }
        if baseDir.isEmpty {
            return normalizePath(trimmed)
        }
        return normalizePath("\(baseDir)/\(trimmed)")
    }

    private static func locateEOCD(in tailData: Data) -> Int? {
        guard tailData.count >= 22 else { return nil }
        var cursor = tailData.count - 22
        while cursor >= 0 {
            if tailData.readLE32(at: cursor) == 0x06054B50 {
                let commentLen = Int(tailData.readLE16(at: cursor + 20))
                if cursor + 22 + commentLen == tailData.count {
                    return cursor
                }
            }
            cursor -= 1
        }
        // Fallback: accept first EOCD signature from the end if trailing bytes exist.
        cursor = tailData.count - 22
        while cursor >= 0 {
            if tailData.readLE32(at: cursor) == 0x06054B50 {
                return cursor
            }
            cursor -= 1
        }
        return nil
    }

    private static func parseZIP64Extra(
        data: Data,
        start: Int,
        end: Int,
        uncompressedSize: inout UInt64,
        compressedSize: inout UInt64,
        localOffset: inout UInt64
    ) {
        var idx = start
        while idx + 4 <= end {
            let headerID = data.readLE16(at: idx)
            let fieldSize = Int(data.readLE16(at: idx + 2))
            let fieldStart = idx + 4
            let fieldEnd = fieldStart + fieldSize
            guard fieldEnd <= end else { break }
            if headerID == 0x0001 {
                var p = fieldStart
                if uncompressedSize == 0xFFFFFFFF && p + 8 <= fieldEnd {
                    uncompressedSize = data.readLE64(at: p)
                    p += 8
                }
                if compressedSize == 0xFFFFFFFF && p + 8 <= fieldEnd {
                    compressedSize = data.readLE64(at: p)
                    p += 8
                }
                if localOffset == 0xFFFFFFFF && p + 8 <= fieldEnd {
                    localOffset = data.readLE64(at: p)
                }
                return
            }
            idx = fieldEnd
        }
    }

    private static func readExact(from handle: FileHandle, offset: UInt64, count: Int) throws -> Data {
        if count == 0 { return Data() }
        do {
            try handle.seek(toOffset: offset)
            guard let data = try handle.read(upToCount: count), data.count == count else {
                throw ImportError.parse("Unexpected end of file while reading EPUB archive.")
            }
            return data
        } catch let err as ImportError {
            throw err
        } catch {
            throw ImportError.parse("Failed to read EPUB archive: \(error.localizedDescription)")
        }
    }

    private static func rawInflate(_ input: Data, expectedSize: UInt64, path: String) throws -> Data {
        // Fast single-shot decode when expectedSize fits comfortably in memory.
        if expectedSize > 0, expectedSize <= 128 * 1024 * 1024 {
            let capacity = Int(expectedSize)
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
            if decoded == capacity {
                return dst
            }
        }

        // Streaming inflate fallback (handles empty expectedSize or size mismatches).
        return try streamInflate(input, path: path)
    }

    private static func streamInflate(_ input: Data, path: String) throws -> Data {
        let streamPtr = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
        defer { streamPtr.deallocate() }

        let initStatus = compression_stream_init(streamPtr, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB)
        guard initStatus != COMPRESSION_STATUS_ERROR else {
            throw ImportError.parse("Failed to initialize deflate decoder for \(path)")
        }
        defer { compression_stream_destroy(streamPtr) }

        let chunkSize = 64 * 1024
        var output = Data()
        var dstBuffer = [UInt8](repeating: 0, count: chunkSize)

        let result: compression_status = input.withUnsafeBytes { srcRaw in
            guard let srcBase = srcRaw.bindMemory(to: UInt8.self).baseAddress else {
                return COMPRESSION_STATUS_END
            }
            streamPtr.pointee.src_ptr = srcBase
            streamPtr.pointee.src_size = input.count

            while true {
                let status = dstBuffer.withUnsafeMutableBufferPointer { dstBuf -> compression_status in
                    streamPtr.pointee.dst_ptr = dstBuf.baseAddress!
                    streamPtr.pointee.dst_size = chunkSize
                    return compression_stream_process(streamPtr, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                }
                let produced = chunkSize - streamPtr.pointee.dst_size
                if produced > 0 {
                    output.append(contentsOf: dstBuffer[0..<produced])
                }
                if status == COMPRESSION_STATUS_END {
                    return status
                }
                if status == COMPRESSION_STATUS_ERROR {
                    return status
                }
                if produced == 0 && streamPtr.pointee.src_size == 0 {
                    return COMPRESSION_STATUS_ERROR
                }
            }
        }

        guard result == COMPRESSION_STATUS_END else {
            throw ImportError.parse("Could not decompress EPUB entry \(path)")
        }
        return output
    }

    private static func computeCRC32(_ data: Data) -> UInt32 {
        if data.isEmpty { return 0 }
        var crc = UInt(zlib.crc32(0, nil, 0))
        data.withUnsafeBytes { raw in
            guard let base = raw.bindMemory(to: Bytef.self).baseAddress else { return }
            var offset = 0
            while offset < data.count {
                let chunk = min(data.count - offset, Int(uInt.max / 2))
                crc = zlib.crc32(crc, base.advanced(by: offset), uInt(chunk))
                offset += chunk
            }
        }
        return UInt32(truncatingIfNeeded: crc)
    }
}

private extension Data {
    func readLE16(at offset: Int) -> UInt16 {
        UInt16(self[offset]) | (UInt16(self[offset + 1]) << 8)
    }

    func readLE32(at offset: Int) -> UInt32 {
        UInt32(self[offset])
            | (UInt32(self[offset + 1]) << 8)
            | (UInt32(self[offset + 2]) << 16)
            | (UInt32(self[offset + 3]) << 24)
    }

    func readLE64(at offset: Int) -> UInt64 {
        let lo = UInt64(readLE32(at: offset))
        let hi = UInt64(readLE32(at: offset + 4))
        return lo | (hi << 32)
    }
}
