import AVKit
import Charts
import Combine
import CoreLocation
import CryptoKit
import MapKit
import Network
import OSLog
import PhotosUI
import RegexBuilder
import StoreKit
import SwiftUI
import UniformTypeIdentifiers
import UserNotifications
import WebKit

/// Uses many of Apple's frameworks and of Swift's own parts, from iOS 16 on. Older versions need the most help from the
/// compiler's own libraries.
@main
struct BroadApp: App {
    @StateObject private var model = Model()
    var body: some Scene {
        WindowGroup {
            TabView {
                NumbersView(model: model).tabItem { Label("Numbers", systemImage: "chart.bar") }
                PlacesView().tabItem { Label("Places", systemImage: "map") }
                Web(address: URL(string: "https://example.com")!).tabItem { Label("Web", systemImage: "globe") }
            }
            .task { await model.load() }
        }
    }
}

struct Point: Codable, Identifiable, Hashable, Sendable { let id: Int; var value: Double }

actor Store {
    private var points: [Point] = []
    func add(_ new: [Point]) -> Int { points += new; return points.count }
}

@MainActor final class Model: ObservableObject {
    @Published var points: [Point] = []
    @Published private(set) var text = ""
    @AppStorage("count") var count = 0
    private var bag: Set<AnyCancellable> = []
    private let store = Store(), log = Logger(subsystem: "com.xphone.Broad", category: "model")

    init() {
        $points.map(\.count).removeDuplicates().sink { [weak self] in self?.count = $0 }.store(in: &bag)
    }

    func load() async {
        let made = await withTaskGroup(of: Point.self) { group in
            for index in 0..<8 { group.addTask { Point(id: index, value: sin(Double(index))) } }
            var all: [Point] = []
            for await point in group { all.append(point) }
            return all.sorted { $0.id < $1.id }
        }
        let count = await store.add(made)
        do {
            let data = try JSONEncoder().encode(made)
            points = try JSONDecoder().decode([Point].self, from: data)
            text = SHA256.hash(data: data).prefix(4).map { String(format: "%02x", $0) }.joined()
            try await Task.sleep(for: .milliseconds(10))
        } catch { log.error("\(error.localizedDescription)") }
        let number = Regex { Capture { OneOrMore(.digit) }; " points" }
        if let match = "\(count) points".firstMatch(of: number), "a1".contains(/[a-z][0-9]/) { log.info("Found \(match.1)") }
    }
}

struct NumbersView: View {
    @ObservedObject var model: Model
    @State private var picked: PhotosPickerItem?
    @Environment(\.requestReview) private var requestReview

    var body: some View {
        NavigationStack {
            Form {
                Chart(model.points) { LineMark(x: .value("Place", $0.id), y: .value("Value", $0.value)) }.frame(height: 160)
                Text(model.text).monospaced()
                PhotosPicker("Choose a Picture", selection: $picked, matching: .images)
                ShareLink(item: model.text)
                Button("Review") { requestReview() }
                if let first = model.points.first { Text(first.value, format: .number.precision(.fractionLength(2))) }
                effect(Text("Glass"))
            }
            .navigationTitle(Text("Numbers"))
        }
    }

    @ViewBuilder private func effect(_ text: Text) -> some View {
        if #available(iOS 26, *) { text.glassEffect() } else if #available(iOS 17, *) { text.symbolEffect(.pulse) } else { text }
    }
}

struct PlacesView: View {
    @State private var region = MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: 51.5, longitude: 0), span: .init(latitudeDelta: 1, longitudeDelta: 1))
    var body: some View {
        VStack {
            Map(coordinateRegion: $region)
            VideoPlayer(player: AVPlayer())
        }
        .onAppear { UNUserNotificationCenter.current().getNotificationSettings { _ in } }
    }
}

struct Web: UIViewRepresentable {
    let address: URL
    func makeUIView(context: Context) -> WKWebView { WKWebView() }
    func updateUIView(_ view: WKWebView, context: Context) { view.load(URLRequest(url: address)) }
}

/// Newer language features.
func each<each Item: CustomStringConvertible>(_ item: repeat each Item) -> [String] {
    var texts: [String] = []
    repeat texts.append((each item).description)
    return texts
}
func largest<Value: Comparable>(_ values: some Collection<Value>) -> Value? { values.max() }
let monitor = NWPathMonitor(), kind = UTType.png, words = each(1, "a", 2.5), top = largest([3, 1, 2])
