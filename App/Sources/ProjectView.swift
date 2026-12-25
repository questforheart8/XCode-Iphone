import PhotosUI
import SwiftUI
import UniformTypeIdentifiers
import XphoneCore

struct ProjectView: View {
    enum Place: Hashable { case files, gitHub, terminal, settings, build }
    @ObservedObject var workspace: Workspace
    @EnvironmentObject private var app: AppModel
    @Environment(\.horizontalSizeClass) private var width
    @State private var place = Place.files

    var body: some View {
        tabs.modifier(BuildAccessory(workspace: workspace, isHidden: place == .build) { place = .build })
            .feelsBuilds(of: workspace)
            .onAppear(perform: workspace.startFollowing)
    }

    private var errors: Int { workspace.issues.filter { $0.severity == .error }.count }

    @ViewBuilder private var tabs: some View {
        if #available(iOS 18, *) {
            TabView(selection: $place) {
                Tab("Files", systemImage: "folder", value: Place.files) { files }
                Tab("GitHub", systemImage: "arrow.triangle.branch", value: Place.gitHub) { gitHub }
                Tab("Terminal", systemImage: "terminal", value: Place.terminal) { terminal }
                Tab("Project", systemImage: "slider.horizontal.3", value: Place.settings) { settings }
                Tab("Build", systemImage: "hammer", value: Place.build, role: buildRole) { build }.badge(errors)
            }
            .tabViewStyle(.sidebarAdaptable)
            .shrinkingTabBar()
        } else {
            TabView(selection: $place) {
                files.tabItem { Label("Files", systemImage: "folder") }.tag(Place.files)
                gitHub.tabItem { Label("GitHub", systemImage: "arrow.triangle.branch") }.tag(Place.gitHub)
                terminal.tabItem { Label("Terminal", systemImage: "terminal") }.tag(Place.terminal)
                settings.tabItem { Label("Project", systemImage: "slider.horizontal.3") }.tag(Place.settings)
                build.tabItem { Label("Build", systemImage: "hammer") }.badge(errors).tag(Place.build)
            }
        }
    }

    /// iOS 27 can set one tab apart from the others.
    @available(iOS 18, *) private var buildRole: TabRole? { if #available(iOS 27, *) { return .prominent } else { return nil } }

    private var files: some View {
        page { if width == .regular { DeskView(workspace: workspace) } else { FolderView(workspace: workspace, folder: workspace.folder) } }
    }
    private var gitHub: some View { page { GitHubView(workspace: workspace) } }
    private var terminal: some View { page { TerminalView(model: app.terminal, folder: workspace.folder) } }
    private var settings: some View { page { ProjectSettingsView(workspace: workspace) } }
    private var build: some View { page { BuildView(workspace: workspace) } }

    private func page<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        NavigationStack {
            content()
                .navigationTitle(workspace.name)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .navigationBarLeading) { Button { app.current = nil } label: { Label("Projects", systemImage: "square.grid.2x2") } }
                    ToolbarItem(placement: .navigationBarTrailing) { BuildButton(workspace: workspace) }
                }
        }
    }
}

// MARK: Files

struct FolderView: View {
    @ObservedObject var workspace: Workspace
    let folder: URL
    @EnvironmentObject private var app: AppModel
    @State private var items: [URL] = []
    @State private var search = ""
    @State private var matches: [FileScope.Match] = []
    @State private var naming: Naming?
    @State private var name = ""
    @State private var isImporting = false
    @State private var doomed: URL?

    private enum Naming: Equatable {
        case file, view, folder, rename(URL)
        var title: String {
            switch self {
            case .file: return "New file"
            case .view: return "New SwiftUI view"
            case .folder: return "New folder"
            case .rename: return "Rename"
            }
        }
    }
    private var scope: FileScope { workspace.scope }

    var body: some View {
        List {
            if search.isEmpty {
                ForEach(items, id: \.self) { item in
                    NavigationLink { destination(item) } label: { Label(item.lastPathComponent, systemImage: icon(item)) }
                        .swipeActions { Button("Delete") { doomed = item }.tint(.red) }
                        .contextMenu {
                            Button { name = item.lastPathComponent; naming = .rename(item) } label: { Label("Rename", systemImage: "pencil") }
                            Button { duplicate(item) } label: { Label("Duplicate", systemImage: "plus.square.on.square") }
                            Button { app.sharing = .init(file: item) } label: { Label("Share", systemImage: "square.and.arrow.up") }
                        }
                }
                if items.isEmpty { Text("This folder is empty.").foregroundStyle(.secondary) }
            } else {
                ForEach(Array(matches.enumerated()), id: \.offset) { _, match in
                    NavigationLink { EditorView(scope.root.appendingPathComponent(match.path), workspace: workspace, line: match.line) } label: {
                        VStack(alignment: .leading) {
                            Text(match.text.trimmingCharacters(in: .whitespaces)).font(.system(.footnote, design: .monospaced)).lineLimit(2)
                            Text("\(match.path), line \(match.line)").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                if matches.isEmpty { Text("Nothing found.").foregroundStyle(.secondary) }
            }
        }
        .bottomBar {
            GlassGroup {
                HStack(spacing: 8) {
                    HStack {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        TextField("Search in files", text: $search).textInputAutocapitalization(.never).autocorrectionDisabled()
                        if !search.isEmpty { Button { search = "" } label: { Image(systemName: "xmark.circle.fill") }.accessibilityLabel("Clear") }
                    }
                    .padding(.horizontal, 14).frame(height: 44).floating(in: Capsule(), isInteractive: true)
                    Menu {
                        Button { begin(.file, "New.swift") } label: { Label("New file", systemImage: "doc.badge.plus") }
                        Button { begin(.view, "NewView") } label: { Label("New SwiftUI view", systemImage: "square.stack") }
                        Button { isImporting = true } label: { Label("Import files", systemImage: "square.and.arrow.down") }
                        Button { begin(.folder, "New Folder") } label: { Label("New folder", systemImage: "folder.badge.plus") }
                    } label: { Image(systemName: "plus").font(.title3).frame(width: 44, height: 44) }
                        .floating(in: Circle(), isInteractive: true).accessibilityLabel("Add")
                }
            }
            .padding(.horizontal).padding(.vertical, 8)
        }
        .navigationTitle(folder.lastPathComponent)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: reload)
        .onChange(of: workspace.isBuilding) { _ in reload() }
        .onReceive(NotificationCenter.default.publisher(for: EditorDocument.reloadAll)) { _ in reload() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in reload() }
        .task(id: search) {
            // Waits until typing stops.
            guard search.count > 1, (try? await Task.sleep(nanoseconds: 300_000_000)) != nil else { matches = []; return }
            let files = scope, text = search
            matches = await Task.detached { (try? files.search(text, in: files.root)) ?? [] }.value
        }
        .alert(naming?.title ?? "", isPresented: .init(get: { naming != nil }, set: { if !$0 { naming = nil } }), presenting: naming) { kind in
            TextField("Name", text: $name).textInputAutocapitalization(.never).autocorrectionDisabled()
            Button("OK") { finish(kind) }
            Button("Cancel", role: .cancel) {}
        }
        .fileImporter(isPresented: $isImporting, allowedContentTypes: [.item, .folder], allowsMultipleSelection: true) { result in
            if case .success(let files) = result { bringIn(files) }
        }
        .confirmationDialog("Delete \(doomed?.lastPathComponent ?? "")?", isPresented: .init(get: { doomed != nil }, set: { if !$0 { doomed = nil } }),
                            titleVisibility: .visible, presenting: doomed) { item in
            Button("Delete", role: .destructive) { remove(item) }
        }
    }

    @ViewBuilder private func destination(_ item: URL) -> some View {
        if scope.isFolder(item) {
            if item.pathExtension == "xcassets" { CatalogView(workspace: workspace, folder: item) } else { FolderView(workspace: workspace, folder: item) }
        } else if PictureView.types.contains(item.pathExtension.lowercased()) { PictureView(url: item) }
        else if item.pathExtension.lowercased() == "plist" { PlistView(url: item, workspace: workspace) }
        else { EditorView(item, workspace: workspace) }
    }

    private func icon(_ item: URL) -> String {
        if scope.isFolder(item) { return ["xcodeproj": "hammer", "xcassets": "photo.on.rectangle"][item.pathExtension] ?? "folder" }
        return ["swift": "swift", "png": "photo", "jpg": "photo", "json": "curlybraces", "plist": "list.bullet.rectangle", "md": "text.alignleft"][item.pathExtension] ?? "doc"
    }

    private func reload() { items = (try? scope.children(of: folder)) ?? [] }
    private func begin(_ kind: Naming, _ suggestion: String) { (name, naming) = (suggestion, kind) }

    /// Tells the Xcode project about files that come and go, if there is one.
    private func update(_ change: (inout ProjectEditor) throws -> Void) throws {
        if var editor = try ProjectEditor(workspace.folder) { try change(&editor) }
    }

    private func finish(_ kind: Naming) {
        app.attempt {
            defer { reload() }
            let clean = name.trimmingCharacters(in: .whitespaces)
            guard !clean.isEmpty, !clean.contains("/"), !clean.hasPrefix(".") else { throw CocoaError(.fileWriteInvalidFileName) }
            let target = folder.appendingPathComponent(kind == .view && !clean.hasSuffix(".swift") ? clean + ".swift" : clean)
            guard !FileManager.default.fileExists(atPath: target.path) else { throw FileScope.ScopeError.exists(clean) }
            switch kind {
            case .folder: try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
            case .rename(let old):
                let files = scope.isFolder(old) ? try scope.files(in: old) : [old]
                try FileManager.default.moveItem(at: old, to: target)
                try update { editor in
                    try editor.remove(old)
                    for file in files {
                        let rest = scope.relative(file).dropFirst(scope.relative(old).count)
                        try editor.add(URL(fileURLWithPath: target.path + rest))
                    }
                }
            case .file, .view:
                let type = target.deletingPathExtension().lastPathComponent.filter { $0.isLetter || $0.isNumber || $0 == "_" }
                let text = kind == .file ? (target.pathExtension == "swift" ? "import Foundation\n\n" : "")
                    : "import SwiftUI\n\nstruct \(type): View {\n    var body: some View {\n        Text(\"\(type)\")\n    }\n}\n\n#Preview {\n    \(type)()\n}\n"
                try scope.write(text, to: target)
                try update { try $0.add(target) }
            }
        }
    }

    private func duplicate(_ item: URL) {
        app.attempt {
            let ext = item.pathExtension, base = item.deletingPathExtension().lastPathComponent
            var target = item, number = 2
            while FileManager.default.fileExists(atPath: target.path) {
                target = folder.appendingPathComponent("\(base) \(number)" + (ext.isEmpty ? "" : "." + ext))
                number += 1
            }
            try FileManager.default.copyItem(at: item, to: target)
            for file in scope.isFolder(target) ? try scope.files(in: target) : [target] { try update { try $0.add(file) } }
            reload()
        }
    }

    private func remove(_ item: URL) {
        app.attempt {
            try FileManager.default.removeItem(at: item)
            try update { try $0.remove(item) }
            reload()
        }
    }

    private func bringIn(_ files: [URL]) {
        app.attempt {
            defer { reload() }
            for file in files {
                let isScoped = file.startAccessingSecurityScopedResource()
                defer { if isScoped { file.stopAccessingSecurityScopedResource() } }
                let target = folder.appendingPathComponent(file.lastPathComponent)
                try FileManager.default.copyItem(at: file, to: target)
                for new in scope.isFolder(target) ? try scope.files(in: target) : [target] { try update { try $0.add(new) } }
            }
        }
    }
}

struct PictureView: View {
    static let types = ["png", "jpg", "jpeg", "heic", "gif", "webp", "pdf", "svg"]
    let url: URL
    var body: some View {
        Group {
            if let image = Live.picture(url) {
                VStack {
                    Image(uiImage: image).resizable().scaledToFit().padding()
                    if !["pdf", "svg"].contains(url.pathExtension.lowercased()) {
                        Text("\(Int(image.size.width * image.scale)) × \(Int(image.size.height * image.scale)) pixels").foregroundStyle(.secondary)
                    }
                }
            } else { Text("This picture can't be shown.") }
        }
        .navigationTitle(url.lastPathComponent)
    }
}

// MARK: Build

struct BuildView: View {
    @ObservedObject var workspace: Workspace
    @EnvironmentObject private var app: AppModel
    @State private var showsLog = false

    var body: some View {
        List {
            Section {
                switch workspace.state {
                case .idle: Button(action: workspace.startBuild) { Label("Build IPA", systemImage: "hammer.fill").frame(maxWidth: .infinity).padding(.vertical, 6) }.glassButton(isMain: true).listRowBackground(Color.clear)
                case .working(let step):
                    HStack { ProgressView().padding(.trailing, 6); Text(step) }
                    Button("Stop", action: workspace.stopBuild)
                case .built(let ipa):
                    Label("Built \(ipa.lastPathComponent)", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    Button { app.sharing = .init(file: ipa) } label: { Label("Export the unsigned IPA", systemImage: "square.and.arrow.up") }
                    Button("Build again", action: workspace.startBuild)
                case .failed(let text):
                    Label("The build failed", systemImage: "xmark.octagon.fill").foregroundStyle(.red)
                    if !workspace.issues.contains(where: { $0.severity == .error }) {
                        Text(text).font(.system(.footnote, design: .monospaced)).textSelection(.enabled)
                    }
                    Button("Build again", action: workspace.startBuild)
                }
                Toggle("Debug build", isOn: .init(get: { workspace.isDebug }, set: { workspace.isDebug = $0 })).disabled(workspace.isBuilding)
                if app.sdk != .ready { Text("The iOS SDK is missing. Add it in Settings, on the first screen.").foregroundStyle(.secondary) }
            } footer: { Text("The IPA is unsigned. Sign it in your installer. A debug build includes the code marked #if DEBUG and uses the project's Debug settings.") }

            if workspace.canReport {
                Section {
                    Button(action: workspace.askToReport) { Label("Send the report to Claude", systemImage: "paperplane") }
                    Button { showsLog = true } label: { Label("Full log", systemImage: "doc.plaintext") }
                }
            }
            if !workspace.issues.isEmpty {
                Section("Messages") {
                    ForEach(Array(workspace.issues.enumerated()), id: \.offset) { _, issue in
                        let file = URL(fileURLWithPath: issue.file)
                        if FileManager.default.fileExists(atPath: file.path), file.resolvingSymlinksInPath().path.hasPrefix(workspace.scope.root.path + "/") {
                            NavigationLink { EditorView(file, workspace: workspace, line: issue.line) } label: { IssueRow(issue: issue) }
                        } else { IssueRow(issue: issue) }
                    }
                }
            }
            if !workspace.warnings.isEmpty {
                Section("Left out") { ForEach(workspace.warnings, id: \.self) { Text($0).font(.footnote) } }
            }
        }
        .sheet(isPresented: $showsLog) { TextPage(title: "Log", text: workspace.log) }
    }
}

private struct IssueRow: View {
    let issue: Diagnostic
    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(issue.message).font(.footnote)
                Text("\((issue.file as NSString).lastPathComponent), line \(issue.line)").font(.caption).foregroundStyle(.secondary)
            }
        } icon: {
            switch issue.severity {
            case .error: Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
            case .warning: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
            case .note: Image(systemName: "info.circle").foregroundStyle(.secondary)
            }
        }
    }
}

struct TextPage: View {
    let title: String, text: String
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            // Lines are drawn only when they are on screen, because logs can be very long.
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(text.components(separatedBy: "\n").enumerated()), id: \.offset) { Text($0.element.isEmpty ? " " : $0.element) }
                }
                .font(.system(size: 11, design: .monospaced)).textSelection(.enabled).padding(8)
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Copy") { UIPasteboard.general.string = text } }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }
}

// MARK: Project settings

struct ProjectSettingsView: View {
    @ObservedObject var workspace: Workspace
    @EnvironmentObject private var app: AppModel
    @State private var project: Project?
    @State private var problem: String?
    @State private var values: AppSettings?
    @State private var packageNote: String?
    @State private var picked: PhotosPickerItem?
    @State private var isImportingCrash = false
    @State private var isImportingLog = false

    @State private var apps: [Project.App] = []
    @State private var chosen: Project.App?
    @State private var place = Project.SettingsPlace.none

    var body: some View {
        Form {
            if let problem { Section { Text(problem).foregroundStyle(.red) } }
            if apps.count > 1 {
                Section {
                    Picker("App to build", selection: .init(get: { chosen }, set: { choose($0) })) {
                        ForEach(apps) { item in Text(name(of: item)).tag(Project.App?.some(item)) }
                    }
                } footer: { Text("This folder has \(apps.count) iPhone apps. The choice stays on this iPhone.") }
            }
            Section {
                field("Name", \.displayName)
                field("Bundle ID", \.bundleIdentifier)
                field("Version", \.version)
                field("Build", \.buildNumber)
                field("Oldest iOS", \.deploymentTarget)
                Button("Save", action: save).disabled(place == .none || values == nil || values == project.map(AppSettings.init))
            } footer: {
                if place == .spec { Text("These settings are saved in project.yml. Everything else in that file stays as it is.") }
                if place == .none { Text("This folder has no Xcode project, so its settings come from the folder's name.") }
            }
            Section("Icon") {
                if let icon = project?.icon, let image = Live.picture(icon) {
                    Image(uiImage: image).resizable().frame(width: 72, height: 72).clipShape(RoundedRectangle(cornerRadius: 16))
                }
                if project?.icon?.pathExtension == "icon" {
                    Text("This icon was made in Icon Composer. Xphone draws it flat, without the glass effect.").font(.footnote).foregroundStyle(.secondary)
                } else { PhotosPicker("Choose a picture", selection: $picked, matching: .images) }
            }
            if PackageStore.hasPackages(workspace.folder) {
                Section {
                    Button("Update the packages", action: updatePackages).disabled(workspace.isBuilding)
                    if let packageNote { Text(packageNote).font(.footnote).foregroundStyle(.secondary) }
                } header: { Text("Packages") } footer: { Text("Builds always use the versions in Package.resolved. This looks for newer ones that the project's rules allow.") }
            }
            Section {
                Toggle("Save what the app prints", isOn: .init(get: { workspace.keepsLog }, set: { workspace.keepsLog = $0 }))
                // One file window for each button, because a view can have only one.
                Button("Read the app's log") { isImportingLog = true }
                    .fileImporter(isPresented: $isImportingLog, allowedContentTypes: [.plainText]) {
                        if case .success(let file) = $0 { workspace.askToReport(log: file) }
                    }
                Button("Read a crash file") { isImportingCrash = true }
                    .fileImporter(isPresented: $isImportingCrash, allowedContentTypes: [.item]) {
                        if case .success(let file) = $0 { app.readCrash(file, for: workspace) }
                    }
            } header: { Text("Testing") } footer: {
                Text("With this on, the app keeps \(LogKeeper.fileName) in its own folder in the Files app. Turn it off for the final build. Crash files are in the iPhone's Settings, under Privacy & Security, Analytics & Improvements, Analytics Data.")
            }
            if let project {
                Section("Parts") {
                    LabeledContent("Code files", value: "\(project.swiftFiles.count + project.nativeFiles.count)")
                    ForEach(project.libraries, id: \.name) { LabeledContent($0.name, value: "library") }
                    ForEach(project.extensions, id: \.name) { LabeledContent($0.name, value: "extension") }
                    ForEach(project.warnings, id: \.self) { Text($0).font(.footnote).foregroundStyle(.secondary) }
                }
            }
        }
        // Text that isn't saved yet stays when the person comes back.
        .onAppear { if values == nil || values == project.map(AppSettings.init) { load() } }
        .onChange(of: picked) { item in
            Task {
                guard let data = try? await item?.loadTransferable(type: Data.self), let image = UIImage(data: data), let png = Live.squarePNG(image, 1024) else { return }
                app.attempt { try ProjectEditor.setIcon(png, in: workspace.folder) }
                load()
            }
        }
    }

    private func field(_ name: String, _ path: WritableKeyPath<AppSettings, String>) -> some View {
        LabeledContent(name) {
            TextField(name, text: .init(get: { values?[keyPath: path] ?? "" }, set: { values?[keyPath: path] = $0 }))
                .multilineTextAlignment(.trailing).autocorrectionDisabled().textInputAutocapitalization(.never).disabled(place == .none || values == nil)
        }
    }

    private func updatePackages() {
        packageNote = nil
        Task {
            do { packageNote = try await workspace.updatePackages() } catch { packageNote = error.localizedDescription }
        }
    }

    /// Two project files can both have an app of the same name.
    private func name(of item: Project.App) -> String {
        apps.filter { $0.name == item.name }.count > 1 ? "\(item.name) (\(item.file))" : item.name
    }

    private func choose(_ item: Project.App?) {
        guard let item else { return }
        app.attempt { try Project.choose(item, in: workspace.folder) }
        load()
    }

    private func load() {
        place = Project.settingsPlace(of: workspace.folder)
        apps = (try? Project.apps(in: workspace.folder)) ?? []
        chosen = (try? Project.chosenApp(in: workspace.folder)) ?? nil
        do {
            let new = try Project.read(workspace.folder)
            (project, problem, values) = (new, nil, AppSettings(new))
        } catch {
            (project, problem, values) = (nil, error.localizedDescription, nil)
        }
    }

    private func save() {
        // project.yml may be open in an editor.
        NotificationCenter.default.post(name: EditorDocument.saveAll, object: nil)
        app.attempt { try values?.save(in: workspace.folder) }
        NotificationCenter.default.post(name: EditorDocument.reloadAll, object: nil)
        load()
        if let wrong = project?.settingsProblem { problem = wrong }
    }
}
