import Foundation
import SwiftUI

// MARK: - Container locator

enum ContainerLocator {
    static let mobileDataRoot = URL(fileURLWithPath: "/var/mobile/Containers/Data/Application", isDirectory: true)
    static let bundleRoot = URL(fileURLWithPath: "/var/containers/Bundle/Application", isDirectory: true)
    static let metadataName = ".com.apple.mobile_container_manager.metadata.plist"

    struct ContainerMetadata {
        let bundleIdentifier: String
        let containerURL: URL
    }

    /// Scans `/var/mobile/Containers/Data/Application/*` and reads each
    /// `.com.apple.mobile_container_manager.metadata.plist` (`MCMMetadataIdentifier`).
    static func allContainers() -> [ContainerMetadata] {
        let fm = FileManager.default
        guard let dirs = try? fm.contentsOfDirectory(at: mobileDataRoot,
                                                     includingPropertiesForKeys: nil,
                                                     options: [.skipsHiddenFiles]) else { return [] }
        var result: [ContainerMetadata] = []
        for dir in dirs {
            let metaURL = dir.appendingPathComponent(metadataName)
            guard let data = try? Data(contentsOf: metaURL),
                  let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                  let bundle = plist["MCMMetadataIdentifier"] as? String,
                  !bundle.isEmpty else { continue }
            result.append(ContainerMetadata(bundleIdentifier: bundle, containerURL: dir))
        }
        return result.sorted { $0.bundleIdentifier < $1.bundleIdentifier }
    }

    static func containerURL(forBundle bundleIdentifier: String) -> URL? {
        allContainers().first { $0.bundleIdentifier == bundleIdentifier }?.containerURL
    }

    static func bundleURL(forBundle bundleIdentifier: String) -> URL? {
        let fm = FileManager.default
        guard let apps = try? fm.contentsOfDirectory(at: bundleRoot,
                                                     includingPropertiesForKeys: nil,
                                                     options: [.skipsHiddenFiles]) else { return nil }
        for dir in apps {
            guard let children = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { continue }
            for child in children where child.pathExtension == "app" {
                let infoURL = child.appendingPathComponent("Info.plist")
                guard let data = try? Data(contentsOf: infoURL),
                      let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                      let bundle = plist["CFBundleIdentifier"] as? String else { continue }
                if bundle == bundleIdentifier { return child }
            }
        }
        return nil
    }

    static func displayName(forBundleURL url: URL) -> String {
        let infoURL = url.appendingPathComponent("Info.plist")
        guard let data = try? Data(contentsOf: infoURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            return url.deletingPathExtension().lastPathComponent
        }
        return (plist["CFBundleDisplayName"] as? String)
            ?? (plist["CFBundleName"] as? String)
            ?? url.deletingPathExtension().lastPathComponent
    }

    static func version(forBundleURL url: URL) -> String {
        let infoURL = url.appendingPathComponent("Info.plist")
        guard let data = try? Data(contentsOf: infoURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            return ""
        }
        return (plist["CFBundleShortVersionString"] as? String) ?? ""
    }

    static func appContainerInfo(bundleIdentifier: String, containerURL: URL) -> AppContainerInfo {
        let bundleURL = bundleURL(forBundle: bundleIdentifier)
        let name = bundleURL.map { displayName(forBundleURL: $0) } ?? bundleIdentifier
        let version = bundleURL.map { version(forBundleURL: $0) } ?? ""
        return AppContainerInfo(bundleIdentifier: bundleIdentifier, displayName: name,
                                version: version, dataContainerURL: containerURL,
                                bundleURL: bundleURL ?? URL(fileURLWithPath: "/Applications"))
    }
}

// MARK: - Container store

@MainActor
final class ContainerStore: ObservableObject {
    @Published var apps: [AppContainerInfo] = []
    @Published var isScanning = false
    @Published var lastError: String?
    @Published var hasContainerAccess = false

    func scan() {
        isScanning = true
        defer { isScanning = false }
        // Verifies we can actually read the container root at all.
        let probe = ContainerLocator.mobileDataRoot
        hasContainerAccess = FileManager.default.isReadableFile(atPath: probe.path)
        guard hasContainerAccess else {
            apps = []
            lastError = L("gestalt.access_denied")
            return
        }
        lastError = nil
        let containers = ContainerLocator.allContainers()
        apps = containers.map {
            ContainerLocator.appContainerInfo(bundleIdentifier: $0.bundleIdentifier, containerURL: $0.containerURL)
        }
    }

    func app(for bundleIdentifier: String) -> AppContainerInfo? {
        apps.first { $0.bundleIdentifier == bundleIdentifier }
    }

    func appDataRoot(for bundleIdentifier: String) -> URL? {
        ContainerLocator.containerURL(forBundle: bundleIdentifier)
    }

    static func childItems(of directory: URL) -> [URL] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .isSymbolicLinkKey]
        let items = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles])) ?? []
        return items.sorted { lhs, rhs in
            let ldir = (try? lhs.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            let rdir = (try? rhs.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if ldir != rdir { return ldir }
            return lhs.lastPathComponent.localizedCaseInsensitiveCompare(rhs.lastPathComponent) == .orderedAscending
        }
    }
}
