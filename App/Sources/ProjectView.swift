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
            .onAppear { workspace.startFollowing(); showBuildPage() }
            .onChange(of: workspace.wantsBuildPage) { _ in showBuildPage() }
    }

    private func showBuildPage() {
        guard workspace.wantsBuildPage else { return }
        workspace.wantsBuildPage = false
        place = .build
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

    /// Sets Build apart from the other tabs, as a round button of its own. iOS 27 has a role for that. iOS 26 does it only for
    /// the search tab, whose name and picture can be changed.
    @available(iOS 18, *) private var buildRole: TabRole? {
        #if SDK27
        if #available(iOS 27, *) { return .prominent }
        #endif
        if #available(iOS 26, *), width == .compact { return .search } else { return nil }
    }

    private var files: some View {
        page { if width == .regular { DeskView(workspace: workspace) } else { FolderView(workspace: workspace, folder: workspace.folder, isRoot: true) } }
    }
    private var gitHub: some View { page { GitHubView(workspace: workspace) } }
    private var terminal: some View { page { TerminalView(model: app.terminal, folder: workspace.folder) } }
    private var settings: some View { page { ProjectSettingsView(workspace: workspace) } }
    private var build: some View { page(hasButton: false) { BuildView(workspace: workspace) } }

    private func page<Content: View>(hasButton: Bool = true, @ViewBuilder _ content: () -> Content) -> some View {
        NavigationStack {
            content()
                .modifier(OlderBuildBar(workspace: workspace, isHidden: place == .build) { place = .build })
                .toolbar {
                    ToolbarItem(placement: .navigationBarLeading) { Button { app.current = nil } label: { Label("Projects", systemImage: "square.grid.2x2") } }
                }
                .modifier(WideBuildButton(workspace: workspace, isShown: width == .regular && hasButton))
        }
    }
}

/// On an iPad the Build button is always at the top. On an iPhone it is beside the tabs.
private struct WideBuildButton: ViewModifier {
    let workspace: Workspace, isShown: Bool
    func body(content: Content) -> some View {
        if isShown { content.toolbar { ToolbarItem(placement: .navigationBarTrailing) { BuildButton(workspace: workspace) } } } else { content }
    }
}

/// The build's line above the tabs, on systems whose tab bar has no place for it.
private struct OlderBuildBar: ViewModifier {
    @ObservedObject var workspace: Workspace
    let isHidden: Bool, open: () -> Void
    func body(content: Content) -> some View {
        if BuildAccessory.hasSystemPlace { content } else {
            content.bottomBar { if !isHidden, workspace.hasNews { FloatingBuildStatus(workspace: workspace, open: open) } }
        }
    }
}

// MARK: Files

struct FolderView: View {
    @ObservedObject var workspace: Workspace
    let folder: URL
    /// The project's own folder, which has the project's name in large letters.
    var isRoot = false
    private struct Item: Identifiable, Equatable { let id: URL, isFolder: Bool, detail: String? }
    @EnvironmentObject private var app: AppModel
    @State private var items: [Item] = []
    @State private var isLoaded = false
    /// Paths with changes that aren't on GitHub yet.
    @State private var edited: Set<String> = []
    @State private var isSearching = false
    @State private var search = ""
    @State private var matches: [FileScope.Match] = []
    @State private var naming: Naming?
    @State private var name = ""
    @State private var isImporting = false
    @State private var doomed: URL?
    @State private var isBringing = false

    private enum Naming: Equatable {
        case file, view, folder, rename(URL)
        var title: String {
            switch self {
            case .file: return "New File"
            case .view: return "New SwiftUI View"
            case .folder: return "New Folder"
            case .rename: return "Rename"
            }
        }
    }
    private var scope: FileScope { workspace.scope }

    var body: some View {
        List {
            if isBringing { HStack(spacing: 14) { ProgressView(); Text("Importing") }.accessibilityElement(children: .combine) }
            if search.isEmpty {
                let folders = items.filter(\.isFolder), files = items.filter { !$0.isFolder }
                if !folders.isEmpty { Section("Folders") { ForEach(folders) { row($0) } }.headerProminence(.increased) }
                if !files.isEmpty { Section("Files") { ForEach(files) { row($0) } }.headerProminence(.increased) }
                if items.isEmpty, isLoaded {
                    EmptyPage(title: "Empty Folder", symbol: "folder", text: "Make a file here, or bring some from the Files app.") {
                        WideButton("New SwiftUI View", "plus", isMain: true) { begin(.view, "NewView") }.frame(maxWidth: 280)
                    }
                    .bareRow()
                }
            } else {
                ForEach(Array(matches.enumerated()), id: \.offset) { _, match in
                    NavigationLink { EditorView(scope.root.appendingPathComponent(match.path), workspace: workspace, line: match.line) } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(match.text.trimmingCharacters(in: .whitespaces)).font(.system(.footnote, design: .monospaced)).lineLimit(2)
                            Text("\(match.path), line \(match.line)").font(.caption).foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 2)
                    }
                }
                if matches.isEmpty { EmptyPage(title: "No Results", symbol: "magnifyingglass", text: "Type at least two letters. Xphone looks in all of the project's text files.").bareRow() }
            }
        }
        .moves(with: items)
        .navigationTitle(folder.lastPathComponent)
        .navigationBarTitleDisplayMode(isRoot ? .large : .inline)
        .modifier(FileSearch(text: $search, isShown: $isSearching))
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                Button { isSearching = true } label: { Label("Search in Files", systemImage: "magnifyingglass") }.keyboardShortcut("f")
                Menu {
                    Button { begin(.file, "New.swift") } label: { Label("New File", systemImage: "doc.badge.plus") }
                    Button { begin(.view, "NewView") } label: { Label("New SwiftUI View", systemImage: "square.stack") }
                    Button { begin(.folder, "New Folder") } label: { Label("New Folder", systemImage: "folder.badge.plus") }
                    Button { isImporting = true } label: { Label("Import Files", systemImage: "square.and.arrow.down") }
                } label: { Label("Add", systemImage: "plus") }
            }
        }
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
    }

    @ViewBuilder private func destination(_ item: URL) -> some View {
        if scope.isFolder(item) {
            if item.pathExtension == "xcassets" { CatalogView(workspace: workspace, folder: item) } else { FolderView(workspace: workspace, folder: item) }
        } else if PictureView.types.contains(item.pathExtension.lowercased()) { PictureView(url: item) }
        else if item.pathExtension.lowercased() == "plist" { PlistView(url: item, workspace: workspace) }
        else { EditorView(item, workspace: workspace) }
    }

    private func row(_ item: Item) -> some View {
        let url = item.id, look = FileLook(url, isFolder: item.isFolder)
        return NavigationLink { destination(url) } label: {
            HStack(spacing: 8) {
                TileRow(look.title, item.detail, look.symbol, look.color)
                if edited.contains(scope.relative(url)) { Chip("Edited", .orange) }
            }
        }
        .swipeActions { Button { doomed = url } label: { Label("Delete", systemImage: "trash") }.tint(.red) }
        .contextMenu {
            Button { name = url.lastPathComponent; naming = .rename(url) } label: { Label("Rename", systemImage: "pencil") }
            Button { duplicate(url) } label: { Label("Duplicate", systemImage: "plus.square.on.square") }
            Button { app.sharing = .init(file: url) } label: { Label("Share", systemImage: "square.and.arrow.up") }
            Button(role: .destructive) { doomed = url } label: { Label("Delete", systemImage: "trash") }
        }
        .confirmationDialog("Delete \(url.lastPathComponent)?", isPresented: .init(get: { doomed == url }, set: { if !$0 { doomed = nil } }), titleVisibility: .visible) {
            Button("Delete", role: .destructive) { remove(url) }
        }
    }

    private func reload() {
        items = ((try? scope.children(of: folder)) ?? []).map { url in
            guard scope.isFolder(url) else { return Item(id: url, isFolder: false, detail: nil) }
            let count = url.pathExtension == "xcassets" ? (try? CatalogEditor(url).items().count) ?? 0 : (try? scope.children(of: url).count) ?? 0
            return Item(id: url, isFolder: true, detail: count == 1 ? "1 item" : "\(count) items")
        }
        isLoaded = true
        let sync = workspace.sync
        guard sync.repository != nil else { return edited = [] }
        Task {
            let changes = await Task.detached(priority: .utility) { try? sync.status() }.value
            edited = Set((changes?.added ?? []) + (changes?.changed ?? []))
        }
    }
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
        let folder = folder, scope = scope
        isBringing = true
        Task {
            defer { isBringing = false; reload() }
            do {
                for file in files {
                    let target = folder.appendingPathComponent(file.lastPathComponent)
                    let new = try await Task.detached(priority: .userInitiated) {
                        try Live.reading(file) { try FileManager.default.copyItem(at: $0, to: target) }
                        return scope.isFolder(target) ? try scope.files(in: target) : [target]
                    }.value
                    try update { editor in for file in new { try editor.add(file) } }
                }
            } catch { app.show(error) }
        }
    }
}

/// A file's name, picture and colour in lists. Swift files are orange, folders blue, and pictures teal.
struct FileLook {
    let title: String, symbol: String, color: Color

    init(_ url: URL, isFolder: Bool) {
        let kind = url.pathExtension.lowercased()
        title = kind == "xcassets" ? url.deletingPathExtension().lastPathComponent : url.lastPathComponent
        if isFolder {
            (symbol, color) = ["xcassets": ("photo.on.rectangle.angled", Color.teal), "xcodeproj": ("hammer.fill", .indigo), "icon": ("app.fill", .teal)][kind] ?? ("folder.fill", .blue)
        } else if PictureView.types.contains(kind) { (symbol, color) = ("photo.fill", .teal) } else {
            (symbol, color) = ["swift": ("swift", Color.orange), "c": ("c.square.fill", .blue), "m": ("m.square.fill", .blue), "mm": ("m.square.fill", .blue),
                               "cpp": ("c.square.fill", .blue), "h": ("h.square.fill", .purple), "json": ("curlybraces", .gray), "plist": ("list.bullet", .gray),
                               "yml": ("shippingbox.fill", .gray), "md": ("text.alignleft", .gray), "resolved": ("lock.fill", .gray)][kind] ?? ("doc.fill", .gray)
        }
    }
}

/// A search field that comes when it is asked for, and otherwise by pulling the list down.
private struct FileSearch: ViewModifier {
    @Binding var text: String
    @Binding var isShown: Bool
    func body(content: Content) -> some View {
        if #available(iOS 17, *) {
            content.searchable(text: $text, isPresented: $isShown, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "Search in Files")
                .textInputAutocapitalization(.never).autocorrectionDisabled()
        } else {
            content.searchable(text: $text, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search in Files")
                .textInputAutocapitalization(.never).autocorrectionDisabled()
        }
    }
}

struct PictureView: View {
    static let types = ["png", "jpg", "jpeg", "heic", "gif", "webp", "pdf", "svg"]
    let url: URL
    var body: some View {
        Group {
            if let image = Live.picture(url) {
                VStack(spacing: 12) {
                    Image(uiImage: image).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous)).padding()
                    if !["pdf", "svg"].contains(url.pathExtension.lowercased()) {
                        Text("\(Int(image.size.width * image.scale)) × \(Int(image.size.height * image.scale)) pixels").foregroundStyle(.secondary)
                    }
                }
            } else { EmptyPage(title: "Can't Be Shown", symbol: "photo", text: "Xphone can't read this picture.") }
        }
        .navigationTitle(url.lastPathComponent)
    }
}

// MARK: Build

struct BuildView: View {
    @ObservedObject var workspace: Workspace
    @EnvironmentObject private var app: AppModel
    @State private var showsLog = false
    @State private var version: String?
    @ScaledMetric(relativeTo: .largeTitle) private var ring: CGFloat = 168

    private var errors: [Diagnostic] { workspace.issues.filter { $0.severity == .error } }
    private var others: [Diagnostic] { workspace.issues.filter { $0.severity != .error } }

    var body: some View {
        List {
            switch workspace.state {
            case .idle: idle
            case .working: working
            case .built(let ipa): built(ipa)
            case .failed(let text): failed(text)
            }
            if !others.isEmpty { Section("Warnings") { issues(others) }.headerProminence(.increased) }
            if !workspace.warnings.isEmpty {
                Section("Left Out") { ForEach(workspace.warnings, id: \.self) { TileRow($0, nil, "minus.circle.fill", .gray) } }.headerProminence(.increased)
            }
        }
        .moves(with: workspace.outcome)
        .moves(with: workspace.clock?.steps.count)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button { showsLog = true } label: { Label("Full Log", systemImage: "doc.plaintext") }.disabled(workspace.log.isEmpty)
            }
        }
        .sheet(isPresented: $showsLog) { TextPage(title: "Log", text: workspace.log) }
        .task(id: workspace.outcome) {
            let folder = workspace.folder
            version = await Task.detached(priority: .utility) { try? Project.read(folder).version }.value
        }
    }

    private var title: String {
        switch workspace.state {
        case .working: return "Building"
        case .failed: return workspace.failure
        default: return "Build"
        }
    }

    // MARK: Before a build

    @ViewBuilder private var idle: some View {
        Section {
            card {
                ProjectTile(folder: workspace.folder, side: 92)
                VStack(spacing: 4) {
                    Text(workspace.name).font(.title2.bold())
                    Text(workspace.lastBuilt.map { "Built " + $0.formatted(.relative(presentation: .named)) } ?? "Not built yet").font(.subheadline).foregroundStyle(.secondary)
                }
                if app.sdk == .ready { WideButton("Build IPA", "hammer.fill", isMain: true, action: workspace.startBuild).keyboardShortcut("b") } else {
                    Text("Xphone needs the iOS SDK before it can build.").font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    WideButton("Open Settings", "gearshape", isMain: true) { app.current = nil; app.showsSettings = true }
                }
            }
        } footer: { Text("The IPA is unsigned. Sign it in your installer.") }
        kind
    }

    private var kind: some View {
        Section {
            Picker("Kind", selection: .init(get: { workspace.isDebug }, set: { workspace.isDebug = $0 })) {
                Text("Final").tag(false)
                Text("Debug").tag(true)
            }
            .pickerStyle(.segmented).bareRow()
        } footer: { if workspace.isDebug { Text("A debug build includes the code marked #if DEBUG and uses the project's Debug settings.") } }
    }

    // MARK: During a build

    @ViewBuilder private var working: some View {
        Section {
            TimelineView(.periodic(from: Date(), by: 1)) { time in
                VStack(spacing: 14) {
                    ZStack {
                        ProgressRing(part: workspace.part(at: time.date), width: 13)
                        VStack(spacing: 2) {
                            Text(BuildClock.text(workspace.clock?.seconds(at: time.date) ?? 0)).font(.system(size: 44, weight: .bold, design: .rounded)).monospacedDigit().minimumScaleFactor(0.6).lineLimit(1)
                            if let usual = workspace.usualTime { Text("Last time \(BuildClock.text(usual))").font(.footnote).foregroundStyle(.secondary).minimumScaleFactor(0.6).lineLimit(1) }
                        }
                    }
                    .padding(.horizontal, 4).frame(width: ring, height: ring)
                    .accessibilityElement(children: .combine)
                    if #available(iOS 26, *) { Text("You can leave Xphone. The build goes on.").font(.subheadline).foregroundStyle(.secondary) } else {
                        Text("Keep Xphone open while it builds.").font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity).padding(.vertical, 8)
            }
            .bareRow()
        }
        Section {
            if let steps = workspace.clock?.steps {
                ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                    let isNow = index == steps.count - 1
                    HStack(spacing: 14) {
                        if isNow { ProgressRing(part: nil).frame(width: 24, height: 24) } else {
                            Image(systemName: "checkmark.circle.fill").font(.title3).foregroundStyle(.green).frame(minWidth: 24).accessibilityLabel("Done")
                        }
                        Text(step.name).fontWeight(isNow ? .semibold : .regular)
                        Spacer()
                        if !isNow { Text(BuildClock.text(step.seconds)).font(.subheadline).foregroundStyle(.secondary).monospacedDigit() }
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            ForEach(Array(workspace.upcoming.enumerated()), id: \.offset) { _, step in
                HStack(spacing: 14) {
                    Image(systemName: "circle").font(.title3).foregroundStyle(.tertiary).frame(minWidth: 24).accessibilityHidden(true)
                    Text(step).foregroundStyle(.secondary)
                }
            }
        }
        Section { WideButton(workspace.isStopping ? "Stopping" : "Stop", "stop.fill", action: workspace.stopBuild).disabled(workspace.isStopping).bareRow() } footer: {
            if workspace.isStopping { Text("The compiler can't be broken off, so the build ends after the step that is running.") }
        }
    }

    // MARK: After a build

    @ViewBuilder private func built(_ ipa: URL) -> some View {
        let size = (try? ipa.resourceValues(forKeys: [.fileSizeKey]))?.fileSize.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) }
        Section {
            card {
                ProjectTile(folder: workspace.folder, side: 92)
                    .overlay(alignment: .bottomTrailing) {
                        Image(systemName: "checkmark.circle.fill").font(.system(size: 32)).foregroundStyle(.white, .green).offset(x: 9, y: 9).jumps(with: workspace.lastBuilt)
                    }
                VStack(spacing: 4) {
                    Text("\(workspace.name) is ready").font(.title2.bold()).multilineTextAlignment(.center)
                    Text([version.map { "Version " + $0 }, size, "not signed"].compactMap { $0 }.joined(separator: ", ")).font(.subheadline).foregroundStyle(.secondary)
                }
                VStack(spacing: 10) {
                    WideButton("Export IPA", "square.and.arrow.up", isMain: true) { app.sharing = .init(file: ipa) }
                    WideButton("Build Again", action: workspace.startBuild).keyboardShortcut("b")
                }
            }
        }
        kind
        Section("After the Build") {
            Button(action: workspace.askToReport) { TileRow("Tell Claude", "Sends a report through GitHub", "paperplane.fill", .blue) }
            Button { showsLog = true } label: { TileRow("Full Log", workspace.clock.map { "The build took " + BuildClock.text($0.seconds()) }, "doc.plaintext.fill", .gray) }
        }
        .headerProminence(.increased)
    }

    @ViewBuilder private func failed(_ text: String) -> some View {
        Section {
            if errors.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    TileRow("Build Stopped", workspace.clock.map { "After " + BuildClock.text($0.seconds()) }, "xmark.octagon.fill", .red)
                    Text(text).font(.system(.footnote, design: .monospaced)).textSelection(.enabled)
                }
            } else { issues(errors) }
        } footer: { if !errors.isEmpty, let clock = workspace.clock { Text("Stopped after \(BuildClock.text(clock.seconds())).") } }
        Section {
            VStack(spacing: 10) {
                WideButton("Send to Claude", "paperplane.fill", isMain: true, action: workspace.askToReport).disabled(!workspace.canReport)
                WideButton("Build Again", action: workspace.startBuild).keyboardShortcut("b")
            }
            .bareRow()
        }
        if app.sdk != .ready { Section { Text("The iOS SDK is missing. Add it in Settings, on the first screen.").foregroundStyle(.secondary) } }
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(spacing: 18, content: content).frame(maxWidth: .infinity).padding(.vertical, 12)
    }

    private func issues(_ list: [Diagnostic]) -> some View {
        ForEach(Array(list.enumerated()), id: \.offset) { _, issue in
            let file = URL(fileURLWithPath: issue.file)
            if FileManager.default.fileExists(atPath: file.path), file.resolvingSymlinksInPath().path.hasPrefix(workspace.scope.root.path + "/") {
                NavigationLink { EditorView(file, workspace: workspace, line: issue.line) } label: { IssueRow(issue: issue, scope: workspace.scope) }
            } else { IssueRow(issue: issue, scope: nil) }
        }
    }
}

/// A message from the compiler, and for errors the lines that it is about.
private struct IssueRow: View {
    let issue: Diagnostic, scope: FileScope?
    @State private var lines: [(number: Int, text: String)] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                switch issue.severity {
                case .error: Image(systemName: "exclamationmark.octagon.fill").foregroundStyle(.red).accessibilityLabel("Error")
                case .warning: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).accessibilityLabel("Warning")
                case .note: Image(systemName: "info.circle.fill").foregroundStyle(.secondary).accessibilityLabel("Note")
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(issue.message).font(.callout.weight(.semibold))
                    Text("\((issue.file as NSString).lastPathComponent), line \(issue.line)").font(.subheadline).foregroundStyle(.secondary)
                }
            }
            if !lines.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(lines, id: \.number) { line in
                        HStack(spacing: 10) {
                            Text("\(line.number)").foregroundStyle(.secondary)
                            Text(line.text).lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .background(line.number == issue.line ? Color.red.opacity(0.14) : Color.clear)
                    }
                }
                .font(.system(.footnote, design: .monospaced))
                .background(Color.primary.opacity(0.05)).clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .accessibilityHidden(true)
            }
        }
        .padding(.vertical, 4)
        .task {
            guard issue.severity == .error, let scope else { return }
            let file = URL(fileURLWithPath: issue.file), line = issue.line
            lines = await Task.detached(priority: .utility) {
                let all = ((try? scope.text(of: file)) ?? "").components(separatedBy: "\n")
                return [line - 1, line].filter { all.indices.contains($0 - 1) }.map { ($0, all[$0 - 1]) }
            }.value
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
                .font(.system(.caption, design: .monospaced)).textSelection(.enabled).padding()
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button { UIPasteboard.general.string = text } label: { Label("Copy", systemImage: "doc.on.doc") } }
                ToolbarItem(placement: .confirmationAction) { DoneButton { dismiss() } }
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
    @State private var hasPackages = false

    var body: some View {
        Form {
            Section {
                VStack(spacing: 12) {
                    if let icon = project?.icon, let image = Live.picture(icon) {
                        Image(uiImage: image).resizable().frame(width: 92, height: 92).clipShape(RoundedRectangle(cornerRadius: 21, style: .continuous)).accessibilityLabel("The app's icon")
                    } else { ProjectTile(folder: workspace.folder, side: 92) }
                    if project?.icon?.pathExtension == "icon" {
                        Text("Made in Icon Composer. Xphone draws it flat, without the glass effect.").font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    } else { PhotosPicker("Change Icon", selection: $picked, matching: .images).font(.subheadline.weight(.semibold)) }
                }
                .frame(maxWidth: .infinity).bareRow()
            }
            if let problem { Section { Label(problem, systemImage: "exclamationmark.triangle.fill").ink(.red) } }
            if apps.count > 1 {
                Section {
                    Picker("App to Build", selection: .init(get: { chosen }, set: { choose($0) })) {
                        ForEach(apps) { item in Text(name(of: item)).tag(Project.App?.some(item)) }
                    }
                } footer: { Text("This folder has \(apps.count) iPhone apps. The choice stays on this iPhone.") }
            }
            Section {
                field("Name", \.displayName)
                field("Bundle ID", \.bundleIdentifier)
                field("Version", \.version)
                field("Build", \.buildNumber)
                field("Minimum iOS", \.deploymentTarget)
                if canSave { Button("Save", action: save).fontWeight(.semibold) }
            } footer: {
                if place == .spec { Text("These settings are saved in project.yml. Everything else in that file stays as it is.") }
                if place == .none { Text("This folder has no Xcode project, so its settings come from the folder's name.") }
            }
            if hasPackages {
                Section {
                    Button("Update Packages", action: updatePackages).disabled(workspace.isBuilding)
                    if let packageNote { Text(packageNote).font(.footnote).foregroundStyle(.secondary) }
                } header: { Text("Packages") } footer: { Text("Builds always use the versions in Package.resolved. This looks for newer ones that the project's rules allow.") }
            }
            Section {
                Toggle("Save App Messages", isOn: .init(get: { workspace.keepsLog }, set: { workspace.keepsLog = $0 }))
                // One file window for each button, because a view can have only one.
                Button("Read App Log") { isImportingLog = true }
                    .fileImporter(isPresented: $isImportingLog, allowedContentTypes: [.plainText]) {
                        if case .success(let file) = $0 { workspace.askToReport(log: file) }
                    }
                Button("Read Crash File") { isImportingCrash = true }
                    .fileImporter(isPresented: $isImportingCrash, allowedContentTypes: [.item]) {
                        if case .success(let file) = $0 { app.readCrash(file, for: workspace) }
                    }
            } header: { Text("Testing") } footer: {
                Text("With this on, the app keeps \(LogKeeper.fileName) in its own folder in the Files app. Turn it off for the final build. Crash files are in the iPhone's Settings, under Privacy & Security, Analytics & Improvements, Analytics Data.")
            }
            if let project {
                Section("Parts") {
                    LabeledContent("Code Files", value: "\(project.swiftFiles.count + project.nativeFiles.count)")
                    ForEach(project.libraries, id: \.name) { LabeledContent($0.name, value: "library") }
                    ForEach(project.extensions, id: \.name) { LabeledContent($0.name, value: "extension") }
                    ForEach(project.warnings, id: \.self) { Text($0).font(.footnote).foregroundStyle(.secondary) }
                }
            }
        }
        .navigationTitle("Project")
        .navigationBarTitleDisplayMode(.large)
        .moves(with: canSave)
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

    private var canSave: Bool { place != .none && values != nil && values != project.map(AppSettings.init) }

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
        Task { await readProject() }
    }

    /// A large project takes a moment to read, so this happens away from the screen's thread.
    private func readProject() async {
        let folder = workspace.folder
        let found = await Task.detached(priority: .userInitiated) {
            (place: Project.settingsPlace(of: folder), apps: (try? Project.apps(in: folder)) ?? [], chosen: (try? Project.chosenApp(in: folder)) ?? nil,
             hasPackages: PackageStore.hasPackages(folder), project: Result { try Project.read(folder) })
        }.value
        (place, apps, chosen, hasPackages) = (found.place, found.apps, found.chosen, found.hasPackages)
        switch found.project {
        case .success(let new): (project, problem, values) = (new, nil, AppSettings(new))
        case .failure(let error): (project, problem, values) = (nil, error.localizedDescription, nil)
        }
    }

    private func save() {
        // project.yml may be open in an editor.
        NotificationCenter.default.post(name: EditorDocument.saveAll, object: nil)
        app.attempt { try values?.save(in: workspace.folder) }
        NotificationCenter.default.post(name: EditorDocument.reloadAll, object: nil)
        Task {
            await readProject()
            if let wrong = project?.settingsProblem { problem = wrong }
        }
    }
}
