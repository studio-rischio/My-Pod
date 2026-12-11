import SwiftUI

@main
struct MyPodBetaApp: App {
    @State private var colorScheme: ColorScheme?

    var body: some Scene {
        Window("My Pod Beta", id: "beta") {
            BetaContentView()
                .preferredColorScheme(colorScheme)
        }
        .defaultSize(width: 880, height: 520)
        .commands {
            CommandMenu("Appearance") {
                Button("System Appearance") { colorScheme = nil }
                Button("Light") { colorScheme = .light }
                Button("Dark") { colorScheme = .dark }
            }
        }
    }
}
