import SwiftUI

// Liquid Glass and other things that newer systems have, with a plain look for older ones.

extension View {
    /// Glass around something that floats above the page.
    @ViewBuilder func floating<S: Shape>(in shape: S, isInteractive: Bool = false) -> some View {
        if #available(iOS 26, *) { glassEffect(.regular.interactive(isInteractive), in: shape) } else { background(.regularMaterial, in: shape) }
    }

    @ViewBuilder func glassButton(isMain: Bool = false) -> some View {
        if #available(iOS 26, *) {
            if isMain { buttonStyle(.glassProminent) } else { buttonStyle(.glass) }
        } else if isMain { buttonStyle(.borderedProminent) } else { buttonStyle(.bordered) }
    }

    /// Something that floats at the bottom, with the page going on behind it.
    @ViewBuilder func bottomBar<Bar: View>(@ViewBuilder _ bar: () -> Bar) -> some View {
        if #available(iOS 26, *) { safeAreaBar(edge: .bottom, content: bar) } else { safeAreaInset(edge: .bottom, content: bar) }
    }

    /// The tab bar shrinks while the person scrolls down.
    @ViewBuilder func shrinkingTabBar() -> some View {
        if #available(iOS 26, *) { tabBarMinimizeBehavior(.onScrollDown) } else { self }
    }

    /// A tap that can be felt when a build ends.
    @ViewBuilder func feelsBuilds(of workspace: Workspace) -> some View {
        if #available(iOS 17, *) {
            sensoryFeedback(trigger: workspace.outcome) {
                switch workspace.outcome {
                case .built: return .success
                case .failed: return .error
                case .none: return nil
                }
            }
        } else { self }
    }
}

/// Keeps pieces of glass that are close together looking like one material.
struct GlassGroup<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View {
        if #available(iOS 26, *) { GlassEffectContainer(spacing: 8, content: content) } else { content() }
    }
}

/// A coloured tile with a project's first letter. The colour always stays the same for one name.
struct ProjectTile: View {
    let name: String
    var body: some View {
        let hue = Double(name.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xffff } % 360) / 360
        Text(name.prefix(1).uppercased()).font(.headline).foregroundStyle(.white).frame(width: 40, height: 40)
            .background(Color(hue: hue, saturation: 0.65, brightness: 0.75), in: RoundedRectangle(cornerRadius: 10))
            .accessibilityHidden(true)
    }
}

/// How the build is going, above the tab bar on every screen of a project.
@available(iOS 26, *)
private struct BuildStatus: View {
    @ObservedObject var workspace: Workspace
    let open: () -> Void
    @EnvironmentObject private var app: AppModel
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement

    var body: some View {
        HStack(spacing: 10) {
            Button(action: open) {
                HStack(spacing: 10) {
                    switch workspace.state {
                    case .idle: EmptyView()
                    case .working(let step):
                        ProgressView()
                        Text(step).lineLimit(1)
                    case .built(let ipa):
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                        Text(ipa.lastPathComponent).lineLimit(1)
                    case .failed:
                        let errors = workspace.issues.filter { $0.severity == .error }.count
                        Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
                        Text(errors == 0 ? "The build failed" : errors == 1 ? "1 error" : "\(errors) errors").lineLimit(1)
                    }
                }
                .font(.subheadline).frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
            switch workspace.state {
            case .working: Button(action: workspace.stopBuild) { Image(systemName: "stop.fill") }.accessibilityLabel("Stop")
            case .built(let ipa): Button { app.sharing = .init(file: ipa) } label: { Image(systemName: "square.and.arrow.up") }.accessibilityLabel("Export")
            // Next to a small tab bar there is room for one thing only.
            case .failed: if placement != .inline { Button(action: workspace.startBuild) { Image(systemName: "arrow.clockwise") }.accessibilityLabel("Build again") }
            case .idle: EmptyView()
            }
        }
        .padding(.horizontal)
    }
}

struct BuildAccessory: ViewModifier {
    @ObservedObject var workspace: Workspace
    /// The Build tab says the same at greater length.
    let isHidden: Bool, open: () -> Void

    func body(content: Content) -> some View {
        if #available(iOS 26.1, *) {
            content.tabViewBottomAccessory(isEnabled: !isHidden && workspace.hasNews) { BuildStatus(workspace: workspace, open: open) }
        } else { content }
    }
}
