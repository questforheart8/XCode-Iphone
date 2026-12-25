import SwiftUI
import XphoneCore

/// Files on the left and one or two editors beside them, for iPads and wide iPhones.
struct DeskView: View {
    private struct OpenFile: Identifiable { let id: URL }

    @ObservedObject var workspace: Workspace
    @State private var open: [OpenFile] = []
    @State private var left: URL?
    @State private var right: URL?
    @State private var isSplit = false
    @State private var isRightActive = false
    @State private var refresh = UUID()

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                List { FileTree(folder: workspace.scope.root, scope: workspace.scope, current: isRightActive ? right : left, open: show).id(refresh) }
                    .listStyle(.plain).scrollContentBackground(.hidden)
                NavigationLink { FolderView(workspace: workspace, folder: workspace.folder) } label: { Label("Search, add and manage files", systemImage: "folder.badge.gearshape").font(.footnote) }
                    .glassButton().padding(8)
            }
            .frame(width: 260)
            .floating(in: RoundedRectangle(cornerRadius: 24))
            .padding(8)
            VStack(spacing: 0) {
                tabs
                panes
            }
            .frame(maxWidth: .infinity)
        }
        .onReceive(NotificationCenter.default.publisher(for: EditorDocument.reloadAll)) { _ in clean() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in clean() }
        .onAppear(perform: clean)
    }

    /// On iOS 27.1 the system arranges the two editors, so that they also fit iPhones that fold.
    @ViewBuilder private var panes: some View {
        let first = pane(left, isActive: !isRightActive) { isRightActive = false }
        let second = pane(right, isActive: isRightActive) { isRightActive = true }
        if !isSplit { first } else if #available(iOS 27.1, *) {
            ArrangementView { first } secondary: { second }.arrangementViewStyle(.split)
        } else {
            HStack(spacing: 0) { first; Divider(); second }
        }
    }

    private var tabs: some View {
        HStack {
            ScrollView(.horizontal, showsIndicators: false) { GlassGroup { openFiles.padding(.vertical, 6) } }
            Button { split() } label: { Image(systemName: isSplit ? "rectangle" : "rectangle.split.2x1") }
                .glassButton().accessibilityLabel(isSplit ? "Show one file" : "Show two files side by side").padding(.horizontal, 8)
        }
    }

    /// On iOS 27 the tabs can be dragged into another order.
    @ViewBuilder private var openFiles: some View {
        if #available(iOS 27, *) {
            HStack(spacing: 6) { ForEach(open) { tab($0.id) }.reorderable() }
                .reorderContainer(for: OpenFile.self) { change in
                    let moved = open.filter { change.sources.contains($0.id) }
                    open.removeAll { change.sources.contains($0.id) }
                    var place = open.count
                    if case .before(let next) = change.destination.position { place = open.firstIndex { $0.id == next } ?? place }
                    open.insert(contentsOf: moved, at: place)
                }
        } else { HStack(spacing: 6) { ForEach(open) { tab($0.id) } } }
    }

    private func tab(_ file: URL) -> some View {
        let isCurrent = file == (isRightActive ? right : left)
        return HStack(spacing: 8) {
            Button(file.lastPathComponent) { show(file) }.fontWeight(isCurrent ? .bold : .regular)
            Button { close(file) } label: { Image(systemName: "xmark") }.accessibilityLabel("Close \(file.lastPathComponent)")
        }
        .font(.footnote).buttonStyle(.plain).padding(.horizontal, 12).padding(.vertical, 8)
        .foregroundStyle(isCurrent ? Color.accentColor : Color.primary)
        .floating(in: Capsule(), isInteractive: true)
    }

    @ViewBuilder private func pane(_ file: URL?, isActive: Bool, choose: @escaping () -> Void) -> some View {
        VStack(spacing: 0) {
            if isSplit {
                Button(action: choose) { Text(isActive ? "Files open here" : "Tap to open files here").font(.caption).frame(maxWidth: .infinity) }.padding(4)
            }
            if let file {
                Group {
                    if PictureView.types.contains(file.pathExtension.lowercased()) { PictureView(url: file) }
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
        if !open.contains(where: { $0.id == file }) { open.append(.init(id: file)) }
        if isRightActive { right = file } else { left = file }
    }

    private func split() {
        isSplit.toggle()
        isRightActive = isSplit
        if isSplit, right == nil { right = open.last { $0.id != left }?.id }
    }

    private func close(_ file: URL) {
        open.removeAll { $0.id == file }
        if left == file { left = open.last { $0.id != right }?.id }
        if right == file { right = open.last { $0.id != left }?.id }
    }

    /// Closes files that are gone, and shows new ones.
    private func clean() {
        for file in open where !FileManager.default.fileExists(atPath: file.id.path) { close(file.id) }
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
