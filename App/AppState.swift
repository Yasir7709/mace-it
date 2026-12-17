import SwiftUI
import UIKit

enum AppTab: String, CaseIterable, Identifiable {
    case imagine, chat, gallery
    var id: String { rawValue }
    var title: String {
        switch self {
        case .imagine: return "Imagine"
        case .chat: return "Chat"
        case .gallery: return "Gallery"
        }
    }
}

/// UI state shared by all screens.
@MainActor
final class AppState: ObservableObject {
    @Published var tab: AppTab = .imagine
    @Published var prompt: String = ""
    /// Prompt helper: the negative prompt for the NEXT picture only (then cleared).
    @Published var oneShotNegative: String?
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
    @Published var showQueue: Bool = false
    /// Prompt of the gallery image being edited (used for the automatic prompt).
    @Published var attachedSourcePrompt: String?
    /// A picture was just picked from Photos / Files / the camera: ask Edit, Extend or Animate.
    @Published var uploadChoicePending: Bool = false
    /// On-device description of the attached photo (for the automatic prompt).
    @Published var autoPromptDescription: String?
    /// Used to find the saved prompt of gallery images picked from Photos / Files.
    weak var gallery: GalleryStore?
    /// Image waiting for delete confirmation (from a long-press menu).
    @Published var pendingDelete: GalleryItem?
    /// The photo before Extend made the canvas bigger (to undo it). nil = not extended.
    @Published var extendOriginal: UIImage?
    /// Brush strokes of the current mask (so it can be edited again).
    @Published var maskStrokes: [MaskEditor.Stroke] = []

    @Published var viewerItem: GalleryItem?
    /// The viewer opened on a video (same viewer as pictures).
    @Published var viewerVideo: VideoItem?
    @Published var showSettings: Bool = false
    @Published var showModelsSheet: Bool = false
    /// Open the Models screen on its "Chat models" tab.
    @Published var modelsShowChat: Bool = false
    /// Chat tab: the history drawer (opened by the ☰ button).
    @Published var showChatDrawer: Bool = false
    @Published var showPhotoPicker: Bool = false
    @Published var showCamera: Bool = false
    @Published var showImageFileImporter: Bool = false

    @Published var toast: String?
    /// Optional button on the toast (e.g. "View" after an upscale).
    @Published var toastActionTitle: String?
    var toastAction: (() -> Void)?
    /// Bumped to ask the composer to focus its text field.
    @Published var focusRequest: Int = 0

    /// `data`: the original file (when known), to read the prompt saved inside it.
    func attach(_ image: UIImage, data: Data? = nil) {
        let normalized = image.normalizedForGeneration(maxSide: 2048)  // full resolution (the 448 px rule is only for the chat vision model)
        withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) {
            attachedImage = normalized
            attachedSourcePrompt = nil
            maskImage = nil
            attachmentID = UUID()
            maskStrokes = []
            extendOriginal = nil
            mode = .edit
            uploadChoicePending = false
            tab = .imagine
        }
        autoPromptDescription = nil
        let id = attachmentID
        // Candidates for matching against the gallery (same picture saved by this app).
        let candidates: [(url: URL, ratio: Double, prompt: String)] = (gallery?.items ?? []).map {
            ($0.imageURL, Double($0.metadata.width) / Double(max(1, $0.metadata.height)), $0.metadata.prompt)
        }
        Task { [weak self] in
            // 1) The prompt saved inside the file, 2) the same picture in the gallery.
            var found: String? = data.flatMap { ImageProvenance.embeddedPrompt(in: $0) }
            if found == nil, let cg = normalized.cgImage, !candidates.isEmpty {
                found = await Task.detached(priority: .utility) {
                    ImageProvenance.matchingPrompt(for: cg, candidates: candidates)
                }.value
            }
            guard let self = self, self.attachmentID == id else { return }
            if let p = found, self.attachedSourcePrompt == nil {
                self.attachedSourcePrompt = p
                return
            }
            if self.attachedSourcePrompt != nil { return }
            // 3) Outside photos only: describe what's in it.
            let description = await AutoPrompt.describe(normalized)
            guard self.attachmentID == id else { return }
            self.autoPromptDescription = description
        }
    }

    /// The prompt used when the box is empty while editing a photo.
    var autoPromptText: String {
        AutoPrompt.visible(sourcePrompt: attachedSourcePrompt, description: autoPromptDescription)
    }

    func removeAttachment() {
        withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) {
            attachedImage = nil
            mode = .generate
            uploadChoicePending = false
            maskImage = nil
            maskStrokes = []
            extendOriginal = nil
        }
    }

    func showToast(_ text: String) {
        toastActionTitle = nil
        toastAction = nil
        withAnimation(.spring()) { toast = text }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) { [weak self] in
            guard let self = self else { return }
            if self.toast == text {
                withAnimation(.easeOut) { self.toast = nil }
            }
        }
    }
}

extension AppState {
    /// A toast with a button ("Upscaled 4x · Saved   View"); stays a little longer.
    func showToast(_ text: String, actionTitle: String, action: @escaping () -> Void) {
        toastActionTitle = actionTitle
        toastAction = action
        withAnimation(.spring()) { toast = text }
        DispatchQueue.main.asyncAfter(deadline: .now() + 4.0) { [weak self] in
            guard let self = self else { return }
            if self.toast == text {
                withAnimation(.easeOut) { self.toast = nil }
                self.toastActionTitle = nil
                self.toastAction = nil
            }
        }
    }

    func runToastAction() {
        let action = toastAction
        withAnimation(.easeOut) { toast = nil }
        toastActionTitle = nil
        toastAction = nil
        action?()
    }
}
