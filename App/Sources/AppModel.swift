import SwiftUI
import UniformTypeIdentifiers
import XphoneCore

/// What the whole app shares: the projects, the SDK, the GitHub token, and things to show on top of any screen.
@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    struct Notice: Identifiable { let id = UUID(), title: String, text: String }
    struct Export: Identifiable { let id = UUID(), file: URL }
    struct Work { var text: String, part: Double? }

    /// The folder that the Files app shows as "Xphone". Every folder in it is a project.
    static let projectsFolder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]

    @Published private(set) var projects: [URL] = []
    @Published private(set) var sdk = SDKStore.Status.missing
    @Published private(set) var sdkWork: Work?
    /// The name of the project that is being brought in.
    @Published private(set) var importing: String?
    @Published private(set) var hasToken = false
    @Published var notice: Notice?
    @Published var sharing: Export?
    @Published var report: ReportRequest?
    @Published var showsSettings = false
    /// The projects with new code on GitHub, as far as Xphone has looked.
    @Published private(set) var news: Set<URL> = []
    @Published var current: URL? {
        didSet {
            if let current { latest = current.lastPathComponent } else { workspaces.values.forEach { $0.stopFollowing() } }
        }
    }
    /// The project that was open last, which gets the big card.
    @Published private(set) var latest = UserDefaults.standard.string(forKey: "latest") {
        didSet { UserDefaults.standard.set(latest, forKey: "latest") }
    }
    var latestProject: URL? { projects.first { $0.lastPathComponent == latest } }

    private(set) var token: String?
    private var workspaces: [String: Workspace] = [:]
    private var stop: StopFlag?, awakeCount = 0
    private(set) lazy var terminal = TerminalModel(host: self)

    init() {
        token = Keychain.read()
        hasToken = token?.isEmpty == false
        sdk = CompilerService.shared.store.status
        reload()
        if let stage = CompilerService.takeUnfinishedStage() {
            notice = Notice(title: "Xphone closed unexpectedly", text: "It was busy with: \(stage). The compiler may have crashed, or the iPhone ran out of memory. Close other apps and try again.")
        }
    }

    func show(_ error: Error, title: String = "That didn't work") {
        guard !(error is CancellationError) else { return }
        notice = Notice(title: title, text: error.localizedDescription)
    }

    /// Runs something that can fail, and shows the problem if it does.
    func attempt(_ work: () throws -> Void) {
        do { try work() } catch { show(error) }
    }

    // MARK: Projects

    func reload() {
        let scope = FileScope(Self.projectsFolder)
        // iOS makes an Inbox folder here when another app hands over a file.
        let new = ((try? scope.children(of: scope.root)) ?? []).filter { scope.isFolder($0) && $0.lastPathComponent != Self.inbox }
        guard new != projects else { return }
        projects = new
        XphoneShortcuts.updateAppShortcutParameters()
    }

    /// For Siri and the Shortcuts app.
    func openAndBuild(_ name: String) throws {
        reload()
        guard let folder = projects.first(where: { $0.lastPathComponent == name }) else { throw FileScope.ScopeError.missing(name) }
        current = folder
        workspace(for: folder).startBuild()
    }

    func workspace(for folder: URL) -> Workspace {
        let key = folder.standardizedFileURL.resolvingSymlinksInPath().path
        if let known = workspaces[key] { return known }
        let new = Workspace(folder: folder, app: self)
        workspaces[key] = new
        return new
    }

    private var icons: [URL: (UIImage?, Date)] = [:]

    /// A project's app icon. Kept for a while, because the whole project must be read to find it.
    func icon(of folder: URL) async -> UIImage? {
        if let (icon, date) = icons[folder], date.timeIntervalSinceNow > -60 { return icon }
        let icon = await Task.detached(priority: .utility) { (try? Project.read(folder))?.icon.flatMap(Live.picture) }.value
        icons[folder] = (icon, Date())
        return icon
    }

    /// Asks GitHub about each project. Without a token, GitHub answers too few questions in an hour for this.
    func lookForNews() async {
        guard hasToken else { return news = [] }
        var found: Set<URL> = []
        for folder in projects {
            let sync = gitHub(at: folder)
            if sync.repository != nil, (try? await sync.hasNews()) == true { found.insert(folder) }
        }
        news = found
    }

    private static let inbox = "Inbox"

    /// A folder name that isn't taken.
    private func place(for name: String) -> URL {
        let name = name == Self.inbox ? "Inbox Project" : name
        var target = Self.projectsFolder.appendingPathComponent(name), number = 2
        while FileManager.default.fileExists(atPath: target.path) {
            target = Self.projectsFolder.appendingPathComponent("\(name) \(number)")
            number += 1
        }
        return target
    }

    /// Brings in a project folder or a zip. The original stays where it is.
    func importProject(_ source: URL) {
        guard importing == nil else { return show(Workspace.Problem(text: "Wait until \(importing ?? "the other project") is here.")) }
        importing = source.deletingPathExtension().lastPathComponent
        Task {
            do {
                let (staging, project) = try await Task.detached(priority: .userInitiated) { try Live.reading(source) { try Project.bringIn($0) } }.value
                defer { try? FileManager.default.removeItem(at: staging) }
                try FileManager.default.moveItem(at: project, to: place(for: project.lastPathComponent))
            } catch { show(error, title: "The project wasn't imported") }
            importing = nil
            cleanInbox(source)
            reload()
        }
    }

    /// Files from other apps can come as copies, which aren't needed any more.
    private func cleanInbox(_ file: URL) {
        let folder = Self.projectsFolder.appendingPathComponent(Self.inbox).resolvingSymlinksInPath().path
        if file.resolvingSymlinksInPath().path.hasPrefix(folder + "/") { try? FileManager.default.removeItem(at: file) }
    }

    func delete(_ project: URL) {
        attempt {
            try FileManager.default.removeItem(at: project)
            workspaces[project.standardizedFileURL.resolvingSymlinksInPath().path] = nil
            reload()
        }
    }

    func gitHub(at folder: URL) -> GitHubSync { GitHubSync(folder: folder, token: token, http: Live.http) }

    func clone(_ repository: String) async throws -> URL {
        let name = repository.split(separator: "/").last.map { $0.replacingOccurrences(of: ".git", with: "") } ?? "Project"
        let folder = place(for: name), fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        do {
            let sync = gitHub(at: folder)
            try await sync.connect(to: repository)
            try await sync.pull()
        } catch {
            try? fm.removeItem(at: folder)
            throw error
        }
        reload()
        return folder
    }

    func save(token new: String) {
        attempt {
            let clean = new.trimmingCharacters(in: .whitespacesAndNewlines)
            try Keychain.save(clean)
            token = clean
            hasToken = !clean.isEmpty
        }
    }

    // MARK: SDK

    func importXcode(_ file: URL) {
        guard sdkWork == nil else { return }
        let stop = StopFlag()
        self.stop = stop
        sdkWork = Work(text: "Copying the iOS SDK", part: 0)
        Task {
            await awake("Adding the iOS SDK", stop: { stop.set() }) {
                do {
                    try await CompilerService.shared.importXcode(file, stop: stop) { part in
                        Task { @MainActor in
                            if self.sdkWork?.part != nil { self.sdkWork?.part = part }
                            BackgroundWork.shared.note("Copying", part: part)
                        }
                    }
                } catch {
                    self.show(error, title: "The SDK wasn't imported")
                }
            }
            finishSDKWork()
            cleanInbox(file)
            if sdk == .needsPreparing { prepareSDK() }
        }
    }

    func prepareSDK() {
        guard sdkWork == nil else { return }
        sdkWork = Work(text: "Preparing", part: nil)
        Task {
            await awake("Preparing the iOS SDK") {
                do {
                    try await CompilerService.shared.prepare { step in
                        Task { @MainActor in
                            if self.sdkWork != nil { self.sdkWork?.text = step }
                            BackgroundWork.shared.note(step)
                        }
                    }
                } catch {
                    self.notice = Notice(title: "The SDK couldn't be prepared", text: error.localizedDescription + "\nXphone \(Live.version), iOS \(UIDevice.current.systemVersion)")
                }
            }
            finishSDKWork()
        }
    }

    func stopImport() { stop?.set() }

    func removeSDK() {
        Task {
            do { try await CompilerService.shared.removeSDK() } catch { show(error) }
            finishSDKWork()
        }
    }

    private func finishSDKWork() {
        sdkWork = nil
        stop = nil
        sdk = CompilerService.shared.store.status
    }

    /// Keeps the screen on during long work, and lets it go on if the person leaves the app. Before iOS 26, that is only for
    /// about half a minute.
    func awake<T>(_ title: String, stop: (() -> Void)? = nil, _ work: () async throws -> T) async rethrows -> T {
        awakeCount += 1
        UIApplication.shared.isIdleTimerDisabled = true
        var task = UIBackgroundTaskIdentifier.invalid
        task = UIApplication.shared.beginBackgroundTask {
            UIApplication.shared.endBackgroundTask(task)
            task = .invalid
        }
        defer {
            // Something else may still be going on.
            awakeCount -= 1
            UIApplication.shared.isIdleTimerDisabled = awakeCount > 0
            if task != .invalid { UIApplication.shared.endBackgroundTask(task) }
        }
        return try await BackgroundWork.shared.run(title, stop: stop, work)
    }

    // MARK: Files from other apps

    func receive(_ file: URL) {
        switch file.pathExtension.lowercased() {
        case "xip": importXcode(file)
        case "ips": readCrash(file)
        default: importProject(file)
        }
    }

    /// Reads a crash file, and offers it as a report for the project it belongs to.
    func readCrash(_ file: URL, for chosen: Workspace? = nil) {
        let projects = projects
        Task {
            defer { cleanInbox(file) }
            do {
                // Every project may have to be read to find the right one.
                let (crash, match) = try await Task.detached(priority: .userInitiated) {
                    let crash = try Live.reading(file) { try CrashReport(Data(contentsOf: $0)) }
                    return (crash, projects.first { (try? Project.read($0))?.bundleIdentifier == crash.bundleIdentifier })
                }.value
                guard let workspace = chosen ?? match.map(workspace) else {
                    throw FileScope.ScopeError.missing("A project with the bundle ID \(crash.bundleIdentifier)")
                }
                let sync = workspace.sync, source = await Task.detached { try? sync.reportSource() }.value
                report = ReportRequest(.crash(crash, log: "", source: source, versions: Live.versions, project: workspace.folder), workspace)
            } catch { show(error) }
        }
    }
}

/// A report waiting for the person to read it and send it, or not.
final class ReportRequest: Identifiable {
    let report: Report, workspace: Workspace
    private var answer: ((Bool) -> Void)?

    init(_ report: Report, _ workspace: Workspace, answer: ((Bool) -> Void)? = nil) {
        (self.report, self.workspace, self.answer) = (report, workspace, answer)
    }

    /// Only the first answer counts, because closing the sheet also answers.
    func finish(_ wasSent: Bool) {
        answer?(wasSent)
        answer = nil
    }
}

extension AppModel: TerminalHost {
    func build(_ folder: URL, print: @escaping @Sendable (String) -> Void) async throws -> URL {
        try await workspace(for: folder).build(print: print)
    }
    func clean() async throws { try await CompilerService.shared.clean() }
    func export(_ file: URL) async throws { sharing = Export(file: file) }
    func open(_ url: URL) async throws {
        if url.isFileURL { sharing = Export(file: url) } else { await UIApplication.shared.open(url) }
    }
    func sendReport(of project: URL) async throws -> Bool {
        let workspace = workspace(for: project)
        let report = try workspace.buildReport()
        return await withCheckedContinuation { continuation in
            self.report = ReportRequest(report, workspace) { continuation.resume(returning: $0) }
        }
    }
    func gitHub(for folder: URL) async -> GitHubSync {
        defer { reload() }
        return gitHub(at: folder)
    }
}
