import Foundation
import SwiftUI

@MainActor
final class PatchProjectStore: ObservableObject {
    @Published var projects: [PatchProject] = []
    @Published var installed: [InstalledItem] = []
    @Published var offlineCatalog: OfflinePatchCatalog?
    @Published var lastError: String?
    @Published var isLoading = false

    private let fm = FileManager.default
    private let workspaceDir: URL
    private let packagesDir: URL

    init() {
        let root = appSupportDirectory()
        workspaceDir = root.appendingPathComponent("PatchWorkspace", isDirectory: true)
        packagesDir = root.appendingPathComponent("PatchPackages", isDirectory: true)
        try? fm.createDirectory(at: workspaceDir, withIntermediateDirectories: true)
        try? fm.createDirectory(at: packagesDir, withIntermediateDirectories: true)
    }

    // MARK: Loading

    func load() {
        isLoading = true
        defer { isLoading = false }
        loadProjects()
        refreshOfflineCatalog()
        loadInstalledPackages()
    }

    private func loadProjects() {
        guard let dirs = try? fm.contentsOfDirectory(at: workspaceDir,
                                                     includingPropertiesForKeys: nil) else { return }
        var loaded: [PatchProject] = []
        for dir in dirs where dir.hasDirectoryPath {
            let file = dir.appendingPathComponent("project.json")
            guard let data = try? Data(contentsOf: file),
                  let project = try? JSONDecoder().decode(PatchProject.self, from: data) else { continue }
            loaded.append(project)
        }
        projects = loaded.sorted { $0.createdAt > $1.createdAt }
    }

    // MARK: Offline catalog (bundle/OfflinePatches/manifest.json)

    func refreshOfflineCatalog() {
        guard let manifestURL = Bundle.main.url(forResource: "manifest", withExtension: "json",
                                                subdirectory: "OfflinePatches") else {
            // Theos copies Resources/* flat by default: fall back to bundle root.
            if let rootURL = Bundle.main.url(forResource: "manifest", withExtension: "json") {
                decodeCatalog(at: rootURL)
            }
            return
        }
        decodeCatalog(at: manifestURL)
    }

    private func decodeCatalog(at url: URL) {
        guard let data = try? Data(contentsOf: url),
              let catalog = try? JSONDecoder().decode(OfflinePatchCatalog.self, from: data) else {
            return
        }
        offlineCatalog = catalog
        if catalog.autoImported { autoImportOfflinePackages(catalog) }
    }

    private func autoImportOfflinePackages(_ catalog: OfflinePatchCatalog) {
        for ref in catalog.files {
            guard let src = offlinePatchURL(ref.file) else { continue }
            let dst = packagesDir.appendingPathComponent(ref.file)
            if dst.exists { continue }
            try? fm.copyItem(at: src, to: dst)
        }
    }

    func offlinePatchURL(_ fileName: String) -> URL? {
        Bundle.main.url(forResource: fileName, withExtension: nil, subdirectory: "OfflinePatches")
            ?? Bundle.main.url(forResource: fileName, withExtension: nil)
    }

    // MARK: Installed packages

    func loadInstalledPackages() {
        var items: [InstalledItem] = []
        let files = (try? fm.contentsOfDirectory(at: packagesDir,
                                                 includingPropertiesForKeys: [.fileSizeKey])) ?? []
        for url in files where url.pathExtension == "3105" {
            guard let values = try? url.resourceValues(forKeys: [.fileSizeKey]),
                  let size = values.fileSize else { continue }
            var name = url.deletingPathExtension().lastPathComponent
            var protected = false
            if let envelope = try? PatchPackageCodec.readEnvelope(fileAt: url) {
                protected = envelope.isPasswordProtected
                if let meta = offlineCatalog?.files.first(where: { $0.file == url.lastPathComponent }) {
                    name = meta.name
                }
            }
            items.append(InstalledItem(id: UUID(), name: name, kind: .patch, fileURL: url,
                                       bytes: size, sha256: Hashing.sha256Hex(fileAt: url) ?? "",
                                       isPasswordProtected: protected))
        }
        // The bundled OfflinePatches directory is also part of "installed".
        if let catalog = offlineCatalog {
            for ref in catalog.files {
                if items.contains(where: { $0.fileURL.lastPathComponent == ref.file }) { continue }
                guard let url = offlinePatchURL(ref.file) else { continue }
                let envProtected = (try? PatchPackageCodec.readEnvelope(fileAt: url))?.isPasswordProtected ?? false
                items.append(InstalledItem(id: UUID(), name: ref.name, kind: .patch, fileURL: url,
                                           bytes: ref.bytes, sha256: ref.sha256,
                                           isPasswordProtected: ref.isPasswordProtected ?? envProtected))
            }
        }
        installed = items.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    // MARK: Import / export

    @discardableResult
    func importPackage(from source: URL, password: String?, isPrivate: Bool = false) throws -> PatchProject {
        let isScoped = source.startAccessingSecurityScopedResource()
        defer { if isScoped { source.stopAccessingSecurityScopedResource() } }

        let data = try Data(contentsOf: source)
        guard data.count <= PatchPackageCodec.maxPackageBytes else { throw PatchPackageError.sizeLimit }
        let (envelope, workspace) = try PatchPackageCodec.decode(data: data, password: password)

        let project = PatchProject(
            id: envelope.packageID,
            name: workspace.name,
            author: workspace.author,
            targetBundle: workspace.targetBundle,
            rules: workspace.rules,
            isPrivate: isPrivate,
            isPasswordProtected: envelope.isPasswordProtected,
            passwordSalt: envelope.kdfSalt,
            passwordIterations: envelope.kdfIterations,
            wrappedContentKey: envelope.wrappedContentKey,
            publicContentKey: envelope.publicContentKey,
            keyFingerprint: envelope.keyFingerprint
        )
        guard PatchPackageCodec.validate(project: project) else { throw PatchPackageError.invalidProject }
        try save(project: project)

        let dest = packagesDir.appendingPathComponent(source.lastPathComponent)
        if !dest.exists { try? data.write(to: dest, options: .atomic) }
        loadInstalledPackages()

        // Cache the content key for a successful unlock on this device only.
        if let key = try? PatchPackageCodec.unlockKey(envelope: envelope, password: password) {
            let keyData = key.withUnsafeBytes { Data($0) }
            _ = KeychainStore.shared.set(keyData, for: "package-key-\(project.id.uuidString)")
        }
        return project
    }

    func export(project: PatchProject, password: String?) throws -> URL {
        let existingKey: Data?
        if let cached = KeychainStore.shared.get("package-key-\(project.id.uuidString)"),
           cached.count == 32 {
            existingKey = cached
        } else if let pub = project.publicContentKey, pub.count == 32 {
            existingKey = pub
        } else {
            existingKey = nil
        }
        let data = try PatchPackageCodec.encode(project: project,
                                                password: project.isPasswordProtected ? password : nil,
                                                isPrivate: project.isPrivate,
                                                existingContentKey: existingKey)
        let url = fm.temporaryDirectory.appendingPathComponent("\(safeFileName(project.name)).3105")
        try data.write(to: url, options: .atomic)
        return url
    }

    // MARK: CRUD

    func save(project: PatchProject) throws {
        let dir = workspaceDir.appendingPathComponent(project.id.uuidString, isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(project)
        try data.write(to: dir.appendingPathComponent("project.json"), options: .atomic)
        if let idx = projects.firstIndex(where: { $0.id == project.id }) {
            projects[idx] = project
        } else {
            projects.insert(project, at: 0)
        }
    }

    func create(name: String, author: String, targetBundle: String,
                isPrivate: Bool, isPasswordProtected: Bool) throws -> PatchProject {
        guard !name.trimmingCharacters(in: .whitespaces).isEmpty,
              !author.trimmingCharacters(in: .whitespaces).isEmpty,
              PatchPackageCodec.isValidBundleIdentifier(targetBundle),
              !(isPrivate && !isPasswordProtected) else {
            throw PatchPackageError.invalidProject
        }
        let project = PatchProject(name: name, author: author, targetBundle: targetBundle,
                                   rules: [], isPrivate: isPrivate,
                                   isPasswordProtected: isPasswordProtected)
        try save(project: project)
        return project
    }

    func delete(project: PatchProject) {
        let dir = workspaceDir.appendingPathComponent(project.id.uuidString, isDirectory: true)
        try? fm.removeItem(at: dir)
        KeychainStore.shared.remove("package-key-\(project.id.uuidString)")
        projects.removeAll { $0.id == project.id }
    }

    func delete(installedItem: InstalledItem) {
        guard installedItem.fileURL.path.hasPrefix(packagesDir.path) else { return }
        try? fm.removeItem(at: installedItem.fileURL)
        loadInstalledPackages()
    }

    func unlock(project: PatchProject, password: String) throws -> Data {
        let cachedKey = KeychainStore.shared.get("package-key-\(project.id.uuidString)")
        let envelope = PatchEnvelope(
            schemaVersion: PatchPackageCodec.latestSchemaVersion,
            keyAADVersion: PatchPackageCodec.currentAADVersion,
            packageID: project.id,
            isPasswordProtected: project.isPasswordProtected,
            kdfSalt: project.passwordSalt,
            kdfIterations: project.passwordIterations,
            wrappedContentKey: project.wrappedContentKey,
            publicContentKey: project.publicContentKey,
            keyFingerprint: project.keyFingerprint,
            encryptedPayload: Data()
        )
        if let cached = cachedKey {
            return cached
        }
        let key = try PatchPackageCodec.unlockKey(envelope: envelope, password: password)
        let keyData = key.withUnsafeBytes { Data($0) }
        guard KeychainStore.shared.set(keyData, for: "package-key-\(project.id.uuidString)") else {
            throw PatchPackageError.keychain
        }
        return keyData
    }

    // MARK: Workspace files

    func workspaceDirectory(for project: PatchProject) -> URL {
        let dir = workspaceDir.appendingPathComponent(project.id.uuidString, isDirectory: true)
        let workspace = dir.appendingPathComponent("workspace", isDirectory: true)
        try? fm.createDirectory(at: workspace, withIntermediateDirectories: true)
        return workspace
    }

    func setReplacement(project: PatchProject, rule: PatchRule, fileURL: URL) throws -> PatchProject {
        let scoped = fileURL.startAccessingSecurityScopedResource()
        defer { if scoped { fileURL.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: fileURL)
        guard data.count <= PatchPackageCodec.maxReplacementBytes else { throw PatchPackageError.sizeLimit }
        var updatedRule = rule
        updatedRule.replacementData = data
        updatedRule.replacementFileName = fileURL.lastPathComponent

        var updated = project
        if let idx = updated.rules.firstIndex(where: { $0.id == rule.id }) {
            updated.rules[idx] = updatedRule
        } else {
            updated.rules.append(updatedRule)
        }
        try validateProject(updated)
        try save(project: updated)
        return updated
    }

    private func validateProject(_ project: PatchProject) throws {
        guard PatchPackageCodec.isValidBundleIdentifier(project.targetBundle) else {
            throw PatchPackageError.invalidBundle
        }
        var seen = Set<String>()
        for rule in project.rules {
            guard PatchPackageCodec.isValidBundleIdentifier(rule.bundleIdentifier) else {
                throw PatchPackageError.invalidBundle
            }
            guard PatchPackageCodec.isSafeRelativePath(rule.relativePath) else {
                throw PatchPackageError.unsafePath
            }
            let key = rule.bundleIdentifier + "|" + rule.relativePath
            if seen.contains(key) { throw PatchPackageError.duplicateTarget }
            seen.insert(key)
        }
    }

    private func safeFileName(_ name: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_ "))
        return String(name.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" })
            .replacingOccurrences(of: " ", with: "_")
    }
}
