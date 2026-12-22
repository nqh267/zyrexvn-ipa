import SwiftUI
import QuickLook

// MARK: - Directory model

struct FileNode: Identifiable, Hashable {
    let id: String
    let url: URL
    let name: String
    let isDirectory: Bool
    let size: Int64
    let modified: Date

    init(url: URL) {
        self.url = url
        self.id = url.standardizedFileURL.path
        self.name = url.lastPathComponent
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey])
        self.isDirectory = values?.isDirectory ?? url.hasDirectoryPath
        self.size = Int64(values?.fileSize ?? 0)
        self.modified = values?.contentModificationDate ?? Date(timeIntervalSince1970: 0)
    }
}

enum FileBrowserError: LocalizedError {
    case invalidName
    case exists
    case failed

    var errorDescription: String? {
        switch self {
        case .invalidName: return L("browser.error_invalid_name")
        case .exists: return L("browser.error_exists")
        case .failed: return L("browser.error_delete")
        }
    }
}

enum FileBrowserService {
    static func list(_ directory: URL) throws -> [FileNode] {
        let fm = FileManager.default
        let urls = try fm.contentsOfDirectory(at: directory,
                                              includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey],
                                              options: [])
        return urls.map(FileNode.init).sorted {
            if $0.isDirectory != $1.isDirectory { return $0.isDirectory }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    static func isValidName(_ name: String) -> Bool {
        !name.isEmpty && !name.contains("/") && name != "." && name != ".."
            && !name.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }

    static func createFolder(named name: String, in directory: URL) throws -> URL {
        guard isValidName(name) else { throw FileBrowserError.invalidName }
        let target = directory.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: target.path) { throw FileBrowserError.exists }
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
        return target
    }

    static func createFile(named name: String, in directory: URL) throws -> URL {
        guard isValidName(name) else { throw FileBrowserError.invalidName }
        let target = directory.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: target.path) { throw FileBrowserError.exists }
        guard FileManager.default.createFile(atPath: target.path, contents: Data()) else {
            throw FileBrowserError.failed
        }
        return target
    }

    static func rename(_ node: FileNode, to newName: String) throws -> URL {
        guard isValidName(newName) else { throw FileBrowserError.invalidName }
        let target = node.url.deletingLastPathComponent().appendingPathComponent(newName)
        if FileManager.default.fileExists(atPath: target.path) { throw FileBrowserError.exists }
        try FileManager.default.moveItem(at: node.url, to: target)
        return target
    }

    static func delete(_ node: FileNode) throws {
        try FileManager.default.removeItem(at: node.url)
    }

    static func totalSize(of nodes: [FileNode]) -> Int64 {
        nodes.reduce(0) { $0 + ($1.isDirectory ? FileSizeFormat.directorySize($1.url) : $1.size) }
    }
}

// MARK: - Views

struct FileBrowserView: View {
    @EnvironmentObject private var containers: ContainerStore
    @State private var searchText = ""
    @State private var alertMessage: String?

    private var apps: [AppContainerInfo] {
        guard !searchText.isEmpty else { return containers.apps }
        return containers.apps.filter {
            $0.displayName.localizedCaseInsensitiveContains(searchText)
                || $0.bundleIdentifier.localizedCaseInsensitiveContains(searchText)
        }
    }

    var body: some View {
        NavigationView {
            List {
                if !containers.hasContainerAccess {
                    Section {
                        VStack(spacing: 8) {
                            Image(systemName: "lock.fill").font(.system(size: 30)).foregroundColor(.secondary)
                            Text(L("browser.empty"))
                                .font(.footnote)
                                .foregroundColor(.secondary)
                                .multilineTextAlignment(.center)
                            Button(L("browser.retry")) { containers.scan() }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 20)
                    }
                }
                Section(header: Text(L("browser.apps_count", containers.apps.count))) {
                    ForEach(apps) { app in
                        NavigationLink(destination: DirectoryListView(root: app.dataContainerURL,
                                                                      title: app.displayName,
                                                                      bundleIdentifier: app.bundleIdentifier)) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(app.displayName).font(.subheadline).lineLimit(1)
                                Text(app.bundleIdentifier)
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .searchable(text: $searchText, prompt: Text(L("browser.search")))
            .navigationTitle(L("browser.title"))
            .onAppear { containers.scan() }
        }
        .navigationViewStyle(.stack)
    }
}

struct DirectoryListView: View {
    let root: URL
    let title: String
    var bundleIdentifier: String? = nil

    @State private var nodes: [FileNode] = []
    @State private var path: URL?
    @State private var searchText = ""
    @State private var alertMessage: String?
    @State private var previewURL: URL?
    @State private var showNewFolder = false
    @State private var newFolderName = ""
    @State private var renaming: FileNode?
    @State private var renameText = ""

    private var currentDirectory: URL { path ?? root }

    private var filtered: [FileNode] {
        guard !searchText.isEmpty else { return nodes }
        return nodes.filter { $0.name.localizedCaseInsensitiveContains(searchText) }
    }

    var body: some View {
        List {
            if filtered.isEmpty {
                Text(searchText.isEmpty ? L("browser.empty_folder") : L("browser.search_empty"))
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }
            ForEach(filtered) { node in
                if node.isDirectory {
                    NavigationLink(destination: DirectoryListView(root: node.url,
                                                                  title: node.name,
                                                                  bundleIdentifier: bundleIdentifier)) {
                        row(node)
                    }
                } else {
                    Button { previewURL = node.url } label: { row(node) }
                        .buttonStyle(.plain)
                        .contextMenu { contextMenu(for: node) }
                }
            }
        }
        .listStyle(.insetGrouped)
        .searchable(text: $searchText, prompt: Text(L("browser.search_files")))
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    Button {
                        newFolderName = ""
                        showNewFolder = true
                    } label: {
                        Label(L("browser.new_folder"), systemImage: "folder.badge.plus")
                    }
                    Button { reload() } label: {
                        Label(L("browser.retry"), systemImage: "arrow.clockwise")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        .onAppear(perform: reload)
        .onChange(of: searchText) { _ in reload() }
        .sheet(item: Binding(get: { previewURL.map { PreviewPayload(url: $0) } },
                             set: { previewURL = $0?.url })) { payload in
            QuickLookView(url: payload.url)
        }
        .alert(L("browser.new_folder"), isPresented: $showNewFolder) {
            TextField(L("browser.name_placeholder"), text: $newFolderName)
            Button(L("common.cancel"), role: .cancel) {}
            Button(L("common.done")) {
                do {
                    _ = try FileBrowserService.createFolder(named: newFolderName, in: currentDirectory)
                    reload()
                } catch { alertMessage = error.localizedDescription }
            }
        }
        .alert(L("browser.rename"), isPresented: Binding(get: { renaming != nil },
                                                        set: { if !$0 { renaming = nil } })) {
            TextField(L("browser.name_placeholder"), text: $renameText)
            Button(L("common.cancel"), role: .cancel) { renaming = nil }
            Button(L("common.done")) {
                if let node = renaming {
                    do {
                        _ = try FileBrowserService.rename(node, to: renameText)
                        reload()
                    } catch { alertMessage = error.localizedDescription }
                }
                renaming = nil
            }
        }
        .alert(alertMessage ?? "", isPresented: Binding(get: { alertMessage != nil },
                                                        set: { if !$0 { alertMessage = nil } })) {
            Button(L("common.ok")) { alertMessage = nil }
        }
    }

    @ViewBuilder
    private func row(_ node: FileNode) -> some View {
        HStack(spacing: 10) {
            Image(systemName: node.isDirectory ? "folder.fill" : "doc.fill")
                .foregroundColor(node.isDirectory ? .accentColor : .secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(node.name).font(.subheadline).lineLimit(1)
                if !node.isDirectory {
                    Text(FileSizeFormat.string(node.size))
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
            }
            Spacer()
        }
    }

    @ViewBuilder
    private func contextMenu(for node: FileNode) -> some View {
        Button {
            renaming = node
            renameText = node.name
        } label: {
            Label(L("browser.rename"), systemImage: "pencil")
        }
        Button(role: .destructive) {
            try? FileBrowserService.delete(node)
            reload()
        } label: {
            Label(L("browser.delete"), systemImage: "trash")
        }
    }

    private func reload() {
        do {
            var list = try FileBrowserService.list(currentDirectory)
            if !searchText.isEmpty {
                list = list.filter { $0.name.localizedCaseInsensitiveContains(searchText) }
            }
            nodes = list
        } catch {
            nodes = []
        }
    }
}

struct PreviewPayload: Identifiable {
    let id = UUID()
    let url: URL
}

struct QuickLookView: UIViewControllerRepresentable {
    let url: URL

    func makeCoordinator() -> Coordinator { Coordinator(url: url) }

    func makeUIViewController(context: Context) -> QLPreviewController {
        let controller = QLPreviewController()
        controller.dataSource = context.coordinator
        return controller
    }

    func updateUIViewController(_ uiViewController: QLPreviewController, context: Context) {}

    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        let url: URL
        init(url: URL) { self.url = url }

        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }

        func previewController(_ controller: QLPreviewController,
                               previewItemAt index: Int) -> QLPreviewItem {
            url as NSURL
        }
    }
}
