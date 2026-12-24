import SwiftUI

@main
struct XphoneApp: App {
    @StateObject private var model = BuildModel()
    var body: some Scene {
        WindowGroup { ContentView().environmentObject(model) }
    }
}
