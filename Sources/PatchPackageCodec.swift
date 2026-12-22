import Foundation
import CryptoKit

// MARK: - Package errors

enum PatchPackageError: LocalizedError {
    case unsupportedFormat
    case unsupportedVersion
    case sizeLimit
    case wrongPassword
    case passwordOrCorrupt
    case keychain
    case privatePasswordRequired
    case replacementRequired
    case invalidBundle
    case unsafePath
    case duplicateTarget
    case invalidProject

    var errorDescription: String? {
        switch self {
        case .unsupportedFormat: return L("patch.error.unsupported_format")
        case .unsupportedVersion: return L("patch.error.unsupported_version")
        case .sizeLimit: return L("patch.error.size_limit")
        case .wrongPassword: return L("patch.error.wrong_password")
        case .passwordOrCorrupt: return L("patch.error.password_or_corrupt")
        case .keychain: return L("patch.error.keychain")
        case .privatePasswordRequired: return L("patch.error.private_password")
        case .replacementRequired: return L("patch.error.replacement_required")
        case .invalidBundle: return L("patch.error.invalid_bundle")
        case .unsafePath: return L("patch.error.unsafe_path")
        case .duplicateTarget: return L("patch.error.duplicate_target")
        case .invalidProject: return L("patch.error.invalid_project")
        }
    }
}

// MARK: - Envelope (matches the on-disk schema of .3105 packages)

struct PatchEnvelope: Codable {
    var schemaVersion: Int
    var keyAADVersion: Int?
    var packageID: UUID
    var isPasswordProtected: Bool
    var kdfSalt: Data?
    var kdfIterations: Int?
    var wrappedContentKey: Data?
    var publicContentKey: Data?
    var keyFingerprint: Data
    var encryptedPayload: Data

    enum CodingKeys: String, CodingKey {
        case schemaVersion, keyAADVersion, packageID, isPasswordProtected
        case kdfSalt, kdfIterations, wrappedContentKey, publicContentKey
        case keyFingerprint, encryptedPayload
    }
}

// MARK: - Codec

enum PatchPackageCodec {
    /// File header observed in the original package: ASCII "3105PATCH" + NUL, then a binary plist.
    static let magic = Data("3105PATCH".utf8) + Data([0x00])
    static let latestSchemaVersion = 9
    static let minimumSchemaVersion = 1
    static let maxPackageBytes = 128 * 1024 * 1024
    static let maxReplacementBytes = 64 * 1024 * 1024
    static let defaultIterations = 210_000
    static let currentAADVersion = 2

    // MARK: Encode

    static func encode(project: PatchProject,
                       password: String?,
                       isPrivate: Bool,
                       existingContentKey: Data? = nil) throws -> Data {
        guard validate(project: project) else { throw PatchPackageError.invalidProject }
        if isPrivate && (password ?? "").isEmpty { throw PatchPackageError.privatePasswordRequired }

        let contentKeyData: Data
        if let existing = existingContentKey, existing.count == 32 {
            contentKeyData = existing
        } else {
            contentKeyData = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        }
        let contentKey = SymmetricKey(data: contentKeyData)
        let aad = aadData(for: project.id, version: currentAADVersion)

        let workspace = PatchWorkspace(name: project.name, author: project.author,
                                       targetBundle: project.targetBundle, rules: project.rules)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let plaintext = try encoder.encode(workspace)

        let sealedPayload = try AES.GCM.seal(plaintext, using: contentKey, authenticating: aad)
        guard let encryptedPayload = sealedPayload.combined else { throw PatchPackageError.unsupportedFormat }

        var envelope = PatchEnvelope(
            schemaVersion: latestSchemaVersion,
            keyAADVersion: currentAADVersion,
            packageID: project.id,
            isPasswordProtected: false,
            kdfSalt: nil,
            kdfIterations: nil,
            wrappedContentKey: nil,
            publicContentKey: contentKeyData,
            keyFingerprint: Hashing.sha256(contentKeyData),
            encryptedPayload: encryptedPayload
        )

        if let password = password, !password.isEmpty {
            let salt = Data((0..<16).map { _ in UInt8.random(in: 0...255) })
            let iterations = defaultIterations
            guard let kekData = PBKDF2.derive(password: password, salt: salt,
                                              iterations: iterations, keyLength: 32) else {
                throw PatchPackageError.keychain
            }
            let kek = SymmetricKey(data: kekData)
            let wrapped = try AES.GCM.seal(contentKeyData, using: kek, authenticating: aad)
            envelope.isPasswordProtected = true
            envelope.kdfSalt = salt
            envelope.kdfIterations = iterations
            envelope.wrappedContentKey = wrapped.combined
            // Password protected packages must not expose the raw content key.
            envelope.publicContentKey = nil
        }

        let plist = try PropertyListEncoder().encode(envelope)
        guard magic.count + plist.count <= maxPackageBytes else { throw PatchPackageError.sizeLimit }
        return magic + plist
    }

    // MARK: Inspect (no decryption)

    static func readEnvelope(from data: Data) throws -> PatchEnvelope {
        guard data.count > magic.count + 8 else { throw PatchPackageError.unsupportedFormat }
        guard data.prefix(magic.count) == magic else { throw PatchPackageError.unsupportedFormat }
        let body = data.advanced(by: magic.count)
        guard let envelope = try? PropertyListDecoder().decode(PatchEnvelope.self, from: body) else {
            throw PatchPackageError.unsupportedFormat
        }
        guard envelope.schemaVersion >= minimumSchemaVersion,
              envelope.schemaVersion <= latestSchemaVersion else {
            throw PatchPackageError.unsupportedVersion
        }
        return envelope
    }

    static func readEnvelope(fileAt url: URL) throws -> PatchEnvelope {
        let data = try Data(contentsOf: url)
        return try readEnvelope(from: data)
    }

    // MARK: Decode

    static func decode(data: Data, password: String? = nil) throws -> (envelope: PatchEnvelope, workspace: PatchWorkspace) {
        let envelope = try readEnvelope(from: data)
        let contentKey = try unlockKey(envelope: envelope, password: password)
        let workspace = try decryptWorkspace(envelope: envelope, contentKey: contentKey)
        return (envelope, workspace)
    }

    /// Resolves the content key:
    /// 1. publicContentKey (not password protected)
    /// 2. wrappedContentKey unwrapped with PBKDF2(password)
    static func unlockKey(envelope: PatchEnvelope, password: String?) throws -> SymmetricKey {
        if let publicKey = envelope.publicContentKey, publicKey.count == 32 {
            return SymmetricKey(data: publicKey)
        }
        guard let wrapped = envelope.wrappedContentKey,
              let salt = envelope.kdfSalt,
              let iterations = envelope.kdfIterations else {
            throw PatchPackageError.passwordOrCorrupt
        }
        guard let password = password, !password.isEmpty else {
            throw PatchPackageError.wrongPassword
        }
        guard let kekData = PBKDF2.derive(password: password, salt: salt,
                                          iterations: iterations, keyLength: 32) else {
            throw PatchPackageError.keychain
        }
        let aad = aadData(for: envelope.packageID, version: envelope.keyAADVersion)
        do {
            let box = try AES.GCM.SealedBox(combined: wrapped)
            let keyData = try AES.GCM.open(box, using: SymmetricKey(data: kekData), authenticating: aad)
            guard keyData.count == 32 else { throw PatchPackageError.passwordOrCorrupt }
            return SymmetricKey(data: keyData)
        } catch {
            throw PatchPackageError.wrongPassword
        }
    }

    static func decryptWorkspace(envelope: PatchEnvelope, contentKey: SymmetricKey) throws -> PatchWorkspace {
        let aad = aadData(for: envelope.packageID, version: envelope.keyAADVersion)
        do {
            let box = try AES.GCM.SealedBox(combined: envelope.encryptedPayload)
            let plaintext = try AES.GCM.open(box, using: contentKey, authenticating: aad)
            let keyData = contentKey.withUnsafeBytes { Data($0) }
            guard Hashing.sha256(keyData) == envelope.keyFingerprint || envelope.keyFingerprint.isEmpty else {
                throw PatchPackageError.passwordOrCorrupt
            }
            return try JSONDecoder().decode(PatchWorkspace.self, from: plaintext)
        } catch let error as PatchPackageError {
            throw error
        } catch {
            throw PatchPackageError.passwordOrCorrupt
        }
    }

    // MARK: Validation

    static func validate(project: PatchProject) -> Bool {
        guard !project.name.trimmingCharacters(in: .whitespaces).isEmpty,
              !project.author.trimmingCharacters(in: .whitespaces).isEmpty else { return false }
        guard isValidBundleIdentifier(project.targetBundle) else { return false }
        var seen = Set<String>()
        for rule in project.rules {
            guard isValidBundleIdentifier(rule.bundleIdentifier) else { return false }
            guard isSafeRelativePath(rule.relativePath) else { return false }
            guard !rule.replacementData.isEmpty,
                  rule.replacementData.count <= maxReplacementBytes else { return false }
            let key = rule.bundleIdentifier + "|" + rule.relativePath
            if seen.contains(key) { return false }
            seen.insert(key)
        }
        return !project.rules.isEmpty
    }

    static func isValidBundleIdentifier(_ value: String) -> Bool {
        let pattern = "^[A-Za-z0-9-]+(\\.[A-Za-z0-9-]+)+$"
        guard value.range(of: pattern, options: .regularExpression) != nil else { return false }
        // Container UUIDs are never valid bundle identifiers for a patch target.
        if UUID(uuidString: value) != nil { return false }
        return true
    }

    static func isSafeRelativePath(_ path: String) -> Bool {
        guard !path.isEmpty, !path.hasPrefix("/") else { return false }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        for part in parts {
            if part.isEmpty || part == "." || part == ".." { return false }
        }
        if path.contains("\\") || path.contains("\0") { return false }
        return true
    }

    static func aadData(for packageID: UUID, version: Int?) -> Data? {
        guard let version = version, version >= 2 else { return nil }
        return Data((packageID.uuidString + ":\(version)").utf8)
    }
}
