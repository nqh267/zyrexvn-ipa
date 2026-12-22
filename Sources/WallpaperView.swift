import SwiftUI
import UniformTypeIdentifiers

struct WallpaperView: View {
    @EnvironmentObject private var exploits: ExploitService
    @StateObject private var store = WallpaperStore()
    @State private var showImporter = false
    @State private var importing = false
    @State private var installing: WallpaperStagedPackage?
    @State private var alertTitle = ""
    @State private var alertMessage: String?

    var body: some View {
        NavigationView {
            List {
                Section(header: Text(L("wallpaper.access"))) {
                    HStack(spacing: 10) {
                        Image(systemName: store.report.isWritable ? "checkmark.seal.fill" : "lock.slash")
                            .foregroundColor(store.report.isWritable ? .green : .orange)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(store.report.message.isEmpty ? L("wallpaper.checking") : store.report.message)
                            Text(L("wallpaper.store_summary", "PosterBoard", 1, store.report.descriptorCount))
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        Button(L("wallpaper.try_again")) { store.load() }
                            .font(.footnote)
                    }
                    Text(L("wallpaper.access_footer"))
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }

                Section(header: Text(L("wallpaper.packages"))) {
                    if store.staged.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(L("wallpaper.empty_packages")).font(.headline)
                            Text(L("wallpaper.empty_packages_message"))
                                .font(.footnote)
                                .foregroundColor(.secondary)
                        }
                        .padding(.vertical, 6)
                    }
                    ForEach(store.staged) { package in
                        Button {
                            installing = package
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(package.name).font(.subheadline).lineLimit(1)
                                    Text(L("wallpaper.package_summary", package.descriptorCount,
                                           FileSizeFormat.string(Int64(package.bytes))))
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                                Spacer()
                                Image(systemName: "photo.on.rectangle.angled")
                                    .foregroundColor(.accentColor)
                            }
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button(L("wallpaper.install")) { installing = package }
                            Button(role: .destructive) {
                                store.delete(package)
                            } label: {
                                Label(L("browser.delete"), systemImage: "trash")
                            }
                        }
                    }
                }

                Section(footer: Text(L("wallpaper.packages_footer"))) {
                    Button {
                        showImporter = true
                    } label: {
                        Label(L("wallpaper.import"), systemImage: "square.and.arrow.down")
                            .frame(maxWidth: .infinity)
                    }
                    .disabled(importing)
                    if importing {
                        HStack {
                            ProgressView()
                            Text(L("wallpaper.importing")).font(.footnote)
                        }
                    }
                }

                Section(header: Text(L("wallpaper.recovery")),
                        footer: Text(L("wallpaper.recovery_footer"))) {
                    ForEach(WallpaperInstaller.loadReceipts()) { receipt in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(receipt.packageName).font(.subheadline).lineLimit(1)
                                Text(L("wallpaper.recovery_summary", receipt.descriptors.count))
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                            Spacer()
                            Button(L("wallpaper.restore")) {
                                do {
                                    try WallpaperInstaller.removeReceipt(receipt)
                                    store.load()
                                    alertTitle = L("wallpaper.restore_done_title")
                                    alertMessage = L("wallpaper.restore_done_message")
                                } catch {
                                    alertTitle = L("wallpaper.operation_failed")
                                    alertMessage = error.localizedDescription
                                }
                            }
                            .font(.footnote)
                        }
                    }
                    if WallpaperInstaller.loadReceipts().isEmpty {
                        Text(L("wallpaper.no_recovery"))
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle(L("wallpaper.title"))
            .onAppear { store.load(); exploits.probeAccess() }
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { showImporter = true } label: { Image(systemName: "plus") }
                }
            }
            .fileImporter(isPresented: $showImporter,
                          allowedContentTypes: [UTType(filenameExtension: "tendies") ?? .data, .data],
                          allowsMultipleSelection: true) { result in
                switch result {
                case .success(let urls):
                    importPackages(urls)
                case .failure(let error):
                    alertTitle = L("wallpaper.operation_failed")
                    alertMessage = error.localizedDescription
                }
            }
            .confirmationDialog(L("wallpaper.install_warning_title"),
                                isPresented: Binding(get: { installing != nil },
                                                     set: { if !$0 { installing = nil } }),
                                titleVisibility: .visible) {
                if let package = installing {
                    Button(L("wallpaper.install")) { performInstall(package) }
                }
                Button(L("common.cancel"), role: .cancel) { installing = nil }
            } message: {
                if let package = installing {
                    Text(L("wallpaper.install_warning_message", package.name,
                           package.descriptorCount, ExploitService.iosVersion, ExploitService.hardwareModel))
                }
            }
            .alert(alertTitle, isPresented: Binding(get: { alertMessage != nil },
                                                    set: { if !$0 { alertMessage = nil } })) {
                Button(L("common.ok")) { alertMessage = nil }
            } message: {
                Text(alertMessage ?? "")
            }
        }
        .navigationViewStyle(.stack)
    }

    private func importPackages(_ urls: [URL]) {
        importing = true
        let staged = store
        DispatchQueue.global(qos: .userInitiated).async {
            var accepted = 0
            var lastError: String?
            var results: [(URL, String?)] = []
            for url in urls {
                let scoped = url.startAccessingSecurityScopedResource()
                do {
                    let payload = try TendiesPackageInspector.inspect(fileAt: url)
                    let staging = appSupportDirectory().appendingPathComponent("WallpaperStaging", isDirectory: true)
                    try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
                    let dest = staging.appendingPathComponent(url.lastPathComponent)
                    if FileManager.default.fileExists(atPath: dest.path) {
                        try FileManager.default.removeItem(at: dest)
                    }
                    try FileManager.default.copyItem(at: url, to: dest)
                    accepted += 1
                    results.append((dest, "\(payload.descriptors.count)"))
                } catch {
                    lastError = error.localizedDescription
                }
                if scoped { url.stopAccessingSecurityScopedResource() }
            }
            DispatchQueue.main.async {
                importing = false
                staged.load()
                if accepted > 0 {
                    alertTitle = L("wallpaper.import_done_title")
                    alertMessage = lastError ?? L("wallpaper.import_done_message", accepted)
                } else {
                    alertTitle = L("wallpaper.import_result_title")
                    alertMessage = lastError ?? L("wallpaper.error.package")
                }
            }
        }
    }

    private func performInstall(_ package: WallpaperStagedPackage) {
        installing = nil
        guard exploits.probeAccess() else {
            alertTitle = L("wallpaper.operation_failed")
            alertMessage = L("wallpaper.error.access")
            return
        }
        do {
            let payload = try TendiesPackageInspector.inspect(fileAt: package.fileURL)
            let layout = try WallpaperPosterLayout.resolve()
            let backupRoot = appSupportDirectory().appendingPathComponent("WallpaperBackups", isDirectory: true)
            _ = try WallpaperInstaller.install(payload: payload, layout: layout, backupRoot: backupRoot)
            store.delete(package)
            store.load()
            alertTitle = L("wallpaper.install_done_title")
            alertMessage = L("wallpaper.install_done_manual")
        } catch {
            alertTitle = L("wallpaper.operation_failed")
            alertMessage = error.localizedDescription
        }
    }
}
