import SwiftUI
import XphoneCore

/// Files on the left and one or two editors beside them, for iPads and wide iPhones.
struct DeskView: View {
    @ObservedObject var workspace: Workspace
    @State private var open: [URL] = []
    @State private var left: URL?
    @State private var right: URL?
    @State private var isSplit = false
    @State private var isRightActive = false
    @State private var refresh = UUID()

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                List { FileTree(folder: workspace.scope.root, scope: workspace.scope, current: isRightActive ? right : left, open: show).id(refresh) }
                    .listStyle(.plain)
                NavigationLink { FolderView(workspace: workspace, folder: workspace.folder) } label: { Label("Search, add and manage files", systemImage: "folder.badge.gearshape").font(.footnote) }
                    .padding(8)
            }
            .frame(width: 260)
            Divider()
            VStack(spacing: 0) {
                tabs
                Divider()
                HStack(spacing: 0) {
                    pane(left, isActive: !isRightActive) { isRightActive = false }
                    if isSplit {
                        Divider()
                        pane(right, isActive: isRightActive) { isRightActive = true }
                    }
                }
            }
            .frame(maxWidth: .infinity)
        }
        .onReceive(NotificationCenter.default.publisher(for: EditorDocument.reloadAll)) { _ in clean() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in clean() }
        .onAppear(perform: clean)
    }

    private var tabs: some View {
        HStack {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(open, id: \.self) { file in
                        HStack(spacing: 6) {
                            Button(file.lastPathComponent) { show(file) }
                            Button { close(file) } label: { Image(systemName: "xmark") }.accessibilityLabel("Close \(file.lastPathComponent)")
                        }
                        .font(.footnote)
                        .padding(8)
                        .background(file == (isRightActive ? right : left) ? Color.accentColor.opacity(0.2) : Color.clear)
                    }
                }
            }
            Button { split() } label: { Image(systemName: isSplit ? "rectangle" : "rectangle.split.2x1") }
                .accessibilityLabel(isSplit ? "Show one file" : "Show two files side by side")
                .padding(.horizontal)
        }
    }

    @ViewBuilder private func pane(_ file: URL?, isActive: Bool, choose: @escaping () -> Void) -> some View {
        VStack(spacing: 0) {
            if isSplit {
                Button(action: choose) { Text(isActive ? "Files open here" : "Tap to open files here").font(.caption).frame(maxWidth: .infinity) }.padding(4)
            }
            if let file {
                Group {
                    if ["png", "jpg", "jpeg", "heic", "gif", "webp"].contains(file.pathExtension.lowercased()) { PictureView(url: file) }
                    else { EditorView(file, workspace: workspace, isPane: true) }
                }
                // Another file needs a new editor.
                .id(file)
            } else {
                Text("Choose a file on the left.").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func show(_ file: URL) {
        if !open.contains(file) { open.append(file) }
        if isRightActive { right = file } else { left = file }
    }

    private func split() {
        isSplit.toggle()
        isRightActive = isSplit
        if isSplit, right == nil { right = open.last { $0 != left } }
    }

    private func close(_ file: URL) {
        open.removeAll { $0 == file }
        if left == file { left = open.last { $0 != right } }
        if right == file { right = open.last { $0 != left } }
    }

    /// Closes files that are gone, and shows new ones.
    private func clean() {
        for file in open where !FileManager.default.fileExists(atPath: file.path) { close(file) }
        refresh = UUID()
    }
}

/// A folder's files, with its folders to open in place.
private struct FileTree: View {
    let folder: URL, scope: FileScope, current: URL?
    let open: (URL) -> Void

    var body: some View {
        ForEach((try? scope.children(of: folder)) ?? [], id: \.self) { item in
            if scope.isFolder(item) { Branch(folder: item, scope: scope, current: current, open: open) } else {
                Button { open(item) } label: { Label(item.lastPathComponent, systemImage: "doc").font(.footnote).fontWeight(item == current ? .bold : .regular) }
            }
        }
    }

    /// Reads a folder only once it is opened, so big projects stay quick. Remembers which are open.
    private struct Branch: View {
        let folder: URL, scope: FileScope, current: URL?
        let open: (URL) -> Void
        @AppStorage private var isOpen: Bool

        init(folder: URL, scope: FileScope, current: URL?, open: @escaping (URL) -> Void) {
            (self.folder, self.scope, self.current, self.open) = (folder, scope, current, open)
            _isOpen = AppStorage(wrappedValue: false, "open:" + scope.root.lastPathComponent + "/" + scope.relative(folder))
        }

        var body: some View {
            DisclosureGroup(isExpanded: $isOpen) {
                if isOpen { FileTree(folder: folder, scope: scope, current: current, open: open) }
            } label: { Label(folder.lastPathComponent, systemImage: "folder").font(.footnote) }
        }
    }
}
