import Foundation
import XphoneCore

@MainActor
final class BuildModel: ObservableObject {
    enum State {
        case idle
        case building(String)
        case built(URL)
        case failed(String)
    }

    @Published private(set) var state = State.idle
    @Published private(set) var project: Project?
    @Published private(set) var toolchainProblem: String?

    var isBuilding: Bool {
        if case .building = state { return true }
        return false
    }

    /// Survives app updates and isn't cleared by iOS, unlike the caches folder.
    private static let support = FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    static let toolchain = support.appendingPathComponent("Toolchain")
    private static let work = FileManager.default.temporaryDirectory.appendingPathComponent("Build")
    private static let imported = support.appendingPathComponent("Project")

    init() { checkToolchain() }

    func checkToolchain() {
        do {
            _ = try SDKLayout.prepared(at: Self.toolchain)
            toolchainProblem = nil
        } catch {
            toolchainProblem = error.localizedDescription
        }
    }

    /// Copies the folder in, because access to a picked folder ends when the app closes.
    func open(_ picked: Result<URL, Error>) {
        do {
            let source = try picked.get()
            let scoped = source.startAccessingSecurityScopedResource()
            defer { if scoped { source.stopAccessingSecurityScopedResource() } }
            let fm = FileManager.default
            if fm.fileExists(atPath: Self.imported.path) { try fm.removeItem(at: Self.imported) }
            try fm.createDirectory(at: Self.imported, withIntermediateDirectories: true)
            let copy = Self.imported.appendingPathComponent(source.lastPathComponent)
            try fm.copyItem(at: source, to: copy)
            project = try Project.read(copy)
            state = .idle
        } catch {
            project = nil
            state = .failed(error.localizedDescription)
        }
    }

    func build() {
        guard let project, !isBuilding else { return }
        state = .building("Starting")
        Task {
            do {
                let ipa = try await Task.detached(priority: .userInitiated) {
                    try Self.run(project) { step in Task { @MainActor in self.report(step) } }
                }.value
                state = .built(ipa)
            } catch {
                state = .failed(error.localizedDescription)
            }
        }
    }

    private func report(_ step: String) {
        if isBuilding { state = .building(step) }
    }

    private nonisolated static func run(
        _ project: Project, progress: @escaping (String) -> Void
    ) throws -> URL {
        guard let frameworks = Bundle.main.privateFrameworksURL else { throw BuildError.engineMissing("Frameworks") }
        let compiler = try EmbeddedCompiler(engine: frameworks.appendingPathComponent("libXToolCompilerEngine.dylib"))
        return try Builder(compiler: compiler, layout: .prepared(at: toolchain))
            .build(project, in: work, progress: progress).ipa
    }
}
