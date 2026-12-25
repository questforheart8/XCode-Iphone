import SwiftUI
import UniformTypeIdentifiers
import XphoneCore

@main
struct XphoneApp: App {
    @StateObject private var app = AppModel.shared

    init() { BackgroundWork.shared.register() }

    var body: some Scene {
        WindowGroup {
            RootView()
            .environmentObject(app)
            .onOpenURL { app.receive($0) }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in app.reload() }
            .modifier(TopSheets(app: app))
        }
    }
}

/// The list of projects, or one project.
private struct RootView: View {
    @EnvironmentObject private var app: AppModel
    @AppStorage("wasWelcomed") private var wasWelcomed = false

    var body: some View {
        ZStack {
            // A project has its own tabs, so it takes the place of the list.
            if let folder = app.current {
                ProjectView(workspace: app.workspace(for: folder)).id(folder).transition(.opacity.combined(with: .scale(scale: 0.94)))
            } else if !wasWelcomed, app.sdk == .missing, app.projects.isEmpty {
                WelcomeView { wantsSDK in
                    wasWelcomed = true
                    app.showsSettings = wantsSDK
                }
                .transition(.opacity)
            } else { NavigationStack { ProjectsView() }.transition(.opacity) }
        }
        .moves(with: app.current)
        .moves(with: wasWelcomed)
    }
}

/// The report, share and message windows, which any screen can ask for.
private struct TopSheets: ViewModifier {
    @ObservedObject var app: AppModel

    func body(content: Content) -> some View {
        content
            .sheet(item: $app.report) { request in
                ReportView(request: request).environmentObject(app).onDisappear { request.finish(false) }
            }
            .sheet(item: $app.sharing) { ShareSheet(file: $0.file) }
            .alert(item: $app.notice) { Alert(title: Text($0.title), message: Text($0.text)) }
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let file: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [file], applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

struct ProjectsView: View {
    @EnvironmentObject private var app: AppModel
    @State private var showsNew = false
    @State private var showsClone = false
    @State private var isImporting = false
    @State private var doomed: URL?
    @State private var search = ""
    @Namespace private var space

    private var found: [URL] { search.isEmpty ? app.projects : app.projects.filter { $0.lastPathComponent.localizedCaseInsensitiveContains(search) } }

    var body: some View {
        List {
            if search.isEmpty {
                if app.sdk != .ready { Section { SDKCard { app.showsSettings = true } } }
                if let name = app.importing { Section { HStack(spacing: 14) { ProgressView(); Text("Bringing in \(name)") }.accessibilityElement(children: .combine) } }
                if let latest = app.latestProject { Section { LatestCard(workspace: app.workspace(for: latest)).bareRow() } }
            }
            if app.projects.isEmpty {
                Section {
                    EmptyPage(title: "No Projects Yet", symbol: "hammer", text: "Start a new app, or bring one from GitHub or the Files app.") {
                        VStack(spacing: 10) {
                            WideButton("New Project", "plus", isMain: true) { showsNew = true }
                            WideButton("Get from GitHub", "arrow.down") { showsClone = true }
                            WideButton("Import Folder or Zip", "square.and.arrow.down") { isImporting = true }
                        }
                        .frame(maxWidth: 320)
                    }
                    .bareRow()
                }
            } else if found.isEmpty {
                EmptyPage(title: "No Results", symbol: "magnifyingglass", text: "No project has \u{201C}\(search)\u{201D} in its name.").bareRow()
            } else {
                Section(search.isEmpty ? "All Projects" : "Projects") {
                    ForEach(found, id: \.self) { folder in
                        Button { open(folder) } label: { ProjectRow(folder: folder, repository: app.gitHub(at: folder).repository, hasNews: app.news.contains(folder)) }
                            .swipeActions { Button { doomed = folder } label: { Label("Delete", systemImage: "trash") }.tint(.red) }
                            .contextMenu {
                                Button { open(folder) } label: { Label("Open", systemImage: "folder") }
                                Button { open(folder); app.workspace(for: folder).startBuild() } label: { Label("Build", systemImage: "hammer") }
                                Button(role: .destructive) { doomed = folder } label: { Label("Delete", systemImage: "trash") }
                            }
                            // On the row itself, because a question appears beside what it is about.
                            .confirmationDialog("Delete \(folder.lastPathComponent)?", isPresented: .init(get: { doomed == folder }, set: { if !$0 { doomed = nil } }), titleVisibility: .visible) {
                                Button("Delete from This iPhone", role: .destructive) { app.delete(folder) }
                            } message: { Text("Changes that aren't on GitHub are lost.") }
                    }
                }
                .headerProminence(.increased)
            }
            if search.isEmpty {
                Section { NavigationLink { TerminalView(model: app.terminal, folder: nil) } label: { TileRow("Terminal", nil, "terminal.fill", .gray) } }
            }
        }
        .moves(with: app.projects)
        .moves(with: app.importing)
        .navigationTitle("Projects")
        .task { await app.lookForNews() }
        .refreshable { app.reload(); await app.lookForNews() }
        .searchable(text: $search, prompt: "Search Projects")
        .modifier(ProjectBars(space: space, showSettings: { app.showsSettings = true }) { add })
        .sheet(isPresented: $showsNew) { NewProjectView().environmentObject(app).growsOut(of: "add", in: space) }
        .sheet(isPresented: $showsClone) { CloneView().environmentObject(app).growsOut(of: "add", in: space) }
        .sheet(isPresented: $app.showsSettings) { SettingsView().environmentObject(app).growsOut(of: "settings", in: space) }
        .fileImporter(isPresented: $isImporting, allowedContentTypes: [.folder, .zip]) { result in
            if case .success(let url) = result { app.importProject(url) }
        }
    }

    private func open(_ folder: URL) { app.current = folder }

    private var add: some View {
        Menu {
            Button { showsNew = true } label: { Label("New Project", systemImage: "plus") }
            Button { showsClone = true } label: { Label("Get from GitHub", systemImage: "arrow.down.circle") }
            Button { isImporting = true } label: { Label("Import Folder or Zip", systemImage: "square.and.arrow.down") }
        } label: { Label("Add", systemImage: "plus") }
    }
}

/// Settings at the top, and Search and Add side by side at the bottom, where a thumb reaches them. Before iOS 26, Add is at the
/// top too. The pages that the buttons open grow out of them.
private struct ProjectBars<Add: View>: ViewModifier {
    let space: Namespace.ID, showSettings: () -> Void
    @ViewBuilder let add: () -> Add
    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content.toolbar {
                ToolbarItem(placement: .navigationBarTrailing) { settings }.matchedTransitionSource(id: "settings", in: space)
                DefaultToolbarItem(kind: .search, placement: .bottomBar)
                ToolbarSpacer(.fixed, placement: .bottomBar)
                ToolbarItem(placement: .bottomBar) { add().buttonStyle(.glassProminent) }.matchedTransitionSource(id: "add", in: space)
            }
        } else {
            content.toolbar { ToolbarItemGroup(placement: .navigationBarTrailing) { add(); settings } }
        }
    }
    private var settings: some View { Button(action: showSettings) { Label("Settings", systemImage: "gearshape") } }
}

/// The project that was open last, in its own colours.
private struct LatestCard: View {
    @ObservedObject var workspace: Workspace
    @EnvironmentObject private var app: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                ProjectTile(folder: workspace.folder, side: 60, isOnColor: true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(workspace.name).font(.title2.bold()).lineLimit(2)
                    Text(status).font(.subheadline)
                }
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)
            HStack(spacing: 10) {
                Button(action: open) {
                    Text("Open").fontWeight(.semibold).foregroundStyle(colors.bottom).frame(maxWidth: .infinity, minHeight: 48)
                        .background(Color.white, in: Capsule())
                }
                Button { if workspace.isBuilding { workspace.stopBuild() } else { workspace.wantsBuildPage = true; open(); workspace.startBuild() } } label: {
                    Image(systemName: workspace.isBuilding ? "stop.fill" : "hammer.fill").font(.title3).frame(width: 48, height: 48)
                        .background(Color.white.opacity(0.22), in: Circle())
                }
                .accessibilityLabel(workspace.isBuilding ? "Stop the build" : "Build \(workspace.name)")
            }
            .buttonStyle(.plain)
        }
        .foregroundStyle(.white)
        .padding(18)
        .background(colors.gradient, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture(perform: open)
    }

    private var colors: ProjectColors { ProjectColors(workspace.name) }
    private func open() { app.current = workspace.folder }

    private var status: String {
        switch workspace.state {
        case .working(let step): return step
        case .failed: return workspace.failure
        default:
            if app.news.contains(workspace.folder) { return "New code on GitHub" }
            return workspace.lastBuilt.map { "Built " + $0.formatted(.relative(presentation: .named)) } ?? "Not built yet"
        }
    }
}

private struct ProjectRow: View {
    let folder: URL, repository: String?, hasNews: Bool

    var body: some View {
        HStack(spacing: 8) {
            TileRow(title: folder.lastPathComponent, detail: repository ?? "Only on this iPhone") { ProjectTile(folder: folder) }
            if hasNews { Chip("New Code", .accentColor) }
            Image(systemName: "chevron.forward").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary).accessibilityHidden(true)
        }
    }
}

/// Says that the SDK is missing or on its way.
private struct SDKCard: View {
    let open: () -> Void
    @EnvironmentObject private var app: AppModel

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 12) {
                TileRow(title: app.sdkWork?.text ?? ([.missing, .incomplete].contains(app.sdk) ? "Add the iOS SDK" : "Finish the iOS SDK"),
                        detail: app.sdkWork == nil ? "Xphone needs it once, before the first build" : "Keep Xphone open") { IconTile("shippingbox.fill", .blue, side: 44) }
                if let work = app.sdkWork { if let part = work.part { ProgressView(value: part) } else { ProgressView().frame(maxWidth: .infinity) } }
            }
        }
        .buttonStyle(.plain)
    }
}

/// What a person sees first: what Xphone is, and the three steps to a first app.
struct WelcomeView: View {
    let done: (Bool) -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 40) {
                VStack(spacing: 22) {
                    XphoneMark().frame(width: 104, height: 104)
                    Text("Build apps on your iPhone").font(.largeTitle.bold()).multilineTextAlignment(.center)
                }
                VStack(alignment: .leading, spacing: 26) {
                    step("shippingbox.fill", .blue, "Add the iOS SDK", "Choose the Xcode file that you downloaded from Apple. Xphone needs it once.")
                    step("arrow.triangle.branch", .indigo, "Connect GitHub", "Claude's code comes in, and your reports go back.")
                    step("hammer.fill", .orange, "Make your first app", "Start from a template, or open an app that you have.")
                }
            }
            .padding(.horizontal, 28).padding(.top, 56).padding(.bottom, 24).frame(maxWidth: 520).frame(maxWidth: .infinity)
        }
        .bottomBar {
            VStack(spacing: 10) {
                WideButton("Add the iOS SDK", isMain: true, floats: true) { done(true) }
                Button("Set Up Later") { done(false) }.fontWeight(.semibold).frame(minHeight: 44)
            }
            .padding(.horizontal, 28).padding(.vertical, 8).frame(maxWidth: 520)
        }
    }

    private func step(_ symbol: String, _ color: Color, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 16) {
            IconTile(symbol, color, side: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(text).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Xphone's icon, drawn, because an app can't read its own icon.
private struct XphoneMark: View {
    var body: some View {
        GeometryReader { place in
            let side = place.size.width
            ZStack {
                RoundedRectangle(cornerRadius: side * 0.225, style: .continuous)
                    .fill(LinearGradient(colors: [Color(red: 0.12, green: 0.44, blue: 1), Color(red: 0.23, green: 0.18, blue: 0.74)], startPoint: .top, endPoint: .bottom))
                RoundedRectangle(cornerRadius: side * 0.1, style: .continuous).stroke(Color.white, lineWidth: side * 0.05)
                    .frame(width: side * 0.38, height: side * 0.68)
                Image(systemName: "xmark").font(.system(size: side * 0.24, weight: .bold)).foregroundStyle(.white)
            }
        }
        .shadow(color: .indigo.opacity(0.35), radius: 18, y: 12)
        .accessibilityHidden(true)
    }
}

struct NewProjectView: View {
    @EnvironmentObject private var app: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var name = "MyApp"
    @State private var identifier = ""
    @State private var template = ProjectTemplate.swiftUI
    @State private var problem: String?
    @AppStorage("identifierPrefix") private var prefix = "com.example"

    private var suggested: String {
        prefix + "." + name.filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $name).font(.title2.bold()).multilineTextAlignment(.center).submitLabel(.done).padding(.vertical, 8)
                }
                Section {
                    Picker("Kind", selection: $template) { ForEach(ProjectTemplate.allCases) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented)
                }
                .bareRow()
                Section {
                    TextField(suggested, text: $identifier).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                } header: { Text("Bundle ID") } footer: { Text(problem ?? "Every app needs its own. Two apps with the same one replace each other.") }
            }
            .halfSheet()
            .navigationTitle("New Project")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { CancelButton { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Create", action: create).disabled(name.isEmpty) }
            }
        }
    }

    private func create() {
        do {
            let id = identifier.isEmpty ? suggested : identifier
            let folder = try template.create(named: name.trimmingCharacters(in: .whitespaces), bundleIdentifier: id, in: AppModel.projectsFolder)
            if let dot = id.lastIndex(of: ".") { prefix = String(id[..<dot]) }
            app.reload()
            dismiss()
            app.current = folder
        } catch {
            problem = error.localizedDescription
        }
    }
}

struct CloneView: View {
    @EnvironmentObject private var app: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var known: [String] = []
    @State private var isBusy = false
    @State private var problem: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("owner/name", text: $name).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                    if isBusy { ProgressView("Copying") }
                    if let problem { Text(problem).ink(.red) }
                } footer: {
                    if !app.hasToken { Text("Public repositories open without a token. Add one in Settings for private ones, and to send changes.") }
                }
                if !known.isEmpty {
                    Section("Your Repositories") {
                        ForEach(known, id: \.self) { item in
                            Button { name = item } label: {
                                HStack {
                                    TileRow(item, nil, "arrow.triangle.branch", .indigo)
                                    if item == name { Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(Color.accentColor) }
                                }
                            }
                        }
                    }
                }
            }
            .halfSheet()
            .navigationTitle("Get from GitHub")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { CancelButton { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Get", action: clone).disabled(name.isEmpty || isBusy) }
            }
            .task {
                if app.hasToken { known = (try? await app.gitHub(at: AppModel.projectsFolder).repositories()) ?? [] }
            }
            .interactiveDismissDisabled(isBusy)
        }
    }

    private func clone() {
        isBusy = true
        Task {
            do {
                let folder = try await app.clone(name)
                dismiss()
                app.current = folder
            } catch {
                problem = error.localizedDescription
            }
            isBusy = false
        }
    }
}
