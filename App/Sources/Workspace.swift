import SwiftUI
import XphoneCore

/// One open project: its last build, its issues and its link to GitHub.
@MainActor
final class Workspace: ObservableObject, Identifiable {
    enum State {
        case idle, working(String), built(URL), failed(String)
    }
    struct Problem: Error, LocalizedError {
        let text: String
        var errorDescription: String? { text }
    }
    /// What the project remembers about its last good build.
    private struct LastBuild: Codable { let clock: BuildClock, date: Date }
    private struct Options: Codable {
        var keepsLog = false, followsGitHub = false
        /// Optional, because choices saved by earlier versions don't have it.
        var isDebug: Bool?
    }

    let folder: URL
    unowned let app: AppModel
    /// How the last build ended.
    enum Outcome { case built, failed }
    @Published private(set) var state = State.idle
    @Published private(set) var issues: [Diagnostic] = []
    /// Parts of the project that the app will be missing.
    @Published private(set) var warnings: [String] = []
    @Published private(set) var log = ""
    @Published private(set) var clock: BuildClock?
    /// Set by a screen without tabs to show the Build tab.
    @Published var wantsBuildPage = false
    @Published private var last: LastBuild?
    @Published var completion = CompletionIndex()
    /// Makes the built app save its messages, and Xphone fetch new code by itself.
    @Published private var options: Options
    private var lastError: Error?, hasBuilt = false, stop: StopFlag?, following: Task<Void, Never>?

    var name: String { folder.lastPathComponent }
    var scope: FileScope { FileScope(folder) }
    var sync: GitHubSync { app.gitHub(at: folder) }
    var isBuilding: Bool { if case .working = state { return true } else { return false } }
    var outcome: Outcome? {
        switch state {
        case .built: return .built
        case .failed: return .failed
        default: return nil
        }
    }
    /// Whether there is a build to tell about.
    var lastBuilt: Date? { last?.date }
    /// How far the build is, going by the last one.
    func part(at now: Date) -> Double? { clock?.part(comparedWith: last?.clock, at: now) }
    var upcoming: [String] { clock?.upcoming(after: last?.clock) ?? [] }
    /// How long the last good build took.
    var usualTime: Double? { last?.clock.seconds() }
    /// The failed build in a few words.
    var failure: String {
        let errors = issues.filter { $0.severity == .error }.count
        return errors == 0 ? "Build Failed" : errors == 1 ? "1 Error" : "\(errors) Errors"
    }
    var hasNews: Bool { isBuilding || outcome != nil }
    var canReport: Bool { hasBuilt && !isBuilding }
    var keepsLog: Bool {
        get { options.keepsLog }
        set { options.keepsLog = newValue; saveOptions() }
    }
    var isDebug: Bool {
        get { options.isDebug ?? false }
        set { options.isDebug = newValue; saveOptions() }
    }
    var followsGitHub: Bool {
        get { options.followsGitHub }
        set { options.followsGitHub = newValue; saveOptions() }
    }

    init(folder: URL, app: AppModel) {
        (self.folder, self.app) = (folder, app)
        let file = folder.appendingPathComponent(".xphone/options.json")
        options = (try? JSONDecoder().decode(Options.self, from: Data(contentsOf: file))) ?? Options()
        last = try? JSONDecoder().decode(LastBuild.self, from: Data(contentsOf: buildFile))
    }

    private var buildFile: URL { folder.appendingPathComponent(".xphone/build.json") }

    private func rememberBuild() {
        clock?.finish()
        guard let clock else { return }
        last = LastBuild(clock: clock, date: Date())
        // Only the times are lost if this fails.
        try? FileManager.default.createDirectory(at: buildFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(last).write(to: buildFile, options: .atomic)
    }

    private func saveOptions() {
        app.attempt {
            let file = folder.appendingPathComponent(".xphone/options.json")
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(options).write(to: file, options: .atomic)
        }
    }

    // MARK: Building

    func startBuild() { Task { _ = try? await build { _ in } } }
    func stopBuild() { stop?.set() }

    @discardableResult
    func build(print: @escaping @Sendable (String) -> Void) async throws -> URL {
        guard !isBuilding else { throw Problem(text: "This project is already being built.") }
        guard app.sdk == .ready else { throw remember(Problem(text: "Add the iOS SDK in Settings first.")) }
        let stop = StopFlag()
        self.stop = stop
        state = .working("Starting")
        clock = BuildClock()
        (issues, warnings, log, lastError) = ([], [], "", nil)
        // Text that is still being typed must be part of the build.
        NotificationCenter.default.post(name: EditorDocument.saveAll, object: nil)
        do {
            let ipa: URL = try await app.awake("Building \(name)", stop: { stop.set() }) {
                try await PackageStore(project: folder, token: app.token, http: Live.http).download(for: folder) { step in
                    print(step)
                    Task { @MainActor in self.report(step) }
                }
                let (output, warnings) = try await CompilerService.shared.build(folder, name: name, debug: isDebug, keepsLog: keepsLog, stop: stop) { step in
                    print(step)
                    Task { @MainActor in self.report(step) }
                }
                (issues, self.warnings, log) = (output.diagnostics, warnings, output.log)
                return output.ipa
            }
            hasBuilt = true
            rememberBuild()
            state = .built(ipa)
            return ipa
        } catch is CancellationError {
            clock = nil
            state = .idle
            throw CancellationError()
        } catch {
            throw remember(error)
        }
    }

    private func report(_ step: String) {
        guard isBuilding else { return }
        state = .working(step)
        clock?.begin(step)
        BackgroundWork.shared.note(step)
    }

    /// Moves the project's packages to the newest versions that its rules allow. Gives what happened.
    func updatePackages() async throws -> String {
        guard !isBuilding else { throw Problem(text: "Wait until the build is done.") }
        state = .working("Looking for new versions")
        clock = BuildClock()
        defer { (state, clock) = (.idle, nil) }
        let hasNew = try await PackageStore(project: folder, token: app.token, http: Live.http).download(for: folder, newest: true) { step in
            Task { @MainActor in self.report(step) }
        }
        return hasNew ? "The packages have new versions. The next build uses them." : "The packages already have their newest versions."
    }

    private func remember(_ error: Error) -> Error {
        (lastError, hasBuilt) = (error, true)
        clock?.finish()
        switch error as? BuildError {
        case .compileFailed(let list, let text)?: (issues, log) = (list, text)
        case .linkFailed(_, let text)?: log = text
        default: break
        }
        state = .failed(error.localizedDescription)
        return error
    }

    // MARK: Reports

    func buildReport() throws -> Report {
        guard hasBuilt else { throw Problem(text: "Build the project first.") }
        let notes = warnings + issues.filter { $0.severity == .warning }.map(\.description)
        return .build(folder, error: lastError, warnings: notes, log: log, source: try? sync.reportSource(), versions: Live.versions)
    }

    func askToReport() { app.attempt { app.report = ReportRequest(try buildReport(), self) } }

    /// The file that an app built with "Save App Messages" writes.
    func askToReport(log file: URL) {
        app.attempt {
            let isScoped = file.startAccessingSecurityScopedResource()
            defer { if isScoped { file.stopAccessingSecurityScopedResource() } }
            let text = String(decoding: try Data(contentsOf: file), as: UTF8.self)
            app.report = ReportRequest(.run(log: text, source: try? sync.reportSource(), versions: Live.versions, project: folder), self)
        }
    }

    // MARK: Following GitHub

    /// Looks for new code every half minute while the project is open, if the person asked for that. It never touches
    /// a project with changes of its own.
    func startFollowing() {
        guard following == nil else { return }
        following = Task { [weak self] in await self?.follow() }
    }
    func stopFollowing() {
        following?.cancel()
        following = nil
    }

    private func follow() async {
        while !Task.isCancelled {
            if followsGitHub, !isBuilding, sync.repository != nil, (try? sync.status().isEmpty) == true,
               (try? await sync.hasNews()) == true, (try? await sync.pull())?.isEmpty == false {
                objectWillChange.send()
                NotificationCenter.default.post(name: EditorDocument.reloadAll, object: nil)
                _ = try? await build { _ in }
            }
            try? await Task.sleep(nanoseconds: 30_000_000_000)
        }
    }

    // MARK: Suggestions while typing

    func loadCompletion() async {
        let folder = folder
        let isReady = app.sdk == .ready
        completion = await Task.detached(priority: .utility) {
            var index = CompletionIndex(sdkNames: isReady ? CompilerService.shared.store.completionNames() : [])
            let scope = FileScope(folder)
            let texts = ((try? scope.files(in: scope.root)) ?? []).filter { $0.pathExtension == "swift" }.compactMap { try? scope.text(of: $0) }
            index.setProject(texts)
            return index
        }.value
    }
}
