import AppIntents
import Foundation

/// A project, as Siri and the Shortcuts app see it.
struct ProjectEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Project"
    static let defaultQuery = ProjectQuery()
    let id: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(id)") }
}

struct ProjectQuery: EntityStringQuery {
    @MainActor private func all() -> [ProjectEntity] { AppModel.shared.projects.map { ProjectEntity(id: $0.lastPathComponent) } }
    func entities(for identifiers: [String]) async throws -> [ProjectEntity] { await all().filter { identifiers.contains($0.id) } }
    func entities(matching text: String) async throws -> [ProjectEntity] { await all().filter { $0.id.localizedCaseInsensitiveContains(text) } }
    func suggestedEntities() async throws -> [ProjectEntity] { await all() }
}

struct BuildProjectIntent: AppIntent {
    static let title: LocalizedStringResource = "Build a project"
    static let description = IntentDescription("Opens a project in Xphone and builds its unsigned IPA.")
    /// The compiler runs inside the app, so the app must be open.
    static let openAppWhenRun = true
    @Parameter(title: "Project") var project: ProjectEntity

    @MainActor func perform() async throws -> some IntentResult {
        try AppModel.shared.openAndBuild(project.id)
        return .result()
    }
}

struct XphoneShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: BuildProjectIntent(), phrases: ["Build my project in \(.applicationName)", "Build \(\.$project) in \(.applicationName)"],
                    shortTitle: "Build a project", systemImageName: "hammer")
    }
}
