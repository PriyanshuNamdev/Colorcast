import SwiftUI

@main
struct ColorcastApp: App {
    @State private var model = GlowModel()

    var body: some Scene {
        MenuBarExtra {
            MenuView(model: model)
        } label: {
            Image(systemName: model.isOn ? "lightbulb.led.fill" : "lightbulb.led")
        }
        .menuBarExtraStyle(.window)
    }
}
