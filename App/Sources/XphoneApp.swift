import SwiftUI
import UniformTypeIdentifiers
import XphoneCore

@main
struct XphoneApp: App {
    @StateObject private var app = AppModel.shared

    init() { BackgroundWork.shared.register() }

    var body: some Scene {
        WindowGroup {
            Group {
                // A project has its own tabs, so it takes the place of the list.
                if let folder = app.current { ProjectView(workspace: app.workspace(for: folder)).id(folder) } else { NavigationStack { ProjectsView() } }
            }
            .environmentObject(app)
            .onOpenURL { app.receive($0) }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in app.reload() }
            .modifier(TopSheets(app: app))
        }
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
    @State private var showsSettings = false
    @State private var isImporting = false
    @State private var doomed: URL?
    @State private var search = ""

    private var found: [URL] { search.isEmpty ? app.projects : app.projects.filter { $0.lastPathComponent.localizedCaseInsensitiveContains(search) } }

    var body: some View {
        List {
            if app.sdk != .ready {
                Section {
                    Button { showsSettings = true } label: {
                        Label(app.sdkWork?.text ?? (app.sdk == .missing ? "Add the iOS SDK before you build" : "Finish preparing the iOS SDK"),
                              systemImage: "shippingbox")
                    }
                }
            }
            Section {
                if app.projects.isEmpty { Text("Make a project, or get one from GitHub, with the plus button.").foregroundStyle(.secondary) }
                else if found.isEmpty { Text("Nothing found.").foregroundStyle(.secondary) }
                ForEach(found, id: \.self) { folder in
                    Button { app.current = folder } label: { ProjectRow(folder: folder, repository: app.gitHub(at: folder).repository) }
                        .swipeActions { Button("Delete") { doomed = folder }.tint(.red) }
                }
            }
            Section {
                NavigationLink { TerminalView(model: app.terminal, folder: nil) } label: { Label("Terminal", systemImage: "terminal") }
            }
        }
        .navigationTitle("Xphone")
        .refreshable { await app.reload() }
        .toolbar {
            ToolbarItem(placement: .navigationBarLeading) {
                Button { showsSettings = true } label: { Label("Settings", systemImage: "gearshape") }
            }
        }
        .searchable(text: $search, prompt: "Search projects")
        .modifier(AddBar { add })
        .sheet(isPresented: $showsNew) { NewProjectView().environmentObject(app) }
        .sheet(isPresented: $showsClone) { CloneView().environmentObject(app) }
        .sheet(isPresented: $showsSettings) { SettingsView().environmentObject(app) }
        .fileImporter(isPresented: $isImporting, allowedContentTypes: [.folder, .zip]) { result in
            if case .success(let url) = result { app.importProject(url) }
        }
        .confirmationDialog("Delete \(doomed?.lastPathComponent ?? "")?", isPresented: .init(get: { doomed != nil }, set: { if !$0 { doomed = nil } }),
                            titleVisibility: .visible, presenting: doomed) { folder in
            Button("Delete from this iPhone", role: .destructive) { app.delete(folder) }
        } message: { _ in
            Text("Changes that aren't on GitHub are lost.")
        }
    }

    private var add: some View {
        Menu {
            Button { showsNew = true } label: { Label("New project", systemImage: "plus") }
            Button { showsClone = true } label: { Label("Get from GitHub", systemImage: "arrow.down.circle") }
            Button { isImporting = true } label: { Label("Import a folder or zip", systemImage: "square.and.arrow.down") }
        } label: { Label("Add", systemImage: "plus") }
    }
}

/// Search and Add side by side at the bottom, where a thumb reaches them. Before iOS 26, Add is at the top.
private struct AddBar<Add: View>: ViewModifier {
    @ViewBuilder let add: () -> Add
    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content.toolbar {
                DefaultToolbarItem(kind: .search, placement: .bottomBar)
                ToolbarSpacer(.fixed, placement: .bottomBar)
                ToolbarItem(placement: .bottomBar) { add() }
            }
        } else {
            content.toolbar { ToolbarItem(placement: .navigationBarTrailing) { add() } }
        }
    }
}

private struct ProjectRow: View {
    let folder: URL, repository: String?

    var body: some View {
        HStack(spacing: 12) {
            ProjectTile(name: folder.lastPathComponent)
            VStack(alignment: .leading, spacing: 2) {
                Text(folder.lastPathComponent).foregroundStyle(Color.primary)
                Text(repository ?? "Only on this iPhone").font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Image(systemName: "chevron.forward").font(.footnote).foregroundStyle(.secondary).accessibilityHidden(true)
        }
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
                TextField("Name", text: $name)
                Picker("Kind", selection: $template) { ForEach(ProjectTemplate.allCases) { Text($0.rawValue).tag($0) } }
                Section {
                    TextField(suggested, text: $identifier).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                } header: { Text("Bundle ID") } footer: { Text(problem ?? "Every app needs its own. Two apps with the same one replace each other.") }
            }
            .navigationTitle("New project")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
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
                    if let problem { Text(problem).foregroundStyle(.red) }
                } footer: {
                    if !app.hasToken { Text("Public repositories open without a token. Add one in Settings for private ones, and to send changes.") }
                }
                if !known.isEmpty {
                    Section("Your repositories") { ForEach(known, id: \.self) { item in Button(item) { name = item } } }
                }
            }
            .navigationTitle("Get from GitHub")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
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
