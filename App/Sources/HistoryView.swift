import SwiftUI
import XphoneCore

/// The newest commits of the project's branch on GitHub.
struct HistoryView: View {
    let workspace: Workspace
    @State private var versions: [GitHubSync.Version] = []
    @State private var note: String?
    @State private var isLoading = true

    var body: some View {
        List {
            if isLoading { ProgressView().frame(maxWidth: .infinity).bareRow() }
            if let note { EmptyPage(title: "No history", symbol: "clock", text: note).bareRow() }
            ForEach(versions) { version in
                NavigationLink { VersionView(workspace: workspace, version: version) } label: {
                    VersionRow(version: version, isHere: version.id == workspace.sync.syncedVersion)
                }
            }
        }
        .moves(with: versions)
        .navigationTitle("History")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        do {
            versions = try await workspace.sync.history()
            note = nil
        } catch { note = error.localizedDescription }
        isLoading = false
    }
}

struct VersionRow: View {
    let version: GitHubSync.Version, isHere: Bool
    var body: some View {
        HStack(spacing: 8) {
            TileRow(version.title, version.author + (version.date.map { ", " + $0.formatted(.relative(presentation: .named)) } ?? ""), "clock.fill", .indigo)
            if isHere { Chip("Here", .green) }
        }
    }
}

/// What one commit changed.
struct VersionView: View {
    let workspace: Workspace, version: GitHubSync.Version
    @State private var files: [GitHubSync.FileChange] = []
    @State private var note: String?
    @State private var isLoading = true

    var body: some View {
        List {
            Section { Text(version.message).textSelection(.enabled) }
            if isLoading { ProgressView().frame(maxWidth: .infinity).bareRow() }
            if let note { Text(note).foregroundStyle(.secondary) }
            Section("Files") {
                ForEach(files) { file in
                    NavigationLink { PatchView(file: file) } label: {
                        let url = URL(fileURLWithPath: file.path), look = FileLook(url, isFolder: false), folder = (file.path as NSString).deletingLastPathComponent
                        HStack(spacing: 8) {
                            TileRow(url.lastPathComponent, folder.isEmpty ? nil : folder, look.symbol, look.color)
                            switch file.status {
                            case "added": Chip("New", .green)
                            case "removed": Chip("Deleted", .red)
                            default: EmptyView()
                            }
                        }
                    }
                }
            }
            .headerProminence(.increased)
        }
        .navigationTitle(String(version.id.prefix(7)))
        .navigationBarTitleDisplayMode(.inline)
        .task {
            do { files = try await workspace.sync.files(of: version.id) } catch { note = error.localizedDescription }
            isLoading = false
        }
    }
}

private struct PatchView: View {
    let file: GitHubSync.FileChange

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(Array((file.patch ?? "GitHub shows no lines for this file.").components(separatedBy: "\n").enumerated()), id: \.offset) { _, line in
                    Text(line.isEmpty ? " " : line).frame(maxWidth: .infinity, alignment: .leading)
                        .background(line.hasPrefix("+") ? Color.green.opacity(0.18) : line.hasPrefix("-") ? Color.red.opacity(0.18) : Color.clear)
                }
            }
            .font(.system(.caption, design: .monospaced)).textSelection(.enabled).padding(8)
        }
        .navigationTitle((file.path as NSString).lastPathComponent)
        .navigationBarTitleDisplayMode(.inline)
    }
}
