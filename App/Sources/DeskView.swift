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
                HStack(spacing: 12) {
                    ProjectTile(folder: workspace.folder, side: 40)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(workspace.name).font(.headline).lineLimit(1)
                        Text(workspace.sync.branch ?? "Only on this iPad").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 16).padding(.top, 16).padding(.bottom, 4).accessibilityElement(children: .combine)
                List { FileTree(folder: workspace.scope.root, scope: workspace.scope, current: isRightActive ? right : left, open: show).id(refresh) }
                    .listStyle(.plain).scrollContentBackground(.hidden)
                NavigationLink { FolderView(workspace: workspace, folder: workspace.folder) } label: { Label("Search, add and manage files", systemImage: "folder.badge.gearshape").font(.footnote) }
                    .pageButton().buttonBorderShape(.capsule).padding(10)
            }
            .frame(width: 272)
            .floating(in: RoundedRectangle(cornerRadius: 28, style: .continuous))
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
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
    }

    /// On iOS 27.1 the system arranges the two editors, so that they also fit iPhones that fold.
    @ViewBuilder private var panes: some View {
        let first = pane(left, isActive: !isRightActive) { isRightActive = false }
        let second = pane(right, isActive: isRightActive) { isRightActive = true }
        #if SDK27
        if !isSplit { first } else if #available(iOS 27.1, *) {
            ArrangementView { first } secondary: { second }.arrangementViewStyle(.split)
        } else {
            HStack(spacing: 0) { first; Divider(); second }
        }
        #else
        if !isSplit { first } else { HStack(spacing: 0) { first; Divider(); second } }
        #endif
    }

    private var tabs: some View {
        HStack {
            ScrollView(.horizontal, showsIndicators: false) {
                // One piece of glass for all files, like a tab bar, and not one on top of another.
                if !open.isEmpty { openFiles.padding(4).floating(in: Capsule(), isInteractive: true).padding(.vertical, 6).padding(.horizontal, 4) }
            }
            .showsEdges()
            Button { split() } label: { Image(systemName: isSplit ? "rectangle" : "rectangle.split.2x1") }
                .glassButton().accessibilityLabel(isSplit ? "Show one file" : "Show two files side by side").padding(.horizontal, 8)
        }
    }

    /// On iOS 27 the tabs can be dragged into another order.
    @ViewBuilder private var openFiles: some View {
        #if SDK27
        if #available(iOS 27, *) {
            HStack(spacing: 2) { ForEach(open) { tab($0.id) }.reorderable() }
                .reorderContainer(for: OpenFile.self) { change in
                    let moved = open.filter { change.sources.contains($0.id) }
                    open.removeAll { change.sources.contains($0.id) }
                    var place = open.count
                    if case .before(let next) = change.destination.position { place = open.firstIndex { $0.id == next } ?? place }
                    open.insert(contentsOf: moved, at: place)
                }
        } else { HStack(spacing: 2) { ForEach(open) { tab($0.id) } } }
        #else
        HStack(spacing: 2) { ForEach(open) { tab($0.id) } }
        #endif
    }

    private func tab(_ file: URL) -> some View {
        let isCurrent = file == (isRightActive ? right : left)
        return HStack(spacing: 8) {
            Button { show(file) } label: {
                HStack(spacing: 6) {
                    Image(systemName: FileLook(file, isFolder: false).symbol).foregroundStyle(FileLook(file, isFolder: false).color).accessibilityHidden(true)
                    Text(file.lastPathComponent).fontWeight(isCurrent ? .semibold : .regular)
                }
            }
            Button { close(file) } label: { Image(systemName: "xmark") }.accessibilityLabel("Close \(file.lastPathComponent)")
        }
        .font(.subheadline).buttonStyle(.plain).padding(.horizontal, 14).padding(.vertical, 9)
        .foregroundStyle(isCurrent ? Color.primary : Color.secondary)
        .background(isCurrent ? Color.primary.opacity(0.1) : Color.clear, in: Capsule())
        .accessibilityElement(children: .contain)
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
                EmptyPage(title: "No File Open", symbol: "doc.text", text: "Choose a file on the left.").frame(maxWidth: .infinity, maxHeight: .infinity)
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
                let look = FileLook(item, isFolder: false)
                Button { open(item) } label: { name(look).fontWeight(item == current ? .semibold : .regular) }
                    .listRowBackground(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.primary.opacity(item == current ? 0.1 : 0)))
                    .accessibilityAddTraits(item == current ? .isSelected : [])
            }
        }
    }

    private func name(_ look: FileLook) -> some View {
        Label { Text(look.title).foregroundStyle(Color.primary) } icon: { Image(systemName: look.symbol).foregroundStyle(look.color) }.font(.subheadline)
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
            } label: {
                let look = FileLook(folder, isFolder: true)
                Label { Text(look.title) } icon: { Image(systemName: look.symbol).foregroundStyle(look.color) }.font(.subheadline)
            }
        }
    }
}
