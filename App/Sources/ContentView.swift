import SwiftUI
import XphoneCore

struct ContentView: View {
    @EnvironmentObject private var model: BuildModel
    @State private var picking = false

    var body: some View {
        NavigationStack {
            Form {
                if let problem = model.toolchainProblem {
                    Section("iOS SDK") { Label(problem, systemImage: "exclamationmark.triangle") }
                }
                Section("Project") {
                    if let project = model.project {
                        LabeledContent("Name", value: project.name)
                        LabeledContent("Bundle ID", value: project.bundleIdentifier)
                        LabeledContent("Swift files", value: "\(project.swiftFiles.count)")
                        ForEach(project.warnings, id: \.self) { Text($0).foregroundStyle(.secondary) }
                    }
                    Button(model.project == nil ? "Choose a folder" : "Choose another folder") { picking = true }
                        .disabled(model.isBuilding)
                }
                Section {
                    Button("Build IPA", action: model.build)
                        .disabled(model.project == nil || model.toolchainProblem != nil || model.isBuilding)
                    result
                }
            }
            .navigationTitle("Xphone")
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.folder], onCompletion: model.open)
    }

    @ViewBuilder private var result: some View {
        switch model.state {
        case .idle:
            EmptyView()
        case .building(let step):
            HStack { ProgressView(); Text(step) }
        case .built(let ipa):
            ShareLink("Export \(ipa.lastPathComponent)", item: ipa)
        case .failed(let message):
            Text(message).font(.system(.footnote, design: .monospaced)).foregroundStyle(.red).textSelection(.enabled)
        }
    }
}
