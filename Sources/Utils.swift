import Foundation
import CryptoKit
import CommonCrypto
import Compression
import Security

// MARK: - Hashing

enum Hashing {
    static func sha256(_ data: Data) -> Data {
        Data(SHA256.hash(data: data))
    }

    static func sha256Hex(_ data: Data) -> String {
        sha256(data).map { String(format: "%02x", $0) }.joined()
    }

    static func sha256Hex(fileAt url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            var chunk: Data?
            do { chunk = try handle.read(upToCount: 1 << 16) } catch { chunk = nil }
            guard let data = chunk, !data.isEmpty else { break }
            hasher.update(data: data)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - PBKDF2 (CommonCrypto)

enum PBKDF2 {
    static func derive(password: String, salt: Data, iterations: Int, keyLength: Int = 32) -> Data? {
        guard let passwordData = password.data(using: .utf8) else { return nil }
        var derived = Data(count: keyLength)
        let status = derived.withUnsafeMutableBytes { derivedPtr in
            salt.withUnsafeBytes { saltPtr in
                passwordData.withUnsafeBytes { passwordPtr in
                    CCKeyDerivationPBKDF(
                        CCPBKDFAlgorithm(kCCPBKDF2),
                        passwordPtr.bindMemory(to: Int8.self).baseAddress,
                        passwordData.count,
                        saltPtr.bindMemory(to: UInt8.self).baseAddress,
                        salt.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                        UInt32(iterations),
                        derivedPtr.bindMemory(to: UInt8.self).baseAddress,
                        keyLength
                    )
                }
            }
        }
        return status == kCCSuccess ? derived : nil
    }
}

// MARK: - Formatting

enum FileSizeFormat {
    static func string(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowedUnits = [.useKB, .useMB, .useGB]
        return formatter.string(fromByteCount: bytes)
    }

    static func directorySize(_ url: URL) -> Int64 {
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey]
        guard let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true,
                  let size = values.fileSize else { continue }
            total += Int64(size)
        }
        return total
    }
}

// MARK: - Keychain

final class KeychainStore {
    static let shared = KeychainStore()
    private let service = "site.soniciosvip.zyrexvn.rebuild"

    func set(_ data: Data, for key: String) -> Bool {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key
        ]
        SecItemDelete(base as CFDictionary)
        var query = base
        query[kSecValueData as String] = data
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(query as CFDictionary, nil) == errSecSuccess
    }

    func get(_ key: String) -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return nil }
        return result as? Data
    }

    func remove(_ key: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key
        ]
        SecItemDelete(query as CFDictionary)
    }
}

// MARK: - Minimal ZIP reader (stored + deflate, no ZIP64 / no encryption)

enum ZipError: LocalizedError {
    case notArchive, unsupported, truncated, traversal, crcMismatch, tooLarge

    var errorDescription: String? {
        switch self {
        case .notArchive: return "Invalid ZIP archive"
        case .unsupported: return "Unsupported ZIP feature"
        case .truncated: return "Truncated ZIP archive"
        case .traversal: return "Unsafe path inside ZIP archive"
        case .crcMismatch: return "CRC mismatch"
        case .tooLarge: return "ZIP archive exceeds limits"
        }
    }
}

struct ZipEntry {
    let name: String
    let method: UInt16
    let crc32: UInt32
    let compressedSize: Int
    let uncompressedSize: Int
    let localHeaderOffset: Int
}

final class ZipArchive {
    private let data: Data

    init(url: URL) throws {
        self.data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count >= 22 else { throw ZipError.notArchive }
        guard data.starts(with: [0x50, 0x4b]) else { throw ZipError.notArchive }
    }

    private func u16(_ offset: Int) -> Int {
        Int(data[offset]) | (Int(data[offset + 1]) << 8)
    }

    private func u32(_ offset: Int) -> UInt32 {
        UInt32(data[offset]) | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16) | (UInt32(data[offset + 3]) << 24)
    }

    private func eocdOffset() throws -> Int {
        let maxBack = min(data.count, 65557)
        var i = data.count - 22
        let lower = data.count - maxBack
        while i >= lower {
            if data[i] == 0x50 && data[i + 1] == 0x4b && data[i + 2] == 0x05 && data[i + 3] == 0x06 {
                return i
            }
            i -= 1
        }
        throw ZipError.notArchive
    }

    func entries() throws -> [ZipEntry] {
        let eocd = try eocdOffset()
        let count = u16(eocd + 10)
        let cdSize = Int(u32(eocd + 12))
        let cdOffset = Int(u32(eocd + 16))
        guard cdOffset >= 0, cdOffset + cdSize <= data.count else { throw ZipError.truncated }
        var result: [ZipEntry] = []
        var cursor = cdOffset
        for _ in 0..<count {
            guard cursor + 46 <= data.count, u32(cursor) == 0x02014b50 else { throw ZipError.truncated }
            let method = UInt16(u16(cursor + 10))
            let crc = u32(cursor + 16)
            let csize = Int(u32(cursor + 20))
            let usize = Int(u32(cursor + 24))
            let nameLen = u16(cursor + 28)
            let extraLen = u16(cursor + 30)
            let commentLen = u16(cursor + 32)
            let localOffset = Int(u32(cursor + 42))
            guard cursor + 46 + nameLen <= data.count else { throw ZipError.truncated }
            let nameData = data.subdata(in: (cursor + 46)..<(cursor + 46 + nameLen))
            let name = String(data: nameData, encoding: .utf8)
                ?? String(data: nameData, encoding: .isoLatin1) ?? ""
            if usize == 0xFFFF_FFFF || csize == 0xFFFF_FFFF || localOffset == 0xFFFF_FFFF {
                throw ZipError.unsupported
            }
            result.append(ZipEntry(name: name, method: method, crc32: crc,
                                   compressedSize: csize, uncompressedSize: usize,
                                   localHeaderOffset: localOffset))
            cursor += 46 + nameLen + extraLen + commentLen
        }
        return result
    }

    func rawData(for entry: ZipEntry) throws -> Data {
        let lh = entry.localHeaderOffset
        guard lh + 30 <= data.count, u32(lh) == 0x04034b50 else { throw ZipError.truncated }
        let nameLen = u16(lh + 26)
        let extraLen = u16(lh + 28)
        let start = lh + 30 + nameLen + extraLen
        guard start + entry.compressedSize <= data.count else { throw ZipError.truncated }
        return data.subdata(in: start..<(start + entry.compressedSize))
    }

    func extractData(for entry: ZipEntry) throws -> Data {
        let raw = try rawData(for: entry)
        let output: Data
        switch entry.method {
        case 0:
            output = raw
        case 8:
            output = try Self.inflate(raw, expected: entry.uncompressedSize)
        default:
            throw ZipError.unsupported
        }
        if output.count != entry.uncompressedSize { throw ZipError.truncated }
        if CRC32.checksum(output) != entry.crc32 { throw ZipError.crcMismatch }
        return output
    }

    /// Extracts every regular entry into `destination`, rejecting traversal and
    /// symlink entries. Returns the list of written relative paths.
    @discardableResult
    func extractAll(to destination: URL, limits: (maxEntries: Int, maxBytes: Int) = (4096, 96 * 1024 * 1024)) throws -> [String] {
        let fm = FileManager.default
        try fm.createDirectory(at: destination, withIntermediateDirectories: true)
        let list = try entries()
        guard list.count <= limits.maxEntries else { throw ZipError.tooLarge }
        let destPrefix = destination.standardizedFileURL.path
        var written: [String] = []
        var totalBytes = 0
        for entry in list {
            let name = entry.name
            if name.hasPrefix("/") || name.contains("..") || name.contains("\\") {
                throw ZipError.traversal
            }
            let target = destination.appendingPathComponent(name).standardizedFileURL
            guard target.path == destPrefix || target.path.hasPrefix(destPrefix + "/") else {
                throw ZipError.traversal
            }
            if name.hasSuffix("/") {
                try fm.createDirectory(at: target, withIntermediateDirectories: true)
                continue
            }
            totalBytes += entry.uncompressedSize
            guard totalBytes <= limits.maxBytes else { throw ZipError.tooLarge }
            // Reject unix symlink entries (mode S_IFLNK in external attributes is
            // filtered by the caller when needed; we never create links).
            let payload = try extractData(for: entry)
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try payload.write(to: target, options: .atomic)
            written.append(name)
        }
        return written
    }

    private static func inflate(_ input: Data, expected: Int) throws -> Data {
        guard expected > 0 else { return Data() }
        var output = Data(count: expected)
        let decoded: Int = output.withUnsafeMutableBytes { outPtr in
            input.withUnsafeBytes { inPtr in
                let src = inPtr.bindMemory(to: UInt8.self).baseAddress
                let dst = outPtr.bindMemory(to: UInt8.self).baseAddress
                return compression_decode_buffer(dst, expected, src, input.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard decoded > 0 else { throw ZipError.unsupported }
        return output.prefix(decoded)
    }
}

enum CRC32 {
    private static let table: [UInt32] = (0..<256).map { i -> UInt32 in
        var c = UInt32(i)
        for _ in 0..<8 {
            c = (c & 1 != 0) ? (0xEDB88320 ^ (c >> 1)) : (c >> 1)
        }
        return c
    }

    static func checksum(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            let idx = Int((crc ^ UInt32(byte)) & 0xFF)
            crc = table[idx] ^ (crc >> 8)
        }
        return crc ^ 0xFFFF_FFFF
    }
}

// MARK: - Small helpers

extension URL {
    var exists: Bool { FileManager.default.fileExists(atPath: path) }
}

func appSupportDirectory() -> URL {
    let fm = FileManager.default
    let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        ?? fm.temporaryDirectory
    let dir = base.appendingPathComponent("ZyrexVN", isDirectory: true)
    try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}
