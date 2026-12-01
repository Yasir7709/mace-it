import SwiftUI
import UIKit

@main
struct MaceItAIApp: App {
    @StateObject private var appState = AppState()
    @StateObject private var settingsStore = SettingsStore()
    @StateObject private var modelStore = ModelStore()
    @StateObject private var galleryStore = GalleryStore()
    @StateObject private var recentPhotos = RecentPhotosStore()
    @StateObject private var generator = GenerationController()

    var body: some Scene {
        WindowGroup {
            RootView()
                .withAppStores(app: appState, settings: settingsStore, models: modelStore,
                               gallery: galleryStore, photos: recentPhotos, generator: generator)
                .preferredColorScheme(.dark)
                .tint(Theme.accent) // no default iOS blue anywhere
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
                    // Free memory if iOS asks (works with or without the increased-memory entitlement).
                    generator.unloadModel()
                    if !ChatController.shared.isReplying { ChatEngine.shared.unload() }
                    ThumbnailCache.shared.clear()
                }
        }
    }
}

extension View {
    /// Passes every shared store down (also used for sheets and full-screen covers).
    func withAppStores(app: AppState, settings: SettingsStore, models: ModelStore,
                       gallery: GalleryStore, photos: RecentPhotosStore,
                       generator: GenerationController) -> some View {
        self
            .environmentObject(app)
            .environmentObject(settings)
            .environmentObject(models)
            .environmentObject(gallery)
            .environmentObject(photos)
            .environmentObject(generator)
            .environmentObject(CharacterStore.shared)
            .environmentObject(ChatModelStore.shared)
            .environmentObject(ChatEngine.shared)
            .environmentObject(ChatController.shared)
            // Themed popups (PopupCenter) appear on top of this screen / sheet.
            .themedPopupHost()
    }
}
