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
    @State private var isForgetting = false

    private var freeSpace: String? {
        let values = try? AppModel.projectsFolder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
    }

    @State private var size: Int64?

    var body: some View {
        NavigationStack {
            Form {
                sdk
                gitHub
                Section("Editor") {
                    Stepper(value: $fontSize, in: 9...24) {
                        HStack(spacing: 14) {
                            IconTile("textformat.size", .gray)
                            Text("Text Size")
                            Spacer()
                            Text("\(Int(fontSize))").foregroundStyle(.secondary).monospacedDigit()
                        }
                    }
                    Text("let tide = 6.42").font(.system(size: fontSize, design: .monospaced)).accessibilityHidden(true)
                }
                Section {
                    // The Files app opens with this address. Projects are ordinary folders there.
                    if let files = URL(string: "shareddocuments://" + (AppModel.projectsFolder.path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? "")) {
                        Button { UIApplication.shared.open(files) } label: { TileRow("Projects in Files", nil, "folder.fill", .blue) }
                    }
                    NavigationLink { LicensesView() } label: { TileRow("Licenses", nil, "doc.text.fill", .gray) }
                } footer: { Text("Xphone keeps your code on this iPhone. It talks only to GitHub, and sends reports only when you press Send.\n\nXphone \(Live.version)") }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { DoneButton { dismiss() } } }
            .fileImporter(isPresented: $isImporting, allowedContentTypes: [UTType(filenameExtension: "xip") ?? .item, .archive, .data]) { result in
                if case .success(let file) = result { app.importXcode(file) }
            }
            // The first screen's messages can't show on top of this one.
            .alert(item: $app.notice) { Alert(title: Text($0.title), message: Text($0.text)) }
            .task(id: app.sdk == .ready) { size = app.sdk == .ready ? await CompilerService.shared.sdkSize() : nil }
            .moves(with: app.sdk == .ready)
        }
    }

    private var sdk: some View {
        Section {
            if let work = app.sdkWork {
                VStack(alignment: .leading, spacing: 12) {
                    TileRow(title: work.text, detail: work.part.map { "\(Int($0 * 100)) percent" } ?? "This takes a few minutes") { IconTile("shippingbox.fill", .blue, side: 44) }
                    if let part = work.part { ProgressView(value: part) } else { ProgressView().frame(maxWidth: .infinity) }
                }
                if work.part != nil { Button("Stop", role: .destructive, action: app.stopImport) }
            } else {
                switch app.sdk {
                case .ready:
                    HStack {
                        TileRow(title: "iOS \(SDKStore.neededVersion) SDK", detail: size.map { "Ready, uses " + ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "Ready") { IconTile("shippingbox.fill", .blue, side: 44) }
                        Image(systemName: "checkmark.circle.fill").font(.title2).foregroundStyle(.green).accessibilityHidden(true)
                    }
                    Button("Remove SDK", role: .destructive) { isRemoving = true }
                        .confirmationDialog("Remove the SDK? You need the Xcode download to add it again.", isPresented: $isRemoving, titleVisibility: .visible) {
                            Button("Remove", role: .destructive, action: app.removeSDK)
                        }
                case .needsPreparing:
                    TileRow(title: "Almost Ready", detail: "The SDK is here, and must be prepared once for the compiler.") { IconTile("shippingbox.fill", .orange, side: 44) }
                    WideButton("Prepare", isMain: true, action: app.prepareSDK).bareRow()
                case .missing, .incomplete:
                    if app.sdk == .incomplete {
                        TileRow(title: "The SDK Isn't Complete", detail: "Choose the Xcode download again. Xphone then replaces it.") { IconTile("exclamationmark.triangle.fill", .orange, side: 44) }
                    }
                    Link(destination: URL(string: "https://developer.apple.com/download/all/?q=Xcode%20\(SDKStore.neededVersion)")!) {
                        TileRow(title: "Download Xcode \(SDKStore.neededVersion)", detail: "From Apple, with your Apple account") { IconTile("1.circle.fill", .blue) }
                    }
                    Button { isImporting = true } label: {
                        TileRow(title: "Choose the Downloaded File", detail: "Xcode_26.5_Apple_silicon.xip, 2.3 GB") { IconTile("2.circle.fill", .blue) }
                    }
                }
            }
        } header: { Text("iOS SDK") } footer: {
            if app.sdk != .ready {
                Text("Apple doesn't allow others to share its SDK, so you download it yourself. Take it only from Apple's site: Xphone checks that the file is whole and the right version, but iOS has no way to check Apple's signature on it. You can delete the file afterwards. Keep Xphone open while it works.\(freeSpace.map { " Free space: \($0)." } ?? "")")
            }
        }
    }

    private var gitHub: some View {
        Section {
            if app.hasToken {
                TileRow("Token", "Saved in this iPhone's keychain", "key.fill", .indigo)
                Link("See Your Tokens on GitHub", destination: URL(string: "https://github.com/settings/\(isWide ? "tokens" : "personal-access-tokens")")!)
                Button("Remove Token", role: .destructive) { isForgetting = true }
                    .confirmationDialog("Remove the token?", isPresented: $isForgetting, titleVisibility: .visible) {
                        Button("Remove", role: .destructive) { app.save(token: "") }
                    } message: { Text("Xphone forgets it, and can't send code until you add another. The token itself goes on working until you also delete it on GitHub.") }
            } else {
                Link(destination: GitHubSync.tokenPage) { TileRow(title: "Create a Token on GitHub", detail: "Choose \"Only select repositories\" and your app's repositories") { IconTile("1.circle.fill", .indigo) } }
                HStack(spacing: 14) {
                    IconTile("2.circle.fill", .indigo)
                    SecureField("Paste it here", text: $token)
                    if !token.isEmpty { Button("Save") { app.save(token: token); token = "" }.fontWeight(.semibold) }
                }
            }
        } header: { Text("GitHub") } footer: {
            if app.hasToken, isWide {
                Text("The token stays on this iPhone. This is one of GitHub's older kind, which often opens all your repositories. A token made with the link above, after you remove this one, opens only those that you pick.").ink(.orange)
            } else { Text("The token stays on this iPhone. A token made with GitHub's page opens only the repositories that you pick there, and only their code and pull requests.") }
        }
    }

    /// Tokens of the newer kind start with `github_pat_`.
    private var isWide: Bool { app.token?.hasPrefix("github_pat_") == false }
}

/// The blue check that closes a page on iOS 26, and the word before that.
struct DoneButton: View {
    let action: () -> Void
    var body: some View {
        if #available(iOS 26, *) { Button(role: .confirm, action: action) { Label("Done", systemImage: "checkmark") } } else { Button("Done", action: action) }
    }
}

/// The cross that leaves a page without doing anything on iOS 26, and the word before that.
struct CancelButton: View {
    let title: String, action: () -> Void
    init(_ title: String = "Cancel", action: @escaping () -> Void) { (self.title, self.action) = (title, action) }
    var body: some View {
        if #available(iOS 26, *) { Button(role: .close, action: action) { Label(title, systemImage: "xmark") } } else { Button(title, action: action) }
    }
}

private struct LicensesView: View {
    @State private var text = ""
    var body: some View {
        ScrollView { Text(text).font(.caption).textSelection(.enabled).padding() }
            .navigationTitle("Licenses")
            .onAppear {
                text = ["NOTICE.md", "Licenses.txt"].compactMap { Bundle.main.url(forResource: $0, withExtension: nil) }
                    .compactMap { try? String(contentsOf: $0, encoding: .utf8) }.joined(separator: "\n\n")
            }
    }
}
