import Foundation
import SwiftUI

// MARK: - Localization helper

func L(_ key: String, _ args: CVarArg...) -> String {
    let format = NSLocalizedString(key, comment: "")
    if args.isEmpty { return format }
    return String(format: format, arguments: args)
}

// MARK: - Navigation

enum AppSection: String, CaseIterable, Identifiable {
    case home, explore, patches, files, wallpapers, cleaner, settings
    var id: String { rawValue }

    var titleKey: String {
        switch self {
        case .home: return "tab.home"
        case .explore: return "tab.explore"
        case .patches: return "tab.patches"
        case .files: return "tab.files"
        case .wallpapers: return "tab.wallpapers"
        case .cleaner: return "tab.cleaner"
        case .settings: return "settings.title"
        }
    }

    var symbol: String {
        switch self {
        case .home: return "house.fill"
        case .explore: return "safari.fill"
        case .patches: return "square.stack.3d.up.fill"
        case .files: return "folder.fill"
        case .wallpapers: return "photo.on.rectangle.angled"
        case .cleaner: return "trash.fill"
        case .settings: return "gearshape.fill"
        }
    }
}

// MARK: - Session state

enum ExploitState: Equatable {
    case idle
    case requesting
    case ready
    case failed(String)

    var isReady: Bool { self == .ready }
}

struct SessionLogEntry: Identifiable {
    let id = UUID()
    let date: Date
    let message: String
}

// MARK: - Offline patch catalog (bundled OfflinePatches/manifest.json)

struct OfflinePatchCatalog: Codable {
    var version: Int
    var mode: String
    var autoImported: Bool
    var files: [OfflinePatchFileRef]
}

struct OfflinePatchFileRef: Codable, Identifiable, Hashable {
    var id: String
    var name: String
    var file: String
    var bytes: Int
    var sha256: String
    var isPasswordProtected: Bool?
}

// MARK: - Patch projects (.3105)

struct PatchRule: Codable, Identifiable, Hashable {
    var id: UUID = UUID()
    /// Bundle identifier of the target app (never a container UUID, never a path).
    var bundleIdentifier: String
    /// Relative destination inside the app's data container, e.g. "Documents/xxx.json".
    var relativePath: String
    /// Replacement file content captured from the workspace.
    var replacementData: Data
    var replacementFileName: String
    var isPrivateHidden: Bool = false
}

struct PatchWorkspace: Codable {
    var name: String
    var author: String
    var targetBundle: String
    var rules: [PatchRule]
}

struct PatchProject: Codable, Identifiable, Hashable {
    var id: UUID = UUID()
    var name: String
    var author: String
    var targetBundle: String
    var rules: [PatchRule]
    var isPrivate: Bool = false
    var isPasswordProtected: Bool = false
    var createdAt: Date = Date()
    var version: String = "1.0"

    // Envelope keys (mirrors PatchPackageCodec.Envelope)
    var passwordSalt: Data?
    var passwordIterations: Int?
    var wrappedContentKey: Data?
    var publicContentKey: Data?
    var keyFingerprint: Data = Data()

    var isLegacyV1: Bool = false

    /// Non-password packages remember the content key in Keychain per device so
    /// the user is never asked again; the password itself is never persisted.
    var isLocked: Bool {
        isPasswordProtected && wrappedContentKey != nil && publicContentKey == nil
    }

    static func == (lhs: PatchProject, rhs: PatchProject) -> Bool {
        lhs.id == rhs.id && lhs.rules == rhs.rules && lhs.name == rhs.name
            && lhs.targetBundle == rhs.targetBundle && lhs.author == rhs.author
    }

    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

// MARK: - Installed packages shown in "Đã cài"

enum InstalledKind: String, Codable {
    case patch
    case wallpaper

    var labelKey: String {
        switch self {
        case .patch: return "installed.kind.patch"
        case .wallpaper: return "installed.kind.wallpaper"
        }
    }
}

struct InstalledItem: Identifiable, Hashable {
    let id: UUID
    var name: String
    var kind: InstalledKind
    var fileURL: URL
    var bytes: Int
    var sha256: String
    var isPasswordProtected: Bool
}

// MARK: - Remote repositories

struct RepositorySource: Codable, Identifiable, Hashable {
    var id: UUID = UUID()
    var url: URL
    var name: String = ""
    var isEnabled: Bool = true
    var lastRefreshed: Date?
}

struct RepositoryPackage: Codable, Identifiable, Hashable {
    var id: String
    var packageID: UUID?
    var name: String
    var version: String
    var author: String
    var description: String
    var category: String
    var tags: [String]
    var targetBundles: [String]
    var minOS: String?
    var maxOS: String?
    var downloadURL: URL
    var sha256: String
    var size: Int
    var publishedAt: Date?
    var previews: [URL]
    var changelog: String?

    var idString: String { id }
}

struct RepositoryManifest: Codable {
    var schemaVersion: Int
    var name: String?
    var author: String?
    var packages: [RepositoryPackage]
}

struct RemoteAppCatalog: Codable {
    var version: Int?
    var items: [OnlineFileItem]
}

struct OnlineFileItem: Codable, Identifiable, Hashable {
    var id: String
    var name: String
    var url: URL
    var kind: String
    var size: Int?
    var sha256: String?
}

// MARK: - Device / container info

struct AppContainerInfo: Identifiable, Hashable {
    var id: String { bundleIdentifier }
    var bundleIdentifier: String
    var displayName: String
    var version: String
    var dataContainerURL: URL
    var bundleURL: URL
}

enum CleanerItemKind {
    case caches, tmp
}

struct CleanerAppRecord: Identifiable, Hashable {
    var id: String { bundleIdentifier }
    var bundleIdentifier: String
    var displayName: String
    var cachesBytes: Int64
    var tmpBytes: Int64
    var cachesURL: URL?
    var tmpURL: URL?
    var totalBytes: Int64 { cachesBytes + tmpBytes }
}

// MARK: - Wallpapers (.tendies)

struct WallpaperStagedPackage: Identifiable, Hashable {
    let id: UUID
    var name: String
    var fileURL: URL
    var bytes: Int
    var descriptorCount: Int
    var createdAt: Date
}

struct WallpaperInstalledDescriptor: Codable, Hashable {
    var identifier: String
    var path: String
    var packageName: String
    var installedAt: Date
}

struct WallpaperInstallReceipt: Codable, Identifiable {
    var id: UUID = UUID()
    var packageName: String
    var installedAt: Date = Date()
    var descriptors: [WallpaperInstalledDescriptor]
}

struct WallpaperAccessReport: Equatable {
    var containerURL: URL?
    var isWritable: Bool
    var descriptorCount: Int
    var message: String
}

// MARK: - MobileGestalt capability editor

struct GestaltCapability: Codable, Identifiable, Hashable {
    var id: String { key }
    var key: String
    var name: String
    var category: String
    var valueType: String  // "bool", "string", "int"
    var enabledValue: String
}

struct GestaltCapabilityDocument: Codable {
    var capabilities: [GestaltCapability]
}

// MARK: - Developer / attribution info

struct DeveloperInfoLink: Codable, Identifiable, Hashable {
    var id: String { url.absoluteString }
    var title: String
    var url: URL
}

struct DeveloperInfoConfig: Codable {
    var developer: String
    var links: [DeveloperInfoLink]
}
