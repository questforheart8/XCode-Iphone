import SwiftUI
import UniformTypeIdentifiers
import XphoneCore

struct SettingsView: View {
    @EnvironmentObject private var app: AppModel
    @Environment(\.dismiss) private var dismiss
    @AppStorage("fontSize") private var fontSize = 13.0
    @State private var token = ""
    @State private var isImporting = false
    @State private var isRemoving = false

    private var freeSpace: String? {
        let values = try? AppModel.projectsFolder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
    }

    var body: some View {
        NavigationStack {
            Form {
                sdk
                gitHub
                Section("Editor") {
                    Stepper("Text size: \(Int(fontSize))", value: $fontSize, in: 9...24)
                }
                Section {
                    NavigationLink("Licenses") { LicensesView() }
                } footer: { Text("Xphone keeps your code on this iPhone. It talks only to GitHub, and sends reports only when you press Send.") }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .fileImporter(isPresented: $isImporting, allowedContentTypes: [UTType(filenameExtension: "xip") ?? .item, .archive, .data]) { result in
                if case .success(let file) = result { app.importXcode(file) }
            }
            // The first screen's messages can't show on top of this one.
            .alert(item: $app.notice) { Alert(title: Text($0.title), message: Text($0.text)) }
        }
    }

    private var sdk: some View {
        Section {
            if let work = app.sdkWork {
                VStack(alignment: .leading) {
                    Text(work.text)
                    if let part = work.part { ProgressView(value: part) } else { ProgressView() }
                }
                if work.part != nil { Button("Stop", role: .destructive, action: app.stopImport) }
            } else {
                switch app.sdk {
                case .ready:
                    Label("iOS \(SDKStore.neededVersion) SDK is ready", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    Button("Remove the SDK", role: .destructive) { isRemoving = true }
                        .confirmationDialog("Remove the SDK? You need the Xcode download to add it again.", isPresented: $isRemoving, titleVisibility: .visible) {
                            Button("Remove", role: .destructive, action: app.removeSDK)
                        }
                case .needsPreparing:
                    Text("The SDK is here, but must be prepared once for the compiler.")
                    Button("Prepare", action: app.prepareSDK)
                case .missing:
                    Link("1. Download Xcode \(SDKStore.neededVersion) from Apple",
                         destination: URL(string: "https://developer.apple.com/download/all/?q=Xcode%20\(SDKStore.neededVersion)")!)
                    Button("2. Choose the downloaded .xip file") { isImporting = true }
                }
            }
        } header: { Text("iOS SDK") } footer: {
            Text("Apple doesn't allow others to share its SDK, so you download it with your own Apple account: the file Xcode_26.5_Apple_silicon.xip, 2.3 GB. You can delete it afterwards. Keep Xphone open while it works.\(freeSpace.map { " Free space: \($0)." } ?? "")")
        }
    }

    private var gitHub: some View {
        Section {
            if app.hasToken {
                Label("A token is saved in the keychain", systemImage: "key.fill")
                Button("Remove the token", role: .destructive) { app.save(token: "") }
            } else {
                Link("1. Make a token on GitHub", destination: GitHubSync.tokenPage)
                SecureField("2. Paste it here", text: $token)
                Button("Save") { app.save(token: token); token = "" }.disabled(token.isEmpty)
            }
        } header: { Text("GitHub") } footer: {
            Text("On GitHub, choose \"Only select repositories\" and pick your app's repositories. The token can only read and write code and pull requests there.")
        }
    }
}

private struct LicensesView: View {
    @State private var text = ""
    var body: some View {
        ScrollView { Text(text).font(.system(size: 11)).textSelection(.enabled).padding() }
            .navigationTitle("Licenses")
            .onAppear {
                text = ["NOTICE.md", "Licenses.txt"].compactMap { Bundle.main.url(forResource: $0, withExtension: nil) }
                    .compactMap { try? String(contentsOf: $0, encoding: .utf8) }.joined(separator: "\n\n")
            }
    }
}
