import CoreData
import SwiftUI

@main
struct ShowcaseApp: App {
    @State private var counter = Counter()
    private let library: NSPersistentContainer = {
        let container = NSPersistentContainer(name: "Library")
        container.loadPersistentStores { _, error in if let error { fatalError("\(error)") } }
        return container
    }()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(counter)
                .environment(\.managedObjectContext, library.viewContext)
                .environment(\.accent, .brand)
        }
    }
}

/// One of the Swift macros that Xphone replaces.
@Observable
final class Counter {
    var taps = 0
    private(set) var history: [Date] = []
    @ObservationIgnored var note = ""

    func tap() {
        taps += 1
        history.append(.now)
    }
}

extension EnvironmentValues {
    @Entry var accent: Color = .gray
}
