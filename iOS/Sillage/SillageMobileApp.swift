import SwiftUI
import SillageCore

@main
struct SillageMobileApp: App {
    @StateObject private var model = MobileModel()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            TodayView()
                .environmentObject(model)
                .tint(Theme.accent)
                .preferredColorScheme(.light)
                .onChange(of: phase) { if $0 == .active { model.didBecomeActive() } }
                // Ouvrir le lien du QR code avec l'appareil photo propose d'ouvrir Sillage et de relier directement.
                .onOpenURL { url in model.requestPairing(url.absoluteString) }
        }
    }
}
