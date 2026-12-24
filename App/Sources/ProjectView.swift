import PhotosUI
import SwiftUI
import UniformTypeIdentifiers
import XphoneCore

struct ProjectView: View {
    @ObservedObject var workspace: Workspace
    @EnvironmentObject private var app: AppModel
    @Environment(\.horizontalSizeClass) private var width

    var body: some View {
        TabView {
            Group {
                if width == .regular { DeskView(workspace: workspace) } else { FolderView(workspace: workspace, folder: workspace.folder) }
            }
            .tabItem { Label("Files", systemImage: "folder") }
            BuildView(workspace: workspace).tabItem { Label("Build", systemImage: "hammer") }.badge(workspace.issues.filter { $0.severity == .error }.count)
            GitHubView(workspace: workspace).tabItem { Label("GitHub", systemImage: "arrow.triangle.branch") }
            TerminalView(model: app.terminal, folder: workspace.folder).tabItem { Label("Terminal", systemImage: "terminal") }
            ProjectSettingsView(workspace: workspace).tabItem { Label("Project", systemImage: "slider.horizontal.3") }
        }
        .navigationTitle(workspace.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .navigationBarTrailing) { BuildButton(workspace: workspace) } }
        .onAppear(perform: workspace.startFollowing)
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
    private var isCatalog: Bool { folder.pathExtension == "xcassets" }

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
        .safeAreaInset(edge: .bottom) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search in files", text: $search).textInputAutocapitalization(.never).autocorrectionDisabled()
                if !search.isEmpty { Button { search = "" } label: { Image(systemName: "xmark.circle.fill") } }
                Menu {
                    if isCatalog {
                        Button { isImporting = true } label: { Label("Add a picture", systemImage: "photo") }
                    } else {
                        Button { begin(.file, "New.swift") } label: { Label("New file", systemImage: "doc.badge.plus") }
                        Button { begin(.view, "NewView") } label: { Label("New SwiftUI view", systemImage: "square.stack") }
                        Button { isImporting = true } label: { Label("Import files", systemImage: "square.and.arrow.down") }
                    }
                    Button { begin(.folder, "New Folder") } label: { Label("New folder", systemImage: "folder.badge.plus") }
                } label: { Image(systemName: "plus.circle.fill").font(.title2) }
            }
            .padding(10)
            .background(.bar)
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
        .fileImporter(isPresented: $isImporting, allowedContentTypes: isCatalog ? [.png, .jpeg] : [.item, .folder], allowsMultipleSelection: true) { result in
            if case .success(let files) = result { bringIn(files) }
        }
        .confirmationDialog("Delete \(doomed?.lastPathComponent ?? "")?", isPresented: .init(get: { doomed != nil }, set: { if !$0 { doomed = nil } }),
                            titleVisibility: .visible, presenting: doomed) { item in
            Button("Delete", role: .destructive) { remove(item) }
        }
    }

    @ViewBuilder private func destination(_ item: URL) -> some View {
        if scope.isFolder(item) { FolderView(workspace: workspace, folder: item) }
        else if ["png", "jpg", "jpeg", "heic", "gif", "webp"].contains(item.pathExtension.lowercased()) { PictureView(url: item) }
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
                if isCatalog {
                    // A picture in a catalog is a folder with a note about its sizes.
                    let set = folder.appendingPathComponent(file.deletingPathExtension().lastPathComponent + ".imageset")
                    try FileManager.default.createDirectory(at: set, withIntermediateDirectories: false)
                    try FileManager.default.copyItem(at: file, to: set.appendingPathComponent(file.lastPathComponent))
                    let contents: [String: Any] = ["images": [["filename": file.lastPathComponent, "idiom": "universal"]], "info": ["author": "xcode", "version": 1]]
                    try JSONSerialization.data(withJSONObject: contents, options: .prettyPrinted).write(to: set.appendingPathComponent("Contents.json"))
                } else {
                    let target = folder.appendingPathComponent(file.lastPathComponent)
                    try FileManager.default.copyItem(at: file, to: target)
                    for new in scope.isFolder(target) ? try scope.files(in: target) : [target] { try update { try $0.add(new) } }
                }
            }
        }
    }
}

struct PictureView: View {
    let url: URL
    var body: some View {
        Group {
            if let image = UIImage(contentsOfFile: url.path) {
                VStack {
                    Image(uiImage: image).resizable().scaledToFit().padding()
                    Text("\(Int(image.size.width * image.scale)) × \(Int(image.size.height * image.scale)) pixels").foregroundStyle(.secondary)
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
                case .idle: Button("Build IPA", action: workspace.startBuild)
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
    @State private var title = ""
    @State private var identifier = ""
    @State private var version = ""
    @State private var number = ""
    @State private var system = ""
    @State private var picked: PhotosPickerItem?
    @State private var isImportingCrash = false
    @State private var isImportingLog = false

    @State private var apps: [Project.App] = []
    @State private var chosen: Project.App?
    @State private var place = Project.SettingsPlace.none

    private var hasProjectFile: Bool { place == .xcodeProject }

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
                field("Name", $title)
                field("Bundle ID", $identifier)
                field("Version", $version)
                field("Build", $number)
                field("Oldest iOS", $system)
                Button("Save", action: save).disabled(!hasProjectFile || project == nil)
            } footer: {
                if place == .spec { Text("These settings come from project.yml. Change them in that file.") }
                if place == .none { Text("This folder has no Xcode project, so its settings come from the folder's name.") }
            }
            Section("Icon") {
                if let icon = project?.icon, let image = UIImage(contentsOfFile: icon.path) {
                    Image(uiImage: image).resizable().frame(width: 72, height: 72).clipShape(RoundedRectangle(cornerRadius: 16))
                }
                PhotosPicker("Choose a picture", selection: $picked, matching: .images)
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
        .onAppear(perform: load)
        .onChange(of: picked) { item in
            Task {
                guard let data = try? await item?.loadTransferable(type: Data.self), let image = UIImage(data: data), let png = Live.squarePNG(image, 1024) else { return }
                app.attempt { try ProjectEditor.setIcon(png, in: workspace.folder) }
                load()
            }
        }
    }

    private func field(_ name: String, _ value: Binding<String>) -> some View {
        LabeledContent(name) { TextField(name, text: value).multilineTextAlignment(.trailing).autocorrectionDisabled().textInputAutocapitalization(.never).disabled(!hasProjectFile) }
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
            (project, problem) = (new, nil)
            (title, identifier, version, number, system) = (new.displayName, new.bundleIdentifier, new.version, new.buildNumber, new.deploymentTarget)
        } catch {
            (project, problem) = (nil, error.localizedDescription)
        }
    }

    private func save() {
        app.attempt {
            guard var editor = try ProjectEditor(workspace.folder) else { return }
            try editor.set(["INFOPLIST_KEY_CFBundleDisplayName": title, "PRODUCT_BUNDLE_IDENTIFIER": identifier, "MARKETING_VERSION": version,
                            "CURRENT_PROJECT_VERSION": number, "IPHONEOS_DEPLOYMENT_TARGET": system])
        }
        load()
        if let wrong = project?.settingsProblem { problem = wrong }
    }
}
