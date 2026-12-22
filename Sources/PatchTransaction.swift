import Foundation

enum PatchTransactionError: LocalizedError {
    case appUnavailable(String)
    case alreadyApplied
    case noActiveReceipt
    case unsafePath(String)
    case symlink(String)
    case targetOccupied(String)
    case applyFailed
    case restoreFailed
    case restoreTargetsChanged([String])
    case resetFailed

    var errorDescription: String? {
        switch self {
        case .appUnavailable(let bundle): return L("patch.error.app_unavailable", bundle)
        case .alreadyApplied: return L("patch.error.already_applied")
        case .noActiveReceipt: return L("patch.error.reset")
        case .unsafePath: return L("patch.error.unsafe_path")
        case .symlink: return L("patch.error.symlink")
        case .targetOccupied(let path): return L("patch.error.target_occupied", path)
        case .applyFailed: return L("patch.error.apply")
        case .restoreFailed: return L("patch.error.restore")
        case .restoreTargetsChanged(let paths): return L("patch.error.restore_targets_changed", paths.joined(separator: "\n"))
        case .resetFailed: return L("patch.error.reset")
        }
    }
}

struct PatchJournalEntry: Codable, Hashable {
    var ruleID: UUID
    var bundleIdentifier: String
    var relativePath: String
    var targetPath: String
    var backupPath: String?
    var createdNew: Bool
}

struct PatchTransactionReceipt: Codable, Identifiable {
    var id: UUID = UUID()
    var projectID: UUID
    var journalURL: URL
    var appliedAt: Date = Date()
    var entries: [PatchJournalEntry]
}

enum PatchTransaction {
    static let lock = NSRecursiveLock()

    static var backupsRoot: URL {
        let url = appSupportDirectory().appendingPathComponent("PatchBackups", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static var receiptsRoot: URL {
        let url = appSupportDirectory().appendingPathComponent("PatchReceipts", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    // MARK: Receipts

    static func receiptURL(for projectID: UUID) -> URL {
        receiptsRoot.appendingPathComponent("\(projectID.uuidString).json")
    }

    static func activeReceipt(for projectID: UUID) -> PatchTransactionReceipt? {
        let url = receiptURL(for: projectID)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(PatchTransactionReceipt.self, from: data)
    }

    static func isApplied(projectID: UUID) -> Bool {
        activeReceipt(for: projectID) != nil
    }

    // MARK: Path safety

    /// Rejects absolute paths, "..", and any symlink in the ancestor chain.
    static func resolveTarget(relativePath: String, containerRoot: URL) throws -> URL {
        guard PatchPackageCodec.isSafeRelativePath(relativePath) else {
            throw PatchTransactionError.unsafePath(relativePath)
        }
        let rootPath = containerRoot.standardizedFileURL.path
        let target = containerRoot.appendingPathComponent(relativePath).standardizedFileURL
        guard target.path.hasPrefix(rootPath + "/") else {
            throw PatchTransactionError.unsafePath(relativePath)
        }
        let fm = FileManager.default
        var cursor = containerRoot
        for component in relativePath.split(separator: "/") {
            cursor.appendPathComponent(String(component))
            if fm.fileExists(atPath: cursor.path) {
                let attrs = try? fm.attributesOfItem(atPath: cursor.path)
                if (attrs?[.type] as? FileAttributeType) == .typeSymbolicLink {
                    throw PatchTransactionError.symlink(relativePath)
                }
            }
        }
        return target
    }

    // MARK: Apply

    @discardableResult
    static func apply(project: PatchProject, rules: [PatchRule], containerRoot: URL? = nil) throws -> PatchTransactionReceipt {
        lock.lock()
        defer { lock.unlock() }

        guard activeReceipt(for: project.id) == nil else { throw PatchTransactionError.alreadyApplied }
        guard let root = containerRoot ?? ContainerLocator.containerURL(forBundle: project.targetBundle) else {
            throw PatchTransactionError.appUnavailable(project.targetBundle)
        }
        let fm = FileManager.default
        let projectBackupDir = backupsRoot.appendingPathComponent(project.id.uuidString, isDirectory: true)
        try fm.createDirectory(at: projectBackupDir, withIntermediateDirectories: true)

        var seen = Set<String>()
        var entries: [PatchJournalEntry] = []
        var plannedWrites: [(URL, Data)] = []

        // 1. Validate every rule before touching disk.
        for rule in rules {
            guard PatchPackageCodec.isValidBundleIdentifier(rule.bundleIdentifier),
                  rule.bundleIdentifier == project.targetBundle else {
                throw PatchTransactionError.unsafePath(rule.relativePath)
            }
            let target = try resolveTarget(relativePath: rule.relativePath, containerRoot: root)
            let key = target.path
            if seen.contains(key) { throw PatchTransactionError.unsafePath(rule.relativePath) }
            seen.insert(key)
            plannedWrites.append((target, rule.replacementData))
            entries.append(PatchJournalEntry(ruleID: rule.id,
                                             bundleIdentifier: rule.bundleIdentifier,
                                             relativePath: rule.relativePath,
                                             targetPath: target.path,
                                             backupPath: nil,
                                             createdNew: !fm.fileExists(atPath: target.path)))
        }

        // 2. Backup existing files.
        var backedUp: [Int: String] = [:]
        for (index, write) in plannedWrites.enumerated() {
            let target = write.0
            guard fm.fileExists(atPath: target.path) else { continue }
            var isDir: ObjCBool = false
            fm.fileExists(atPath: target.path, isDirectory: &isDir)
            if isDir.boolValue { throw PatchTransactionError.applyFailed }
            let backup = projectBackupDir.appendingPathComponent(entries[index].ruleID.uuidString + ".bak")
            do {
                if fm.fileExists(atPath: backup.path) { try fm.removeItem(at: backup) }
                try fm.copyItem(at: target, to: backup)
                backedUp[index] = backup.path
                entries[index].backupPath = backup.path
            } catch {
                throw PatchTransactionError.applyFailed
            }
        }

        // 3. Write replacements. Any failure rolls the whole transaction back.
        do {
            for (index, write) in plannedWrites.enumerated() {
                let parent = write.0.deletingLastPathComponent()
                try fm.createDirectory(at: parent, withIntermediateDirectories: true)
                try write.1.write(to: write.0, options: .atomic)
                _ = index
            }
        } catch {
            rollback(plannedWrites: plannedWrites, entries: entries, backedUp: backedUp)
            throw PatchTransactionError.applyFailed
        }

        let receipt = PatchTransactionReceipt(projectID: project.id,
                                              journalURL: projectBackupDir,
                                              entries: entries)
        do {
            let data = try JSONEncoder().encode(receipt)
            try data.write(to: receiptURL(for: project.id), options: .atomic)
        } catch {
            rollback(plannedWrites: plannedWrites, entries: entries, backedUp: backedUp)
            throw PatchTransactionError.applyFailed
        }
        return receipt
    }

    private static func rollback(plannedWrites: [(URL, Data)],
                                 entries: [PatchJournalEntry],
                                 backedUp: [Int: String]) {
        let fm = FileManager.default
        for (index, write) in plannedWrites.enumerated() {
            let target = write.0
            if let backupPath = backedUp[index] {
                try? fm.removeItem(at: target)
                try? fm.copyItem(atPath: backupPath, toPath: target.path)
            } else {
                try? fm.removeItem(at: target)
            }
        }
    }

    // MARK: Restore

    static func restore(projectID: UUID, force: Bool = false) throws {
        lock.lock()
        defer { lock.unlock() }

        guard let receipt = activeReceipt(for: projectID) else {
            throw PatchTransactionError.noActiveReceipt
        }
        let fm = FileManager.default

        if !force {
            var changed: [String] = []
            for entry in receipt.entries {
                let target = URL(fileURLWithPath: entry.targetPath)
                guard let backupPath = entry.backupPath,
                      let original = try? Data(contentsOf: URL(fileURLWithPath: backupPath)),
                      let current = try? Data(contentsOf: target) else { continue }
                if original != current { changed.append(entry.relativePath) }
            }
            if !changed.isEmpty {
                throw PatchTransactionError.restoreTargetsChanged(changed)
            }
        }

        for entry in receipt.entries.reversed() {
            let target = URL(fileURLWithPath: entry.targetPath)
            do {
                if let backupPath = entry.backupPath, fm.fileExists(atPath: backupPath) {
                    if fm.fileExists(atPath: target.path) { try fm.removeItem(at: target) }
                    try fm.copyItem(atPath: backupPath, toPath: target.path)
                    try? fm.removeItem(atPath: backupPath)
                } else if entry.createdNew {
                    if fm.fileExists(atPath: target.path) { try fm.removeItem(at: target) }
                } else if fm.fileExists(atPath: target.path) {
                    try fm.removeItem(at: target)
                }
            } catch {
                throw PatchTransactionError.restoreFailed
            }
        }
        try? fm.removeItem(at: receipt.journalURL)
        try? fm.removeItem(at: receiptURL(for: projectID))
    }

    // MARK: Reset (rewrite package contents without touching backups)

    static func reset(project: PatchProject, rules: [PatchRule]) throws {
        lock.lock()
        defer { lock.unlock() }

        guard let receipt = activeReceipt(for: project.id) else {
            throw PatchTransactionError.noActiveReceipt
        }
        let fm = FileManager.default
        let root = ContainerLocator.containerURL(forBundle: project.targetBundle)
            ?? URL(fileURLWithPath: "/")
        do {
            for rule in rules {
                guard let entry = receipt.entries.first(where: { $0.ruleID == rule.id }) else { continue }
                let target = try resolveTarget(relativePath: rule.relativePath, containerRoot: root)
                _ = entry
                try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try rule.replacementData.write(to: target, options: .atomic)
            }
        } catch {
            throw PatchTransactionError.resetFailed
        }
    }
}
