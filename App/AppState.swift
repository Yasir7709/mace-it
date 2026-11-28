import SwiftUI
import UIKit

enum AppTab: String, CaseIterable, Identifiable {
    case imagine, models, gallery
    var id: String { rawValue }
    var title: String {
        switch self {
        case .imagine: return "Imagine"
        case .models: return "Models"
        case .gallery: return "Gallery"
        }
    }
}

/// UI state shared by all screens.
@MainActor
final class AppState: ObservableObject {
    @Published var tab: AppTab = .imagine
    @Published var prompt: String = ""
    @Published var mode: GenerationMode = .generate
    /// Photo used as the img2img input (already upright and ≤ 1024 px).
    @Published var attachedImage: UIImage?

    @Published var viewerItem: GalleryItem?
    @Published var showSettings: Bool = false
    @Published var showModelsSheet: Bool = false
    @Published var showPhotoPicker: Bool = false
    @Published var showCamera: Bool = false
    @Published var showImageFileImporter: Bool = false

    @Published var toast: String?
    /// Bumped to ask the composer to focus its text field.
    @Published var focusRequest: Int = 0

    func attach(_ image: UIImage) {
        let normalized = image.normalizedForGeneration(maxSide: 1024)
        withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) {
            attachedImage = normalized
            mode = .edit
            tab = .imagine
        }
    }

    func removeAttachment() {
        withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) {
            attachedImage = nil
            mode = .generate
        }
    }

    func showToast(_ text: String) {
        withAnimation(.spring()) { toast = text }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) { [weak self] in
            guard let self = self else { return }
            if self.toast == text {
                withAnimation(.easeOut) { self.toast = nil }
            }
        }
    }
}
