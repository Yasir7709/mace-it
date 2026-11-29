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
    /// Painted area for Edit Picture (white = change), same pixel size as attachedImage.
    @Published var maskImage: UIImage?
    /// Changes every time a new photo is attached (resets strength and mask).
    @Published var attachmentID = UUID()
    @Published var showMaskEditor: Bool = false
    @Published var showLoRASheet: Bool = false
    @Published var showExtendEditor: Bool = false
    /// Prompt of the gallery image being edited (used for the automatic prompt).
    @Published var attachedSourcePrompt: String?
    /// What Apple Vision sees in the attached photo (for the automatic prompt).
    @Published var autoPromptLabels: [String] = []
    /// Image waiting for delete confirmation (from a long-press menu).
    @Published var pendingDelete: GalleryItem?
    /// The photo before Extend made the canvas bigger (to undo it). nil = not extended.
    @Published var extendOriginal: UIImage?
    /// Brush strokes of the current mask (so it can be edited again).
    @Published var maskStrokes: [MaskEditor.Stroke] = []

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
            attachedSourcePrompt = nil
            maskImage = nil
            attachmentID = UUID()
            maskStrokes = []
            extendOriginal = nil
            mode = .edit
            tab = .imagine
        }
        autoPromptLabels = []
        let id = attachmentID
        Task { [weak self] in
            let labels = await AutoPrompt.labels(for: normalized)
            guard let self = self, self.attachmentID == id else { return }
            self.autoPromptLabels = labels
        }
    }

    /// The prompt used when the box is empty while editing a photo.
    var autoPromptText: String {
        AutoPrompt.visible(sourcePrompt: attachedSourcePrompt, labels: autoPromptLabels)
    }

    func removeAttachment() {
        withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) {
            attachedImage = nil
            mode = .generate
            maskImage = nil
            maskStrokes = []
            extendOriginal = nil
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
