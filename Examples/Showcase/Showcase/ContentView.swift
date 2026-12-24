import CoreData
import SwiftUI

/// Uses one of everything that Xphone must do without Apple's own tools: asset colours and pictures, a Core Data
/// model, `@Observable`, `@Entry` and `#Preview`.
struct ContentView: View {
    @Environment(Counter.self) private var counter
    @Environment(\.accent) private var accent
    @Environment(\.managedObjectContext) private var context
    @FetchRequest(sortDescriptors: [SortDescriptor(\.added, order: .reverse)]) private var books: FetchedResults<Book>

    var body: some View {
        @Bindable var counter = counter
        NavigationStack {
            List {
                Section {
                    Image(.mark)
                    Text("Catalog colour").foregroundStyle(Color("Brand"))
                    Text("UIKit colour").foregroundStyle(Color(uiColor: UIColor(named: "Brand") ?? .red))
                }
                Section("Observable") {
                    Stepper("Taps: \(counter.taps)", value: $counter.taps)
                    Button("Tap") { counter.tap() }.tint(accent)
                }
                Section("Core Data") {
                    Button("Add a book") {
                        let book = Book(context: context)
                        (book.title, book.pages, book.added) = ("Book \(books.count + 1)", 100, .now)
                        try? context.save()
                    }
                    ForEach(books) { Text("\($0.title ?? "") (\($0.pages) pages)") }
                }
            }
            .navigationTitle("Showcase")
        }
    }
}

#Preview {
    ContentView().environment(Counter())
}
