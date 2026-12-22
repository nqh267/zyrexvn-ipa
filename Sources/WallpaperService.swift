import Foundation

// MARK: - Tendies package model

struct WallpaperDescriptorSource: Hashable {
    var identifier: String
    var entryPath: String
    var data: Data
}

struct TendiesPayload {
    var descriptors: [WallpaperDescriptorSource]
    var totalBytes: Int64
    var fileCount: Int
}

enum TendiesError: LocalizedError {
    case unsafeArchive
    case symlink
    case sizeLimit
    case noDescriptors
    case invalidPackage

    var errorDescription: String? {
        switch self {
        case .unsafeArchive: return L("wallpaper.error.archive")
        case .symlink: return L("wallpaper.error.symlink")
        case .sizeLimit: return L("wallpaper.error.size")
        case .noDescriptors: return L("wallpaper.error.no_descriptors")
        case .invalidPackage: return L("wallpaper.error.package")
        }
    }
}

// MARK: - Inspector

enum TendiesPackageInspector {
    static let maxPackageBytes = 96 * 1024 * 1024
    static let maxEntries = 1024

    static func inspect(fileAt url: URL) throws -> TendiesPayload {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { throw TendiesError.invalidPackage }
        let fileValues = try? url.resourceValues(forKeys: [.fileSizeKey])
        let size = fileValues?.fileSize ?? 0
        guard size <= maxPackageBytes else { throw TendiesError.sizeLimit }

        let archive: ZipArchive
        do {
            archive = try ZipArchive(url: url)
        } catch {
            throw TendiesError.invalidPackage
        }

        let entries: [ZipEntry]
        do {
            entries = try archive.entries()
        } catch {
            throw TendiesError.unsafeArchive
        }
        guard entries.count <= maxEntries else { throw TendiesError.sizeLimit }

        var descriptors: [WallpaperDescriptorSource] = []
        var total: Int64 = 0

        for entry in entries {
            let name = entry.name
            // Reject traversal and absolute paths outright.
            if name.hasPrefix("/") || name.split(separator: "/").contains("..") || name.contains("\\") {
                throw TendiesError.unsafeArchive
            }
            if name.hasSuffix("/") { continue }
            let lower = name.lowercased()
            guard lower.hasSuffix(".png") || lower.hasSuffix(".jpg")
                    || lower.hasSuffix(".jpeg") || lower.hasSuffix(".heic")
                    || lower.hasSuffix(".heif") else { continue }

            let payload: Data
            do {
                payload = try archive.extractData(for: entry)
            } catch {
                throw TendiesError.unsafeArchive
            }
            total += Int64(payload.count)
            guard total <= Int64(maxPackageBytes) else { throw TendiesError.sizeLimit }

            let identifier = (name as NSString).deletingPathExtension
                .replacingOccurrences(of: "/", with: "-")
            descriptors.append(WallpaperDescriptorSource(identifier: identifier,
                                                         entryPath: name,
                                                         data: payload))
        }

        guard !descriptors.isEmpty else { throw TendiesError.noDescriptors }
        return TendiesPayload(descriptors: descriptors, totalBytes: total, fileCount: descriptors.count)
    }
}

// MARK: - PosterBoard layout

struct WallpaperPosterLayout {
    var containerURL: URL
    var wallpapersDirectory: URL
    var collectionsDirectory: URL
    var generation: Int

    static func resolve() throws -> WallpaperPosterLayout {
        guard let container = ContainerLocator.containerURL(forBundle: "com.apple.PosterBoard") else {
            throw NSError(domain: "PosterBoard", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: L("wallpaper.error.store_unavailable")])
        }
        let library = container.appendingPathComponent("Library", isDirectory: true)
        let posterBoard = library.appendingPathComponent("PosterBoard", isDirectory: true)
        let fm = FileManager.default
        try? fm.createDirectory(at: posterBoard, withIntermediateDirectories: true)
        let wallpapers = posterBoard.appendingPathComponent("Wallpapers", isDirectory: true)
        let collections = posterBoard.appendingPathComponent("Collections", isDirectory: true)
        try? fm.createDirectory(at: wallpapers, withIntermediateDirectories: true)
        try? fm.createDirectory(at: collections, withIntermediateDirectories: true)

        var generation = 1
        if let contents = try? fm.contentsOfDirectory(atPath: posterBoard.path) {
            generation = max(1, contents.count)
        }
        return WallpaperPosterLayout(containerURL: container,
                                     wallpapersDirectory: wallpapers,
                                     collectionsDirectory: collections,
                                     generation: generation)
    }
}

// MARK: - Installer

enum WallpaperInstaller {
    static let backupFileName = "zyrex-wallpaper-receipts.json"

    static var receiptsURL: URL {
        appSupportDirectory().appendingPathComponent(backupFileName)
    }

    /// Copies every descriptor of `payload` into the PosterBoard wallpaper
    /// store and records a receipt that can be rolled back later.
    static func install(payload: TendiesPayload,
                        layout: WallpaperPosterLayout,
                        backupRoot: URL,
                        fileManager: FileManager = .default) throws -> WallpaperInstallReceipt {
        try fileManager.createDirectory(at: backupRoot, withIntermediateDirectories: true)

        var written: [WallpaperInstalledDescriptor] = []
        var rollback: [URL] = []
        do {
            for descriptor in payload.descriptors {
                let ext = (descriptor.entryPath as NSString).pathExtension.isEmpty
                    ? "png" : (descriptor.entryPath as NSString).pathExtension
                let folderName = "\(descriptor.identifier)-\(UUID().uuidString.prefix(8))"
                let folder = layout.wallpapersDirectory.appendingPathComponent(folderName, isDirectory: true)
                try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
                let file = folder.appendingPathComponent("\(descriptor.identifier).\(ext)")
                try descriptor.data.write(to: file, options: .atomic)
                written.append(WallpaperInstalledDescriptor(identifier: descriptor.identifier,
                                                            path: folder.path,
                                                            packageName: descriptor.identifier,
                                                            installedAt: Date()))
                rollback.append(folder)
            }
        } catch {
            for url in rollback { try? fileManager.removeItem(at: url) }
            throw NSError(domain: "PosterBoard", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: L("wallpaper.error.install")])
        }

        let receipt = WallpaperInstallReceipt(packageName: payload.descriptors.first?.identifier ?? "wallpaper",
                                              descriptors: written)
        var all = loadReceipts()
        all.append(receipt)
        if let data = try? JSONEncoder().encode(all) {
            try? data.write(to: receiptsURL, options: .atomic)
        }
        return receipt
    }

    static func loadReceipts() -> [WallpaperInstallReceipt] {
        guard let data = try? Data(contentsOf: receiptsURL),
              let list = try? JSONDecoder().decode([WallpaperInstallReceipt].self, from: data) else {
            return []
        }
        return list
    }

    static func removeReceipt(_ receipt: WallpaperInstallReceipt) throws {
        let fm = FileManager.default
        for descriptor in receipt.descriptors {
            let url = URL(fileURLWithPath: descriptor.path)
            if fm.fileExists(atPath: url.path) { try fm.removeItem(at: url) }
        }
        var all = loadReceipts()
        all.removeAll { $0.id == receipt.id }
        if let data = try? JSONEncoder().encode(all) {
            try? data.write(to: receiptsURL, options: .atomic)
        }
    }

    static func accessReport() -> WallpaperAccessReport {
        guard let layout = try? WallpaperPosterLayout.resolve() else {
            return WallpaperAccessReport(containerURL: nil, isWritable: false, descriptorCount: 0,
                                         message: L("wallpaper.error.store_unavailable"))
        }
        let writable = FileManager.default.isWritableFile(atPath: layout.wallpapersDirectory.path)
        let count = (try? FileManager.default.contentsOfDirectory(atPath: layout.wallpapersDirectory.path).count) ?? 0
        return WallpaperAccessReport(containerURL: layout.containerURL, isWritable: writable,
                                     descriptorCount: count,
                                     message: writable ? L("wallpaper.access_ready") : L("wallpaper.access_read_only"))
    }
}

// MARK: - Staging store

@MainActor
final class WallpaperStore: ObservableObject {
    @Published var staged: [WallpaperStagedPackage] = []
    @Published var report = WallpaperAccessReport(containerURL: nil, isWritable: false,
                                                 descriptorCount: 0, message: "")
    @Published var lastError: String?

    private let fm = FileManager.default
    private var stagingDir: URL {
        let url = appSupportDirectory().appendingPathComponent("WallpaperStaging", isDirectory: true)
        try? fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func load() {
        report = WallpaperInstaller.accessReport()
        let files = (try? fm.contentsOfDirectory(at: stagingDir,
                                                 includingPropertiesForKeys: [.fileSizeKey, .creationDateKey])) ?? []
        var result: [WallpaperStagedPackage] = []
        for url in files where url.pathExtension.lowercased() == "tendies" {
            let attrs = try? url.resourceValues(forKeys: [.fileSizeKey, .creationDateKey])
            let payload = try? TendiesPackageInspector.inspect(fileAt: url)
            result.append(WallpaperStagedPackage(id: UUID(),
                                                 name: url.deletingPathExtension().lastPathComponent,
                                                 fileURL: url,
                                                 bytes: attrs?.fileSize ?? 0,
                                                 descriptorCount: payload?.descriptors.count ?? 0,
                                                 createdAt: attrs?.creationDate ?? Date()))
        }
        staged = result.sorted { $0.createdAt > $1.createdAt }
    }

    func stage(from source: URL) throws -> WallpaperStagedPackage {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let payload = try TendiesPackageInspector.inspect(fileAt: source)
        let dest = stagingDir.appendingPathComponent(source.lastPathComponent)
        if fm.fileExists(atPath: dest.path) { try fm.removeItem(at: dest) }
        try fm.copyItem(at: source, to: dest)
        load()
        return WallpaperStagedPackage(id: UUID(),
                                      name: dest.deletingPathExtension().lastPathComponent,
                                      fileURL: dest,
                                      bytes: (try? Data(contentsOf: dest).count) ?? 0,
                                      descriptorCount: payload.descriptors.count,
                                      createdAt: Date())
    }

    func delete(_ package: WallpaperStagedPackage) {
        try? fm.removeItem(at: package.fileURL)
        staged.removeAll { $0.id == package.id }
    }
}
