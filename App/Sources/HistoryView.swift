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
            if isLoading { ProgressView() }
            if let note { Text(note).foregroundStyle(.secondary) }
            ForEach(versions) { version in
                NavigationLink { VersionView(workspace: workspace, version: version) } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(version.title).lineLimit(2)
                        Text(version.author + (version.date.map { ", " + $0.formatted(.relative(presentation: .named)) } ?? "")).font(.caption).foregroundStyle(.secondary)
                        if version.id == workspace.sync.syncedVersion { Label("This iPhone has this version", systemImage: "iphone").font(.caption) }
                    }
                }
            }
        }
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

/// What one commit changed.
private struct VersionView: View {
    let workspace: Workspace, version: GitHubSync.Version
    @State private var files: [GitHubSync.FileChange] = []
    @State private var note: String?
    @State private var isLoading = true

    var body: some View {
        List {
            Section { Text(version.message).textSelection(.enabled) }
            if isLoading { ProgressView() }
            if let note { Text(note).foregroundStyle(.secondary) }
            Section("Files") {
                ForEach(files) { file in
                    NavigationLink { PatchView(file: file) } label: {
                        Label(file.path, systemImage: ["added": "plus.circle", "removed": "minus.circle"][file.status] ?? "pencil.circle").font(.footnote)
                    }
                }
            }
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
            .font(.system(size: 12, design: .monospaced)).textSelection(.enabled).padding(8)
        }
        .navigationTitle((file.path as NSString).lastPathComponent)
        .navigationBarTitleDisplayMode(.inline)
    }
}
