import SwiftUI
import UniformTypeIdentifiers

// MARK: - Patch tab

struct PatchProjectsView: View {
    @EnvironmentObject private var store: PatchProjectStore
    @EnvironmentObject private var exploits: ExploitService
    @State private var searchText = ""
    @State private var showNewProject = false
    @State private var showImport = false
    @State private var alertMessage: String?

    private var filtered: [PatchProject] {
        guard !searchText.isEmpty else { return store.projects }
        return store.projects.filter {
            $0.name.localizedCaseInsensitiveContains(searchText)
                || $0.author.localizedCaseInsensitiveContains(searchText)
                || $0.targetBundle.localizedCaseInsensitiveContains(searchText)
                || $0.rules.contains { $0.relativePath.localizedCaseInsensitiveContains(searchText) }
        }
    }

    var body: some View {
        NavigationView {
            List {
                if store.projects.isEmpty && searchText.isEmpty {
                    Section {
                        VStack(spacing: 8) {
                            Image(systemName: "square.stack.3d.up")
                                .font(.system(size: 34))
                                .foregroundColor(.secondary)
                            Text(L("patch.empty_title")).font(.headline)
                            Text(L("patch.empty_message"))
                                .font(.footnote)
                                .foregroundColor(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 28)
                    }
                }

                ForEach(filtered) { project in
                    NavigationLink(destination: PatchProjectDetailView(project: project)) {
                        PatchProjectRow(project: project)
                    }
                }
                .onDelete { offsets in
                    for index in offsets {
                        let project = filtered[index]
                        if PatchTransaction.isApplied(projectID: project.id) {
                            alertMessage = L("patch.error.active_delete")
                        } else {
                            store.delete(project: project)
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .searchable(text: $searchText, prompt: Text(L("patch.search")))
            .navigationTitle(L("patch.title"))
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button(action: { showImport = true }) {
                        Label(L("patch.import"), systemImage: "square.and.arrow.down")
                            .labelStyle(.iconOnly)
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button(action: { showNewProject = true }) {
                        Image(systemName: "plus")
                    }
                }
            }
            .onAppear { store.load(); exploits.probeAccess() }
            .sheet(isPresented: $showNewProject) {
                NewPatchProjectSheet { name, author, bundle, isPrivate, usePassword, password in
                    do {
                        _ = try store.create(name: name, author: author, targetBundle: bundle,
                                             isPrivate: isPrivate, isPasswordProtected: usePassword)
                        if usePassword { _ = password }
                        alertMessage = L("patch.created_message")
                    } catch {
                        alertMessage = error.localizedDescription
                    }
                }
            }
            .sheet(isPresented: $showImport) {
                ImportPatchSheet { url, password in
                    do {
                        let scoped = url.startAccessingSecurityScopedResource()
                        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                        _ = try store.importPackage(from: url, password: password)
                        alertMessage = L("patch.imported_message")
                    } catch {
                        alertMessage = error.localizedDescription
                    }
                }
            }
            .alert("ZyrexVN", isPresented: Binding(get: { alertMessage != nil },
                                                   set: { if !$0 { alertMessage = nil } })) {
                Button(L("common.ok")) { alertMessage = nil }
            } message: {
                Text(alertMessage ?? "")
            }
        }
        .navigationViewStyle(.stack)
    }
}

private struct PatchProjectRow: View {
    let project: PatchProject
    @State private var applied = false

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.accentColor.opacity(0.14))
                Image(systemName: project.isPrivate ? "lock.fill" : "shippingbox.fill")
                    .foregroundColor(.accentColor)
            }
            .frame(width: 42, height: 42)

            VStack(alignment: .leading, spacing: 3) {
                Text(project.name).font(.headline).lineLimit(1)
                Text(L("patch.by_author", project.author))
                    .font(.caption)
                    .foregroundColor(.secondary)
                Text(project.targetBundle)
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 4) {
                if applied {
                    Text(L("dashboard.kernel_active"))
                        .font(.caption2)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.green.opacity(0.18))
                        .clipShape(Capsule())
                }
                Text(L("patch.rules_count", project.rules.count))
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
        }
        .padding(.vertical, 2)
        .onAppear { applied = PatchTransaction.isApplied(projectID: project.id) }
    }
}

// MARK: - Detail

struct PatchProjectDetailView: View {
    @EnvironmentObject private var store: PatchProjectStore
    @EnvironmentObject private var exploits: ExploitService
    @State private var project: PatchProject
    @State private var applied = false
    @State private var alertMessage: String?
    @State private var showRuleEditor = false
    @State private var editingRule: PatchRule?
    @State private var exportURL: URL?
    @State private var confirmRestore = false
    @State private var password = ""

    init(project: PatchProject) {
        _project = State(initialValue: project)
    }

    var body: some View {
        List {
            Section(header: Text(L("patch.information"))) {
                infoRow(L("patch.project_name"), project.name)
                infoRow(L("patch.author"), project.author)
                infoRow(L("patch.target_bundle"), project.targetBundle)
                infoRow(L("patch.privacy"), project.isPrivate ? L("patch.private") : L("patch.public"))
                infoRow(L("patch.password"),
                        project.isPasswordProtected ? L("patch.password_locked") : L("patch.no_password"))
                infoRow(L("patch.files"), L("patch.rules_count", project.rules.count))
            }

            Section(header: Text(L("patch.rules"))) {
                if project.rules.isEmpty {
                    Text(L("patch.tap_rule_to_edit"))
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
                ForEach(project.rules) { rule in
                    Button {
                        editingRule = rule
                        showRuleEditor = true
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(rule.relativePath)
                                .font(.subheadline)
                                .lineLimit(2)
                            Text(rule.replacementFileName.isEmpty
                                 ? L("patch.replacement_required")
                                 : rule.replacementFileName)
                                .font(.caption)
                                .foregroundColor(rule.replacementFileName.isEmpty ? .orange : .secondary)
                            Text(FileSizeFormat.string(Int64(rule.replacementData.count)))
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button(role: .destructive) {
                            removeRule(rule)
                        } label: {
                            Label(L("common.delete"), systemImage: "trash")
                        }
                    }
                }
                Button {
                    editingRule = PatchRule(bundleIdentifier: project.targetBundle,
                                            relativePath: "",
                                            replacementData: Data(),
                                            replacementFileName: "")
                    showRuleEditor = true
                } label: {
                    Label(L("patch.add_rule"), systemImage: "plus.circle")
                }
            }

            Section(footer: Text(L("patch.apply_footer"))) {
                Button {
                    applyPatch()
                } label: {
                    Label(L("patch.apply"), systemImage: "play.circle.fill")
                        .frame(maxWidth: .infinity)
                }
                .disabled(applied || project.rules.isEmpty)

                Button(role: .destructive) {
                    confirmRestore = true
                } label: {
                    Label(L("patch.restore"), systemImage: "arrow.uturn.backward.circle")
                        .frame(maxWidth: .infinity)
                }
                .disabled(!applied)
            }

            Section {
                Button {
                    do {
                        exportURL = try store.export(project: project, password: password.isEmpty ? nil : password)
                    } catch {
                        alertMessage = error.localizedDescription
                    }
                } label: {
                    Label(L("patch.export"), systemImage: "square.and.arrow.up")
                        .frame(maxWidth: .infinity)
                }
                Button(role: .destructive) {
                    if applied {
                        alertMessage = L("patch.error.active_delete")
                    } else {
                        store.delete(project: project)
                    }
                } label: {
                    Label(L("browser.delete"), systemImage: "trash")
                        .frame(maxWidth: .infinity)
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(project.name)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { refreshState() }
        .sheet(isPresented: $showRuleEditor) {
            PatchRuleEditorView(project: project, rule: editingRule) { updatedRule in
                upsertRule(updatedRule)
            }
        }
        .confirmationDialog(L("patch.restore_confirm_title"), isPresented: $confirmRestore) {
            Button(L("patch.restore"), role: .destructive) { restorePatch() }
            Button(L("common.cancel"), role: .cancel) {}
        } message: {
            Text(L("patch.restore_confirm_message"))
        }
        .alert("ZyrexVN", isPresented: Binding(get: { alertMessage != nil },
                                               set: { if !$0 { alertMessage = nil } })) {
            Button(L("common.ok")) { alertMessage = nil }
        } message: {
            Text(alertMessage ?? "")
        }
        .sheet(item: Binding(get: { exportURL.map { SharePayload(url: $0) } },
                             set: { exportURL = $0?.url })) { payload in
            ActivityShareSheet(items: [payload.url])
        }
    }

    private func infoRow(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title).foregroundColor(.secondary)
            Spacer()
            Text(value).multilineTextAlignment(.trailing)
        }
        .font(.subheadline)
    }

    private func refreshState() {
        applied = PatchTransaction.isApplied(projectID: project.id)
        if let loaded = store.projects.first(where: { $0.id == project.id }) {
            project = loaded
        }
    }

    private func upsertRule(_ rule: PatchRule) {
        var updated = project
        if let idx = updated.rules.firstIndex(where: { $0.id == rule.id }) {
            updated.rules[idx] = rule
        } else {
            updated.rules.append(rule)
        }
        project = updated
        do {
            try store.save(project: updated)
        } catch {
            alertMessage = error.localizedDescription
        }
    }

    private func removeRule(_ rule: PatchRule) {
        var updated = project
        updated.rules.removeAll { $0.id == rule.id }
        project = updated
        try? store.save(project: updated)
    }

    private func applyPatch() {
        do {
            guard exploits.probeAccess() else {
                throw NSError(domain: "ZyrexVN", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: L("patch.error.sandbox_access_required")])
            }
            _ = try PatchTransaction.apply(project: project, rules: project.rules)
            refreshState()
            alertMessage = L("patch.applied_message")
        } catch {
            alertMessage = error.localizedDescription
        }
    }

    private func restorePatch() {
        do {
            try PatchTransaction.restore(projectID: project.id)
            refreshState()
            alertMessage = L("patch.restored_message")
        } catch {
            alertMessage = error.localizedDescription
        }
    }
}

// MARK: - Rule editor

struct PatchRuleEditorView: View {
    @Environment(\.presentationMode) private var presentationMode
    let project: PatchProject
    @State var rule: PatchRule?
    var onCommit: (PatchRule) -> Void

    @State private var relativePath = ""
    @State private var replacement: Data = Data()
    @State private var replacementName = ""
    @State private var showFilePicker = false
    @State private var alertMessage: String?

    var body: some View {
        NavigationView {
            Form {
                Section(header: Text(L("patch.destination"))) {
                    TextField(L("patch.destination"), text: $relativePath)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                    Text(project.targetBundle)
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Text(L("patch.bundle_path_footer"))
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }

                Section(header: Text(L("patch.replacement_file"))) {
                    Button {
                        showFilePicker = true
                    } label: {
                        HStack {
                            Text(replacementName.isEmpty ? L("patch.choose_file") : replacementName)
                                .lineLimit(1)
                            Spacer()
                            Image(systemName: "folder")
                        }
                    }
                    if !replacement.isEmpty {
                        Text(FileSizeFormat.string(Int64(replacement.count)))
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
            }
            .navigationTitle(rule == nil ? L("patch.add_rule") : L("patch.edit_rule"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L("common.cancel")) { presentationMode.wrappedValue.dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L("common.done")) { commit() }
                        .disabled(relativePath.isEmpty || replacement.isEmpty)
                }
            }
            .onAppear {
                if let rule = rule {
                    relativePath = rule.relativePath
                    replacement = rule.replacementData
                    replacementName = rule.replacementFileName
                }
            }
            .fileImporter(isPresented: $showFilePicker,
                          allowedContentTypes: [.data, .item],
                          allowsMultipleSelection: false) { result in
                switch result {
                case .success(let urls):
                    guard let url = urls.first else { return }
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    do {
                        let data = try Data(contentsOf: url)
                        guard data.count <= PatchPackageCodec.maxReplacementBytes else {
                            throw PatchPackageError.sizeLimit
                        }
                        replacement = data
                        replacementName = url.lastPathComponent
                    } catch {
                        alertMessage = error.localizedDescription
                    }
                case .failure(let error):
                    alertMessage = error.localizedDescription
                }
            }
            .alert("ZyrexVN", isPresented: Binding(get: { alertMessage != nil },
                                                   set: { if !$0 { alertMessage = nil } })) {
                Button(L("common.ok")) { alertMessage = nil }
            } message: {
                Text(alertMessage ?? "")
            }
        }
        .navigationViewStyle(.stack)
    }

    private func commit() {
        guard PatchPackageCodec.isSafeRelativePath(relativePath) else {
            alertMessage = L("patch.error.unsafe_path")
            return
        }
        var updated = rule ?? PatchRule(bundleIdentifier: project.targetBundle,
                                        relativePath: relativePath,
                                        replacementData: replacement,
                                        replacementFileName: replacementName)
        updated.relativePath = relativePath
        updated.replacementData = replacement
        updated.replacementFileName = replacementName
        updated.bundleIdentifier = project.targetBundle
        onCommit(updated)
        presentationMode.wrappedValue.dismiss()
    }
}

// MARK: - Create / import sheets

private struct NewPatchProjectSheet: View {
    @Environment(\.presentationMode) private var presentationMode
    let onCreate: (String, String, String, Bool, Bool, String) -> Void

    @State private var name = ""
    @State private var author = ""
    @State private var bundle = ""
    @State private var isPrivate = false
    @State private var usePassword = false
    @State private var password = ""

    var body: some View {
        NavigationView {
            Form {
                Section(header: Text(L("patch.information"))) {
                    TextField(L("patch.project_name"), text: $name)
                    TextField(L("patch.author"), text: $author)
                    TextField(L("patch.target_bundle"), text: $bundle)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                    Text(L("patch.bundle_not_uuid_footer"))
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
                Section(header: Text(L("patch.privacy"))) {
                    Toggle(L("patch.private"), isOn: $isPrivate)
                    Toggle(L("patch.password_protected"), isOn: $usePassword)
                    if usePassword {
                        SecureField(L("patch.password"), text: $password)
                    }
                    Text(L("patch.password_immutable_footer"))
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
            }
            .navigationTitle(L("patch.new"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L("common.cancel")) { presentationMode.wrappedValue.dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L("common.done")) {
                        onCreate(name, author, bundle, isPrivate, usePassword || isPrivate, password)
                        presentationMode.wrappedValue.dismiss()
                    }
                    .disabled(name.isEmpty || author.isEmpty || bundle.isEmpty || (isPrivate && !usePassword))
                }
            }
        }
        .navigationViewStyle(.stack)
    }
}

private struct ImportPatchSheet: View {
    @Environment(\.presentationMode) private var presentationMode
    let onImport: (URL, String?) -> Void

    @State private var showPicker = false
    @State private var selectedURL: URL?
    @State private var password = ""
    @State private var alertMessage: String?

    var body: some View {
        NavigationView {
            Form {
                Section(header: Text(L("patch.import"))) {
                    Button {
                        showPicker = true
                    } label: {
                        HStack {
                            Text(selectedURL?.lastPathComponent ?? L("patch.choose_file"))
                                .lineLimit(1)
                            Spacer()
                            Image(systemName: "doc")
                        }
                    }
                    TextField(L("patch.password_optional"), text: $password)
                }
            }
            .navigationTitle(L("patch.import"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L("common.cancel")) { presentationMode.wrappedValue.dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L("common.done")) {
                        guard let url = selectedURL else { return }
                        onImport(url, password.isEmpty ? nil : password)
                        presentationMode.wrappedValue.dismiss()
                    }
                    .disabled(selectedURL == nil)
                }
            }
            .fileImporter(isPresented: $showPicker,
                          allowedContentTypes: [UTType(filenameExtension: "3105") ?? .data, .data],
                          allowsMultipleSelection: false) { result in
                switch result {
                case .success(let urls):
                    selectedURL = urls.first
                case .failure(let error):
                    alertMessage = error.localizedDescription
                }
            }
            .alert("ZyrexVN", isPresented: Binding(get: { alertMessage != nil },
                                                   set: { if !$0 { alertMessage = nil } })) {
                Button(L("common.ok")) { alertMessage = nil }
            } message: {
                Text(alertMessage ?? "")
            }
        }
        .navigationViewStyle(.stack)
    }
}

// MARK: - Share helpers

struct SharePayload: Identifiable {
    let id = UUID()
    let url: URL
}

struct ActivityShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
