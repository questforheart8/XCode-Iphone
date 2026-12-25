import SwiftUI
import XphoneCore

// The app's look in one place: Liquid Glass and other things that newer systems have, with a plain look for older ones, and
// the small pieces that all screens are made of.

extension View {
    /// Glass around something that floats above the page.
    @ViewBuilder func floating<S: Shape>(in shape: S, isInteractive: Bool = false) -> some View {
        if #available(iOS 26, *) { glassEffect(.regular.interactive(isInteractive), in: shape) } else { background(.regularMaterial, in: shape) }
    }

    /// A button that floats. Glass is only for what floats above a page: buttons in the page itself use `pageButton`.
    @ViewBuilder func glassButton(isMain: Bool = false) -> some View {
        if #available(iOS 26, *) {
            if isMain { buttonStyle(.glassProminent) } else { buttonStyle(.glass) }
        } else if isMain { buttonStyle(.borderedProminent) } else { buttonStyle(.bordered) }
    }

    @ViewBuilder func pageButton(isMain: Bool = false) -> some View {
        if isMain { buttonStyle(.borderedProminent) } else { buttonStyle(.bordered) }
    }

    /// Lets pieces of glass in one `GlassGroup` flow into each other when they come and go.
    @ViewBuilder func flows(_ id: String, in space: Namespace.ID) -> some View {
        if #available(iOS 26, *) { glassEffectID(id, in: space) } else { self }
    }

    /// Makes a button round. iOS 16 has only the capsule for that.
    @ViewBuilder func roundButton() -> some View {
        if #available(iOS 17, *) { buttonBorderShape(.circle) } else { buttonBorderShape(.capsule) }
    }

    /// Glass casts light and shadow a little outside its shape, which a scrolling row must not cut off.
    @ViewBuilder func showsEdges() -> some View {
        if #available(iOS 17, *) { scrollClipDisabled() } else { self }
    }

    /// A sheet that is half a page high at first. On iOS 26 its background is glass, which the form lets through.
    @ViewBuilder func halfSheet() -> some View {
        if #available(iOS 26, *) { scrollContentBackground(.hidden).presentationDetents([.medium, .large]) } else { presentationDetents([.medium, .large]) }
    }

    /// Something that floats at the bottom, with the page going on behind it.
    @ViewBuilder func bottomBar<Bar: View>(@ViewBuilder _ bar: () -> Bar) -> some View {
        if #available(iOS 26, *) { safeAreaBar(edge: .bottom, content: bar) } else { safeAreaInset(edge: .bottom, content: bar) }
    }

    /// The tab bar shrinks while the person scrolls down.
    @ViewBuilder func shrinkingTabBar() -> some View {
        if #available(iOS 26, *) { tabBarMinimizeBehavior(.onScrollDown) } else { self }
    }

    /// A small second line under a page's title.
    @ViewBuilder func subtitle(_ text: String) -> some View {
        if #available(iOS 26, *) { navigationSubtitle(Text(verbatim: text)) } else { self }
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

    /// Moves to the new state, unless the person asked their iPhone for less motion.
    func moves<V: Equatable>(with value: V) -> some View { modifier(Motion(value: value)) }

    /// A symbol that jumps once when something new happens.
    @ViewBuilder func jumps<V: Equatable>(with value: V) -> some View {
        if #available(iOS 17, *) { symbolEffect(.bounce, value: value) } else { self }
    }

    /// Where a page grows out of when it opens, and the page itself.
    @ViewBuilder func zoomSource(_ id: String, in space: Namespace.ID) -> some View {
        if #available(iOS 18, *) { matchedTransitionSource(id: id, in: space) } else { self }
    }
    @ViewBuilder func zooms(from id: String, in space: Namespace.ID) -> some View {
        if #available(iOS 18, *) { navigationTransition(.zoom(sourceID: id, in: space)) } else { self }
    }

    /// Text in a colour. It is darker on a light page, where orange and green are hard to read.
    func ink(_ color: Color) -> some View { modifier(Ink(color: color)) }

    /// A sheet that grows out of the button with the same id. Only iOS 26 can do that with buttons in a bar.
    @ViewBuilder func growsOut(of id: String, in space: Namespace.ID) -> some View {
        if #available(iOS 26, *) { navigationTransition(.zoom(sourceID: id, in: space)) } else { self }
    }

    /// A list row that brings its own background.
    func bareRow() -> some View { listRowInsets(EdgeInsets()).listRowBackground(Color.clear).listRowSeparator(.hidden) }
}

private struct Motion<V: Equatable>: ViewModifier {
    let value: V
    @Environment(\.accessibilityReduceMotion) private var isCalm
    func body(content: Content) -> some View { content.animation(isCalm ? nil : .spring(response: 0.4, dampingFraction: 0.85), value: value) }
}

private struct Ink: ViewModifier {
    let color: Color
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View { content.foregroundStyle(color).brightness(scheme == .dark ? 0 : -0.3) }
}

/// Keeps pieces of glass that are close together looking like one material.
struct GlassGroup<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View {
        if #available(iOS 26, *) { GlassEffectContainer(spacing: 8, content: content) } else { content() }
    }
}

// MARK: Tiles

/// A white symbol on a coloured tile, like in the iPhone's Settings.
struct IconTile: View {
    let symbol: String, color: Color
    @ScaledMetric private var side: CGFloat

    init(_ symbol: String, _ color: Color, side: CGFloat = 30) {
        (self.symbol, self.color) = (symbol, color)
        _side = ScaledMetric(wrappedValue: side)
    }

    var body: some View {
        Image(systemName: symbol).font(.system(size: side * 0.5, weight: .semibold)).foregroundStyle(.white)
            .frame(width: side, height: side).background(color.gradient, in: RoundedRectangle(cornerRadius: side * 0.27, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// A project's own colours. They always stay the same for one name, and white text is easy to read on them.
struct ProjectColors {
    let top: Color, bottom: Color
    private static let all: [(UInt32, UInt32)] = [
        (0x14808F, 0x0B5F78), (0xC95A17, 0x9C3F0E), (0x7657DD, 0x5234B0), (0xC93F72, 0x97264F),
        (0x2A6BE0, 0x1A48A8), (0x2B8049, 0x1B5C35), (0xB6453C, 0x87291F), (0x5C6675, 0x3D4654),
    ]

    init(_ name: String) {
        let place = name.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xffff } % Self.all.count
        (top, bottom) = (Self.color(Self.all[place].0), Self.color(Self.all[place].1))
    }

    var gradient: LinearGradient { LinearGradient(colors: [top, bottom], startPoint: .topLeading, endPoint: .bottomTrailing) }
    private static func color(_ hex: UInt32) -> Color {
        Color(red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255)
    }
}

/// A project's app icon, or its first letter as long as it has none.
struct ProjectTile: View {
    let folder: URL
    var side: CGFloat = 44, isOnColor = false
    @EnvironmentObject private var app: AppModel
    @State private var icon: UIImage?

    var body: some View {
        let name = folder.lastPathComponent, shape = RoundedRectangle(cornerRadius: side * 0.225, style: .continuous)
        ZStack {
            if let icon { Image(uiImage: icon).resizable().scaledToFill() } else {
                if isOnColor { shape.fill(Color.white.opacity(0.22)) } else { shape.fill(ProjectColors(name).gradient) }
                Text(name.prefix(1).uppercased()).font(.system(size: side * 0.46, weight: .bold, design: .rounded)).foregroundStyle(.white)
            }
        }
        .frame(width: side, height: side).clipShape(shape)
        .overlay(shape.strokeBorder(Color.primary.opacity(0.08)))
        .accessibilityHidden(true)
        .task(id: folder) { icon = await app.icon(of: folder) }
    }
}

/// A short word about something, such as "New".
struct Chip: View {
    let text: String, color: Color
    init(_ text: String, _ color: Color) { (self.text, self.color) = (text, color) }
    var body: some View {
        Text(text).font(.footnote.weight(.semibold)).ink(color).padding(.horizontal, 9).padding(.vertical, 4)
            .background(color.opacity(0.14), in: Capsule()).fixedSize()
    }
}

/// A name with a smaller line under it, beside a tile.
struct TileRow<Tile: View>: View {
    let title: String, detail: String?
    @ViewBuilder let tile: () -> Tile

    var body: some View {
        HStack(spacing: 14) {
            tile()
            VStack(alignment: .leading, spacing: 1) {
                Text(title).foregroundStyle(Color.primary).lineLimit(2)
                if let detail { Text(detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(2) }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}
extension TileRow where Tile == IconTile {
    init(_ title: String, _ detail: String? = nil, _ symbol: String, _ color: Color) {
        self.init(title: title, detail: detail) { IconTile(symbol, color) }
    }
}

/// A page with nothing on it yet, which says what to do.
struct EmptyPage<Actions: View>: View {
    let title: String, symbol: String, text: String
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        if #available(iOS 17, *) {
            ContentUnavailableView { Label(title, systemImage: symbol) } description: { Text(text) } actions: { actions() }
        } else {
            VStack(spacing: 12) {
                Image(systemName: symbol).font(.system(size: 48)).foregroundStyle(.secondary).accessibilityHidden(true)
                Text(title).font(.title2.bold())
                Text(text).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                actions().padding(.top, 4)
            }
            .padding(32).frame(maxWidth: .infinity)
        }
    }
}
extension EmptyPage where Actions == EmptyView {
    init(title: String, symbol: String, text: String) { self.init(title: title, symbol: symbol, text: text) { EmptyView() } }
}

/// One wide button for the most important thing on a page. It is glass only where it floats above the page.
struct WideButton: View {
    let title: String, symbol: String?, isMain: Bool, floats: Bool, action: () -> Void
    init(_ title: String, _ symbol: String? = nil, isMain: Bool = false, floats: Bool = false, action: @escaping () -> Void) {
        (self.title, self.symbol, self.isMain, self.floats, self.action) = (title, symbol, isMain, floats, action)
    }

    var body: some View {
        if floats { button.glassButton(isMain: isMain) } else { button.pageButton(isMain: isMain) }
    }

    private var button: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let symbol { Image(systemName: symbol).accessibilityHidden(true) }
                Text(title)
            }
            .fontWeight(.semibold).frame(maxWidth: .infinity)
        }
        .buttonBorderShape(.capsule).controlSize(.large)
    }
}

/// A ring that fills up. Without a known part, it turns.
struct ProgressRing: View {
    let part: Double?
    var width: CGFloat = 3
    @Environment(\.accessibilityReduceMotion) private var isCalm
    @State private var isTurning = false

    var body: some View {
        ZStack {
            Circle().stroke(Color.primary.opacity(0.1), lineWidth: width)
            Circle().trim(from: 0, to: part ?? 0.25).stroke(Color.accentColor, style: StrokeStyle(lineWidth: width, lineCap: .round))
                .rotationEffect(.degrees(part == nil && isTurning ? 270 : -90))
                .animation(part == nil && !isCalm ? .linear(duration: 1.2).repeatForever(autoreverses: false) : nil, value: isTurning)
                .animation(isCalm ? nil : .linear(duration: 1), value: part)
        }
        .padding(width / 2)
        .onAppear { isTurning = true }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(part.map { "\(Int($0 * 100)) percent" } ?? "Working")
    }
}

// MARK: The build, on every screen

/// How the build is going, in one line.
struct BuildStatus: View {
    @ObservedObject var workspace: Workspace
    var isSmall = false
    let open: () -> Void
    @EnvironmentObject private var app: AppModel

    var body: some View {
        HStack(spacing: 10) {
            Button(action: open) {
                HStack(spacing: 10) {
                    switch workspace.state {
                    case .idle: EmptyView()
                    case .working(let step):
                        TimelineView(.periodic(from: Date(), by: 1)) { time in
                            HStack(spacing: 10) {
                                ProgressRing(part: workspace.part(at: time.date)).frame(width: 24, height: 24)
                                lines(step, BuildClock.text(workspace.clock?.seconds(at: time.date) ?? 0))
                            }
                        }
                    case .built(let ipa):
                        Image(systemName: "checkmark.circle.fill").font(.title3).foregroundStyle(.green)
                        lines("\(workspace.name) is ready", ipa.lastPathComponent)
                    case .failed:
                        Image(systemName: "xmark.octagon.fill").font(.title3).foregroundStyle(.red)
                        lines(workspace.failure, "Tap to see why")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Group {
                switch workspace.state {
                case .working: Button(action: workspace.stopBuild) { Image(systemName: "stop.fill") }.accessibilityLabel("Stop")
                case .built(let ipa): Button { app.sharing = .init(file: ipa) } label: { Image(systemName: "square.and.arrow.up") }.accessibilityLabel("Export")
                // Next to a small tab bar there is room for one thing only.
                case .failed: if !isSmall { Button(action: workspace.startBuild) { Image(systemName: "arrow.clockwise") }.accessibilityLabel("Build Again") }
                case .idle: EmptyView()
                }
            }
            .buttonStyle(.plain).font(.body.weight(.semibold)).frame(minWidth: 32, minHeight: 32)
        }
        .padding(.horizontal)
        .moves(with: workspace.outcome)
    }

    private func lines(_ first: String, _ second: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(first).font(.subheadline.weight(.semibold)).lineLimit(1)
            if !isSmall { Text(second).font(.caption).foregroundStyle(.secondary).lineLimit(1).monospacedDigit() }
        }
    }
}

/// The same line on a piece of glass of its own, where there is no tab bar to hold it.
struct FloatingBuildStatus: View {
    @ObservedObject var workspace: Workspace
    let open: () -> Void
    var body: some View {
        BuildStatus(workspace: workspace, open: open).padding(.vertical, 7).floating(in: Capsule(), isInteractive: true)
            .padding(.horizontal).padding(.bottom, 8)
    }
}

@available(iOS 26, *)
private struct TabAccessory: View {
    let workspace: Workspace, open: () -> Void
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    var body: some View { BuildStatus(workspace: workspace, isSmall: placement == .inline, open: open) }
}

struct BuildAccessory: ViewModifier {
    @ObservedObject var workspace: Workspace
    /// The Build tab says the same at greater length.
    let isHidden: Bool, open: () -> Void

    static var hasSystemPlace: Bool { if #available(iOS 26.1, *) { return true } else { return false } }

    func body(content: Content) -> some View {
        if #available(iOS 26.1, *) {
            content.tabViewBottomAccessory(isEnabled: !isHidden && workspace.hasNews) { TabAccessory(workspace: workspace, open: open) }
        } else { content }
    }
}
