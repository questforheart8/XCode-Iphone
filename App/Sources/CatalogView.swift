import PhotosUI
import SwiftUI
import UniformTypeIdentifiers
import XphoneCore

/// The pictures and colours of an asset catalog.
struct CatalogView: View {
    @ObservedObject var workspace: Workspace
    let folder: URL
    @EnvironmentObject private var app: AppModel
    @State private var items: [CatalogEditor.Item] = []
    @State private var picked: PhotosPickerItem?
    @State private var isPicking = false
    @State private var isImporting = false
    @State private var isNaming = false
    @State private var showsFiles = false
    @State private var doomed: String?
    @State private var name = ""
    /// Thumbnails are drawn again when something changed.
    @State private var refresh = UUID()
    @State private var isLoaded = false
    @Namespace private var space

    static let types: [UTType] = [.png, .jpeg, .heic, .webP, .pdf, .svg]
    private var editor: CatalogEditor { CatalogEditor(folder) }

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 14)], spacing: 22) {
                ForEach(items) { item in
                    NavigationLink { CatalogItemView(workspace: workspace, editor: editor, item: item).zooms(from: item.name, in: space) } label: {
                        VStack(spacing: 8) {
                            CatalogThumbnail(editor: editor, item: item, isDark: false).aspectRatio(1, contentMode: .fit).zoomSource(item.name, in: space)
                            Text(item.name).font(.subheadline).lineLimit(1)
                        }
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button(role: .destructive) { doomed = item.name } label: { Label("Delete", systemImage: "trash") }
                    }
                    .confirmationDialog("Delete \(item.name)?", isPresented: .init(get: { doomed == item.name }, set: { if !$0 { doomed = nil } }), titleVisibility: .visible) {
                        Button("Delete", role: .destructive) { change { try editor.delete(item) } }
                    }
                }
            }
            .id(refresh)
            .padding()
            if items.isEmpty, isLoaded { EmptyPage(title: "No Pictures Yet", symbol: "photo.on.rectangle.angled", text: "Add a picture or a colour with the plus button.").padding(.top, 60) }
        }
        .navigationTitle(folder.deletingPathExtension().lastPathComponent)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    Button { isPicking = true } label: { Label("Picture from Photos", systemImage: "photo.on.rectangle") }
                    Button { isImporting = true } label: { Label("Pictures from Files", systemImage: "folder") }
                    Button { name = "NewColor"; isNaming = true } label: { Label("Colour", systemImage: "paintpalette") }
                    Divider()
                    Button { showsFiles = true } label: { Label("Show Catalog Files", systemImage: "folder") }
                } label: { Label("Add", systemImage: "plus") }
            }
        }
        .sheet(isPresented: $showsFiles, onDismiss: reload) { CatalogFiles(workspace: workspace, folder: folder).environmentObject(app) }
        .moves(with: items.map(\.name))
        .onAppear(perform: reload)
        .onReceive(NotificationCenter.default.publisher(for: EditorDocument.reloadAll)) { _ in reload() }
        .photosPicker(isPresented: $isPicking, selection: $picked, matching: .images)
        .onChange(of: picked) { item in
            Task {
                if let file = await Live.pngFile(from: item, named: free("Picture")) { change { try editor.addPicture(file) } }
                picked = nil
            }
        }
        .fileImporter(isPresented: $isImporting, allowedContentTypes: Self.types, allowsMultipleSelection: true) { result in
            guard case .success(let files) = result else { return }
            change { for file in files { try Live.reading(file) { try editor.addPicture($0) } } }
        }
        .alert("New Colour", isPresented: $isNaming) {
            TextField("Name", text: $name).textInputAutocapitalization(.never).autocorrectionDisabled()
            Button("Add") { change { try editor.addColor(name, .init(light: .init(red: 0, green: 0.48, blue: 1, alpha: 1))) } }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func reload() {
        items = (try? editor.items()) ?? []
        isLoaded = true
        refresh = UUID()
    }

    private func change(_ work: () throws -> Void) {
        app.attempt(work)
        reload()
    }

    private func free(_ base: String) -> String {
        var name = base, number = 2
        while items.contains(where: { $0.name.lowercased() == name.lowercased() }) { (name, number) = ("\(base)\(number)", number + 1) }
        return name
    }
}

/// The catalog as ordinary files, on a page of its own.
private struct CatalogFiles: View {
    let workspace: Workspace, folder: URL
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            FolderView(workspace: workspace, folder: folder).toolbar { ToolbarItem(placement: .cancellationAction) { CancelButton("Close") { dismiss() } } }
        }
    }
}

/// A picture or a colour on a plain background.
struct CatalogThumbnail: View {
    let editor: CatalogEditor, item: CatalogEditor.Item, isDark: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        Group {
            if item.kind == .color {
                let color = editor.color(of: item)
                if let shade = isDark ? color?.dark ?? color?.light : color?.light { shape.fill(Color(shade)) } else { missing }
            } else if let file = editor.picture(of: item, isDark: isDark) ?? (isDark ? editor.picture(of: item, isDark: false) : nil), let image = Live.picture(file) {
                Image(uiImage: image).resizable().scaledToFit().padding(12)
            } else { missing }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(isDark ? Color.black : Color.gray.opacity(0.12), in: shape)
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.primary.opacity(0.08)))
    }

    private var missing: some View { Image(systemName: "questionmark").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity) }
}

/// One picture or colour, for light and dark.
private struct CatalogItemView: View {
    let workspace: Workspace, editor: CatalogEditor
    @State var item: CatalogEditor.Item
    @EnvironmentObject private var app: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var isTemplate = false
    @State private var color: AssetCatalog.Color?
    @State private var isForDark = false
    @State private var picked: PhotosPickerItem?
    @State private var isPicking = false
    @State private var isImporting = false
    @State private var isDeleting = false
    @State private var isRemovingDark = false
    @State private var refresh = UUID()

    var body: some View {
        Form {
            Section {
                HStack(spacing: 16) {
                    look("Light", isDark: false)
                    if item.kind != .icon { look("Dark", isDark: true) }
                }
                .id(refresh)
            } footer: {
                if item.kind == .picture, editor.picture(of: item, isDark: true) == nil { Text("Without a dark picture, the light one is used for both.") }
            }
            switch item.kind {
            case .picture: pictures
            case .color: colors
            case .icon: Section { Text("Change the app's icon in the Project tab.").foregroundStyle(.secondary) }
            case .other(let ending): Section { Text("Xphone can't change .\(ending) sets, and leaves them out of the app.").foregroundStyle(.secondary) }
            }
            if item.kind != .icon {
                Section("Name in Code") {
                    TextField("Name", text: $name).textInputAutocapitalization(.never).autocorrectionDisabled().submitLabel(.done).onSubmit(rename)
                    if name != item.name { Button("Rename", action: rename) }
                }
            }
            Section {
                NavigationLink("Show Files") { FolderView(workspace: workspace, folder: item.folder) }
                Button("Delete", role: .destructive) { isDeleting = true }
                    .confirmationDialog("Delete \(item.name)?", isPresented: $isDeleting, titleVisibility: .visible) {
                        Button("Delete", role: .destructive) {
                            app.attempt { try editor.delete(item) }
                            dismiss()
                        }
                    }
            }
        }
        .navigationTitle(item.name)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: load)
        .photosPicker(isPresented: $isPicking, selection: $picked, matching: .images)
        .onChange(of: picked) { new in
            Task {
                if let file = await Live.pngFile(from: new, named: item.name + (isForDark ? "-dark" : "")) { change { try editor.setPicture(file, of: item, isDark: isForDark) } }
                picked = nil
            }
        }
        .fileImporter(isPresented: $isImporting, allowedContentTypes: CatalogView.types) { result in
            if case .success(let file) = result { change { try Live.reading(file) { try editor.setPicture($0, of: item, isDark: isForDark) } } }
        }
    }

    private func look(_ title: String, isDark: Bool) -> some View {
        VStack {
            CatalogThumbnail(editor: editor, item: item, isDark: isDark).frame(height: 130)
            Text(title).font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var pictures: some View {
        Section {
            replace("Change Light Picture", isDark: false)
            replace(editor.picture(of: item, isDark: true) == nil ? "Add Dark Picture" : "Change Dark Picture", isDark: true)
            if editor.picture(of: item, isDark: true) != nil {
                Button("Remove Dark Picture", role: .destructive) { isRemovingDark = true }
                    .confirmationDialog("Remove the dark picture?", isPresented: $isRemovingDark, titleVisibility: .visible) {
                        Button("Remove", role: .destructive) { change { try editor.setPicture(nil, of: item, isDark: true) } }
                    }
            }
        }
        Section {
            Toggle("Only a Shape", isOn: .init(get: { isTemplate }, set: { new in change { try editor.setTemplate(new, of: item) } }))
        } footer: { Text("The app draws it in the colour of the text or button that it is in, like Xcode's \"Template Image\".") }
    }

    private func replace(_ title: String, isDark: Bool) -> some View {
        Menu {
            Button { (isForDark, isPicking) = (isDark, true) } label: { Label("From Photos", systemImage: "photo.on.rectangle") }
            Button { (isForDark, isImporting) = (isDark, true) } label: { Label("From Files", systemImage: "folder") }
        } label: { Label(title, systemImage: isDark ? "moon" : "sun.max") }
    }

    @ViewBuilder private var colors: some View {
        if let color {
            Section {
                ColorPicker("Light", selection: .init(get: { Color(color.light) }, set: { set(.init(light: .init($0), dark: color.dark)) }), supportsOpacity: true)
                Toggle("Different Colour in Dark Mode", isOn: .init(get: { color.dark != nil }, set: { set(.init(light: color.light, dark: $0 ? color.light : nil)) }))
                if let dark = color.dark {
                    ColorPicker("Dark", selection: .init(get: { Color(dark) }, set: { set(.init(light: color.light, dark: .init($0))) }), supportsOpacity: true)
                }
            }
        } else {
            Section { Button("Choose a Colour") { set(.init(light: .init(red: 0, green: 0.48, blue: 1, alpha: 1))) } }
        }
    }

    private func set(_ new: AssetCatalog.Color) { change { try editor.setColor(new, of: item) } }

    private func rename() {
        change { item = try editor.rename(item, to: name.trimmingCharacters(in: .whitespaces)) }
    }

    private func change(_ work: () throws -> Void) {
        app.attempt(work)
        load()
    }

    private func load() {
        (name, isTemplate, color) = (item.name, editor.isTemplate(item), editor.color(of: item))
        refresh = UUID()
    }
}

extension Color {
    init(_ shade: AssetCatalog.Color.Shade) {
        self.init(shade.isWide ? .displayP3 : .sRGB, red: shade.red, green: shade.green, blue: shade.blue, opacity: shade.alpha)
    }
}

extension AssetCatalog.Color.Shade {
    /// Colours that sRGB can't hold are kept as Display P3.
    init(_ color: Color) {
        func parts(_ space: CFString) -> [CGFloat]? {
            CGColorSpace(name: space).flatMap { UIColor(color).cgColor.converted(to: $0, intent: .defaultIntent, options: nil)?.components }
        }
        let plain = parts(CGColorSpace.extendedSRGB) ?? [0, 0, 0, 1]
        let isWide = plain.prefix(3).contains { $0 < -0.002 || $0 > 1.002 }
        let used = (isWide ? parts(CGColorSpace.displayP3) : nil) ?? plain
        func value(_ index: Int) -> Double { index < used.count ? min(1, max(0, Double(used[index]))) : 1 }
        self.init(red: value(0), green: value(1), blue: value(2), alpha: value(3), isWide: isWide)
    }
}
