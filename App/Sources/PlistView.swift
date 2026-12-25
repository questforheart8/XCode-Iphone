import SwiftUI
import XphoneCore

/// Shows an Info.plist, or another property list, as named values that can be changed.
struct PlistView: View {
    let url: URL
    @ObservedObject var workspace: Workspace
    @State private var value: PlistValue?
    @State private var problem: String?

    var body: some View {
        Group {
            if let value {
                Form {
                    if let problem { Section { Text(problem).ink(.red) } }
                    PlistGroup(value: .init(get: { value }, set: save))
                    Section { NavigationLink { EditorView(url, workspace: workspace) } label: { TileRow("Edit as Text", nil, "chevron.left.forwardslash.chevron.right", .gray) } }
                }
                .navigationTitle(url.lastPathComponent)
                .subtitle(workspace.name)
                .navigationBarTitleDisplayMode(.inline)
            } else if problem != nil {
                // Something else than a list of named values, or a file with a mistake in it.
                EditorView(url, workspace: workspace)
            } else { ProgressView() }
        }
        .onAppear(perform: load)
        .onReceive(NotificationCenter.default.publisher(for: EditorDocument.reloadAll)) { _ in load() }
    }

    private func load() {
        do {
            value = try PlistValue.read(Data(contentsOf: url))
            problem = value == nil ? "This file has no named values." : nil
        } catch { (value, problem) = (nil, error.localizedDescription) }
    }

    private func save(_ new: PlistValue) {
        value = new
        do {
            try new.file().write(to: url, options: .atomic)
            problem = nil
        } catch { problem = error.localizedDescription }
    }
}

/// The values of a group or a list, each with its editor.
private struct PlistGroup: View {
    @Binding var value: PlistValue
    @State private var newKey = ""

    var body: some View {
        switch value {
        case .group(let group):
            if group.isEmpty { Section { Text("Nothing in here yet.").foregroundStyle(.secondary) } }
            Section {
                ForEach(group.keys.sorted(), id: \.self) { key in
                    PlistRow(name: key, value: .init(get: { group[key] ?? .text("") }, set: { set(key, $0) }))
                        .swipeActions { Button { set(key, nil) } label: { Label("Delete", systemImage: "trash") }.tint(.red) }
                }
            }
            Section {
                TextField("Key", text: $newKey).textInputAutocapitalization(.never).autocorrectionDisabled()
                kinds { set(newKey, $0); newKey = "" }.disabled(newKey.isEmpty || group[newKey] != nil)
            } header: { Text("Add a Value") } footer: { if group[newKey] != nil { Text("There is a value with this key already.") } }
        case .list(let items):
            Section {
                ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                    PlistRow(name: "Item \(index + 1)", value: .init(get: { item }, set: { set(index, $0) }))
                        .swipeActions { Button { set(index, nil) } label: { Label("Delete", systemImage: "trash") }.tint(.red) }
                }
                kinds { value = .list(items + [$0]) }
            }
        default: EmptyView()
        }
    }

    private func kinds(_ add: @escaping (PlistValue) -> Void) -> some View {
        Menu { ForEach(PlistValue.kinds, id: \.name) { kind in Button(kind.name) { add(kind.empty) } } } label: { Label("Add", systemImage: "plus.circle.fill") }
    }

    private func set(_ key: String, _ new: PlistValue?) {
        guard case .group(var group) = value else { return }
        group[key] = new
        value = .group(group)
    }
    private func set(_ index: Int, _ new: PlistValue?) {
        guard case .list(var items) = value, items.indices.contains(index) else { return }
        if let new { items[index] = new } else { items.remove(at: index) }
        value = .list(items)
    }
}

private struct PlistRow: View {
    let name: String
    @Binding var value: PlistValue

    var body: some View {
        switch value {
        case .text(let text): field(text) { .text($0) }
        case .flag(let flag): Toggle(name, isOn: .init(get: { flag }, set: { value = .flag($0) }))
        case .whole(let number): field("\(number)") { Int($0).map { .whole($0) } ?? Double($0).map { .decimal($0) } }.keyboardType(.numbersAndPunctuation)
        case .decimal(let number): field("\(number)") { Double($0).map { .decimal($0) } }.keyboardType(.numbersAndPunctuation)
        case .date(let date): LabeledContent(name, value: date.formatted())
        case .data(let data): LabeledContent(name, value: "\(data.count) bytes")
        case .list(let items): more("\(items.count) items")
        case .group(let group): more("\(group.count) values")
        }
    }

    /// Text that isn't a value of this kind is left out.
    private func field(_ text: String, _ make: @escaping (String) -> PlistValue?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(name).font(.caption).foregroundStyle(.secondary)
            TextField("Empty", text: .init(get: { text }, set: { if let new = make($0) { value = new } })).textInputAutocapitalization(.never).autocorrectionDisabled()
        }
    }

    private func more(_ size: String) -> some View {
        NavigationLink {
            Form { PlistGroup(value: $value) }.navigationTitle(name).navigationBarTitleDisplayMode(.inline)
        } label: { LabeledContent(name, value: size) }
    }
}
