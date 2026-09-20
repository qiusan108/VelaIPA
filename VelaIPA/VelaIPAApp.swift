import SwiftUI

@main
struct VelaIPAApp: App {
    @StateObject private var model = AppModel()
    var body: some Scene {
        WindowGroup { MainView(model: model).tint(.indigo) }
    }
}

