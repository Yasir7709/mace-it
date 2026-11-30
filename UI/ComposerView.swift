import SwiftUI
import UIKit

/// Floating bottom composer.
/// Quick chips (model + aspect ratios) float above one large frosted rounded box:
/// text field on top, then a row with +, the mode pill and Send/Settings/Stop.
struct ComposerView: View {
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var models: ModelStore
    @EnvironmentObject private var gallery: GalleryStore
    @EnvironmentObject private var generator: GenerationController

    @FocusState private var focused: Bool
    @State private var confirmStopAll = false

    private var hasText: Bool {
        !app.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var needsPhoto: Bool {
        app.mode == .edit && app.attachedImage == nil
    }

    /// Editing a photo with an empty box: an automatic prompt is used.
    private var usesAutoPrompt: Bool {
        app.mode == .edit && app.attachedImage != nil && !hasText
    }

    var body: some View {
        VStack(spacing: 10) {
            SpeedSuggestionBar()
            QueueChip()
            QuickChips()

            HStack(alignment: .bottom, spacing: 10) {
                latestThumb
                composerBox
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 14)
        .padding(.bottom, 6)
        .background(
            LinearGradient(colors: [Color.black.opacity(0), Color.black.opacity(0.8), Color.black],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
                .allowsHitTesting(false)
        )
        .animation(appSpring, value: app.attachedImage != nil)
        .animation(appSpring, value: hasText)
        .animation(appSpring, value: generator.isGenerating)
        .animation(appSpring, value: app.mode)
        .onChange(of: app.focusRequest) { _, _ in
            focused = true
        }
        .onChange(of: app.attachmentID) { _, _ in
            // New photo: start from the Edit Picture default strength (65 %).
            settingsStore.settings.strength = GenerationSettings.editStrengthDefault
        }
    }

    // MARK: Pieces

    private var latestThumb: some View {
        Button {
            focused = false
            withAnimation(appSpring) { app.tab = .gallery }
        } label: {
            ZStack {
                if let latest = gallery.items.first {
                    ThumbnailView(url: latest.imageURL, maxPixel: 160)
                } else {
                    Circle().fill(.ultraThinMaterial)
                    Image(systemName: "photo.stack")
                        .font(.system(size: 18, weight: .light))
                        .foregroundStyle(Color.white.opacity(0.85))
                }
            }
            .frame(width: 50, height: 50)
            .clipShape(Circle())
            .overlay(Circle().stroke(Color.white.opacity(0.14), lineWidth: 1))
            .shadow(color: .black.opacity(0.3), radius: 14, y: 6)
        }
        .buttonStyle(PressableStyle())
        .padding(.bottom, 4)
        .accessibilityLabel("Open Gallery")
    }

    private var composerBox: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let image = app.attachedImage {
                AttachmentRow(image: image)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            TextField(needsPhoto ? "Attach a photo to edit…" : "Type to imagine…",
                      text: $app.prompt, axis: .vertical)
                .lineLimit(1...5)
                .font(.system(size: 17))
                .foregroundStyle(.white)
                .tint(Theme.accent)
                .focused($focused)
                .submitLabel(.send)
                .padding(.horizontal, 6)
                .padding(.top, 4)
                .onChange(of: app.prompt) { oldValue, newValue in
                    guard newValue.contains("\n") else { return }
                    // Never start generating here: only the Send button does that. A typed
                    // Return closes the keyboard; pasted line breaks become spaces.
                    let typedReturn = newValue.count == oldValue.count + 1
                        && newValue.hasSuffix("\n") && String(newValue.dropLast()) == oldValue
                    let cleaned = newValue.replacingOccurrences(of: "\r", with: "")
                        .split(separator: "\n", omittingEmptySubsequences: true)
                        .map { $0.trimmingCharacters(in: .whitespaces) }
                        .joined(separator: " ")
                    app.prompt = cleaned
                    if typedReturn { focused = false }
                }

            if usesAutoPrompt {
                // Tap to put the automatic prompt in the box and change it.
                Button {
                    Haptics.light()
                    app.prompt = app.autoPromptText
                    focused = true
                } label: {
                    Text("Auto prompt: " + app.autoPromptText)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.textTertiary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 6)
                .accessibilityHint("Tap to edit the automatic prompt")
                .transition(.opacity)
            }

            HStack(spacing: 8) {
                AttachMenu {
                    Image(systemName: "plus")
                        .font(.system(size: 19, weight: .light))
                        .foregroundStyle(needsPhoto ? Color.black : Color.white)
                        .frame(width: 42, height: 42)
                        .background(Circle().fill(needsPhoto ? Color.white : Color.white.opacity(0.1)))
                        .contentShape(Circle())
                }
                .accessibilityLabel("Attach a photo")

                modeMenu

                Spacer(minLength: 0)

                if models.activeEngine == .coreML, !app.prompt.isEmpty,
                   let n = TokenCounter.shared.count(app.prompt) {
                    // Core ML text encoders stop at 77 tokens: show how many are used.
                    Text("\(n)/77")
                        .font(.system(size: 12, weight: .semibold).monospacedDigit())
                        .foregroundStyle(n > 77 ? Color.orange : Theme.textTertiary)
                        .accessibilityLabel(n > 77 ? "\(n) of 77 tokens, the end will be cut" : "\(n) of 77 tokens")
                }

                rightButton
            }
        }
        .padding(12)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 30, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 30, style: .continuous)
                .stroke(Color.white.opacity(0.12), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.35), radius: 24, y: 10)
    }

    private var modeMenu: some View {
        Menu {
            ForEach(GenerationMode.allCases) { mode in
                Button {
                    Haptics.light()
                    withAnimation(appSpring) { app.mode = mode }
                    if mode == .edit && app.attachedImage == nil {
                        app.showToast("Tap + to attach the photo to edit")
                    }
                } label: {
                    Label(mode.displayName, systemImage: app.mode == mode ? "checkmark" : mode.symbol)
                }
                .disabled(mode == .edit && !models.activeCanEdit)
            }
            if !models.activeCanEdit {
                Section {
                    Text("Edit Picture needs a model with VAEEncoder.mlmodelc. This model doesn't have one.")
                }
            }
        } label: {
            PillLabel(text: app.mode.displayName, systemImage: app.mode.symbol,
                      highlighted: app.mode == .edit, showsChevron: true)
        }
        .accessibilityLabel("Mode")
    }

    @ViewBuilder
    private var rightButton: some View {
        if generator.isGenerating {
            // While an image is being made: Send adds to the queue, Stop stops this one.
            HStack(spacing: 8) {
                if hasText || usesAutoPrompt {
                    CircleIconButton(systemName: "arrow.up", size: 42, filled: true) {
                        send()
                    }
                    .opacity(needsPhoto ? 0.4 : 1)
                    .accessibilityLabel("Add to queue")
                    .transition(.scale.combined(with: .opacity))
                }
                CircleIconLabel(systemName: "stop.fill", size: 42, filled: false)
                    .contentShape(Circle())
                    .onTapGesture {
                        Haptics.light()
                        generator.stop()
                    }
                    .onLongPressGesture(minimumDuration: 0.5) {
                        Haptics.light()
                        confirmStopAll = true
                    }
                    .accessibilityLabel("Stop")
                    .accessibilityHint("Long-press to stop all")
                    .confirmationDialog("Stop all?", isPresented: $confirmStopAll, titleVisibility: .visible) {
                        Button("Stop all (\(generator.queue.count + 1))", role: .destructive) { generator.stopAll() }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("Stops the current image and removes everything waiting in the queue.")
                    }
            }
            .transition(.scale.combined(with: .opacity))
        } else if hasText || usesAutoPrompt {
            CircleIconButton(systemName: "arrow.up", size: 42, filled: true) {
                send()
            }
            .opacity(needsPhoto ? 0.4 : 1)
            .accessibilityLabel("Send")
            .transition(.scale.combined(with: .opacity))
        } else {
            CircleIconButton(systemName: "slider.horizontal.3", size: 42) {
                focused = false
                app.showSettings = true
            }
            .accessibilityLabel("Generation settings")
            .transition(.scale.combined(with: .opacity))
        }
    }

    private func send() {
        Haptics.light()
        if needsPhoto {
            app.showToast("Attach a photo first, or switch to Generate")
            return
        }
        focused = false
        let auto = usesAutoPrompt
        let wasBusy = generator.isGenerating
        // Everything is copied now, so later changes don't affect this job.
        let added = generator.enqueue(prompt: auto ? app.autoPromptText : app.prompt,
                                      mode: app.mode,
                                      inputImage: app.mode == .edit ? app.attachedImage : nil,
                                      mask: app.maskImage,
                                      settings: settingsStore.settings,
                                      model: models.selectedModel,
                                      loras: models.enabledLoRAs,
                                      gallery: gallery,
                                      hiddenSuffix: auto ? AutoPrompt.continuation : nil,
                                      isExtend: app.extendOriginal != nil)
        if added && wasBusy {
            app.showToast("Queued · #\(generator.queue.count + 1)")
        }
    }
}

/// Frosted pills floating above the composer: the model menu, then every aspect
/// ratio as its own pill (selected = solid white with black text).
struct QuickChips: View {
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var models: ModelStore
    @EnvironmentObject private var generator: GenerationController

    private var selectedRatio: AspectRatio? {
        AspectRatio.matching(width: settingsStore.settings.width, height: settingsStore.settings.height)
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    modelMenu
                    modelStatus
                    loraChip
                    ImagesChipView()
                    AspectChipView()
                }
                .padding(.horizontal, 2)
                .padding(.vertical, 6) // room for the soft shadow
            }
            .scrollClipDisabled()
            .onAppear {
                // Keep the selected ratio (the white pill) in view.
                if let ratio = selectedRatio {
                    proxy.scrollTo(ratio, anchor: .center)
                }
            }
        }
    }

    /// ONE aspect-ratio chip (shape icon + ratio); the menu lists each ratio with its
    /// pixel size. Core ML models show their fixed size with an explanation.
    private var aspectChip: some View {
        let s = settingsStore.settings
        let current = AspectRatio.matching(width: s.width, height: s.height)
        let label = current?.rawValue ?? "\(s.width)×\(s.height)"
        return Menu {
            if let locked = models.activeLockedSize {
                Section {
                    Label("\(locked.width)×\(locked.height)", systemImage: "lock")
                    Text("This Core ML model only supports \(locked.width)×\(locked.height). Use an MLX model for other shapes.")
                }
            } else {
                ForEach(AspectRatio.allCases) { ratio in
                    Button {
                        Haptics.light()
                        var updated = settingsStore.settings
                        updated.width = ratio.size.width
                        updated.height = ratio.size.height
                        settingsStore.settings = updated
                    } label: {
                        Label("\(ratio.rawValue)   \(ratio.size.width)×\(ratio.size.height)",
                              systemImage: current == ratio ? "checkmark" : (ratio.size.width == ratio.size.height ? "square" : (ratio.size.width > ratio.size.height ? "rectangle" : "rectangle.portrait")))
                    }
                }
            }
        } label: {
            if let locked = models.activeLockedSize {
                HStack(spacing: 5) {
                    AspectShapeIcon(width: CGFloat(locked.width), height: CGFloat(locked.height), maxSide: 12)
                    Text("\(locked.width)×\(locked.height)").font(.system(size: 14, weight: .medium))
                    Image(systemName: "lock").font(.system(size: 10))
                }
                .foregroundStyle(Theme.textPrimary)
                .padding(.horizontal, 12)
                .frame(height: 36)
                .background(Capsule().fill(.ultraThinMaterial))
                .overlay(Capsule().stroke(Theme.stroke, lineWidth: 1))
            } else {
                HStack(spacing: 5) {
                    AspectShapeIcon(width: CGFloat(s.width), height: CGFloat(s.height), maxSide: 12)
                    Text(label).font(.system(size: 14, weight: .medium))
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .regular)).opacity(0.7)
                }
                .foregroundStyle(Theme.textPrimary)
                .padding(.horizontal, 12)
                .frame(height: 36)
                .background(Capsule().fill(.ultraThinMaterial))
                .overlay(Capsule().stroke(Theme.stroke, lineWidth: 1))
            }
        }
        .accessibilityLabel("Aspect ratio \(label)")
    }

    /// "Images · 2": how many images one Send makes (1–4).
    private var imagesChip: some View {
        let s = settingsStore.settings
        let maxTogether = GenerationController.maxParallel(kind: models.activeEngine, width: s.width, height: s.height)
        return Menu {
            ForEach(1...4, id: \.self) { n in
                let locked = s.parallelBatch && n > maxTogether
                Button {
                    Haptics.light()
                    settingsStore.settings.batchSize = n
                } label: {
                    if s.batchSize == n {
                        Label("\(n) image\(n == 1 ? "" : "s")", systemImage: "checkmark")
                    } else {
                        Text("\(n) image\(n == 1 ? "" : "s")")
                    }
                }
                .disabled(locked)
            }
            Section {
                if s.parallelBatch && maxTogether < 4 {
                    Text("Not enough memory for \(maxTogether + 1) at once with this model and size.")
                }
                Text(s.parallelBatch ? "Made at the same time (Settings)." : "Made one by one; each appears when it's done.")
            }
        } label: {
            PillLabel(text: "Images · \(s.batchSize)", systemImage: "square.grid.2x2",
                      highlighted: s.batchSize > 1)
        }
        .accessibilityLabel("Number of images: \(s.batchSize)")
    }

    /// "LoRA · 2" when LoRAs are on; opens the quick LoRA sheet.
    private var loraChip: some View {
        let active = models.enabledLoRAs.count
        let usable = models.activeEngine == .mlx
        return Button {
            Haptics.light()
            app.showLoRASheet = true
        } label: {
            PillLabel(text: active > 0 ? "LoRA · \(active)" : "LoRA",
                      systemImage: "slider.horizontal.below.square.filled.and.square",
                      highlighted: active > 0 && usable)
                .opacity(usable || active > 0 ? 1 : 0.6)
                .overlay(alignment: .topTrailing) {
                    // Warning dot: a LoRA is on but can't be used with this model.
                    if !models.enabledIncompatibleLoRAs.isEmpty {
                        Circle()
                            .fill(Color(red: 1, green: 0.75, blue: 0.2))
                            .frame(width: 10, height: 10)
                            .overlay(Circle().stroke(Color.black, lineWidth: 1.5))
                            .offset(x: 2, y: -2)
                    }
                }
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(active > 0 ? "\(active) LoRAs active" : "LoRAs")
    }

    /// "Loading model…" while the selected Core ML model loads in the background.
    @ViewBuilder
    private var modelStatus: some View {
        switch generator.modelState {
        case .loading:
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.small)
                    .tint(Theme.accent)
                Text("Loading model…")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.white.opacity(0.75))
            }
            .fixedSize()
        case .failed:
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 13, weight: .light))
                .foregroundStyle(Color.yellow)
                .accessibilityLabel("The model couldn't load")
        case .ready, .idle:
            EmptyView()
        }
    }

    private var modelMenu: some View {
        Menu {
            if models.models.isEmpty {
                Text("No models imported yet")
            }
            Button {
                models.selectPreview()
                settingsStore.ensureSamplerSupported(by: .preview)
            } label: {
                if models.selectedModelID == nil {
                    Label("Preview (test images, no model)", systemImage: "checkmark")
                } else {
                    Text("Preview (test images, no model)")
                }
            }
            ForEach(models.models) { model in
                Button {
                    Haptics.light()
                    models.select(model)
                    settingsStore.ensureSamplerSupported(by: model.engine)
                } label: {
                    // Second line: how many of my LoRAs work with this model.
                    if models.selectedModelID == model.id {
                        Label {
                            Text(model.displayName)
                            if let summary = models.loraSummary(for: model) { Text(summary) }
                        } icon: {
                            Image(systemName: "checkmark")
                        }
                    } else {
                        Text(model.displayName)
                        if let summary = models.loraSummary(for: model) { Text(summary) }
                    }
                }
            }
            Divider()
            Button {
                app.showModelsSheet = true
            } label: {
                Label("Models & LoRAs…", systemImage: "square.stack.3d.up")
            }
        } label: {
            PillLabel(text: models.activeModelName, systemImage: "cube", showsChevron: true, maxCharacters: 14)
        }
        .accessibilityLabel("Model")
    }

    /// Core ML models make one size only: show it as a selected pill plus a short note.
    private func lockedSizePill(width: Int, height: Int) -> some View {
        HStack(spacing: 10) {
            lockedSizeMenu(width: width, height: height)
            Text("This model only supports \(width)×\(height)")
                .font(.system(size: 12))
                .foregroundStyle(Color.white.opacity(0.65))
                .fixedSize()
        }
    }

    private func lockedSizeMenu(width: Int, height: Int) -> some View {
        Menu {
            Text("This model only supports \(width)×\(height)")
            Text("Core ML models are built for one image size. Use an MLX model or Preview for other aspect ratios.")
        } label: {
            HStack(spacing: 6) {
                AspectShapeIcon(width: CGFloat(width), height: CGFloat(height))
                Text("\(width)×\(height)")
                    .font(.system(size: 14, weight: .medium))
                Image(systemName: "lock")
                    .font(.system(size: 11, weight: .regular))
            }
            .foregroundStyle(Color.black)
            .padding(.horizontal, 14)
            .frame(height: 38)
            .background(Capsule().fill(Color.white))
            .shadow(color: .black.opacity(0.3), radius: 12, y: 5)
            .contentShape(Capsule())
        }
        .accessibilityLabel("Image size locked to \(width) by \(height)")
    }

    private func aspectPill(_ ratio: AspectRatio) -> some View {
        let s = settingsStore.settings
        let selected = s.width == ratio.size.width && s.height == ratio.size.height
        return Button {
            withAnimation(appSpring) {
                // Set both at once so the size is never half-updated.
                var updated = settingsStore.settings
                updated.width = ratio.size.width
                updated.height = ratio.size.height
                settingsStore.settings = updated
            }
        } label: {
            HStack(spacing: 6) {
                AspectShapeIcon(width: CGFloat(ratio.size.width), height: CGFloat(ratio.size.height))
                Text(ratio.rawValue)
                    .font(.system(size: 14, weight: .medium))
            }
            .foregroundStyle(selected ? Color.black : Color.white)
            .padding(.horizontal, 14)
            .frame(height: 38)
            .background {
                if selected {
                    Capsule().fill(Color.white)
                } else {
                    Capsule().fill(.ultraThinMaterial)
                }
            }
            .overlay(Capsule().stroke(Color.white.opacity(selected ? 0 : 0.12), lineWidth: 1))
            .shadow(color: .black.opacity(0.3), radius: 12, y: 5)
            .contentShape(Capsule())
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel("Aspect ratio \(ratio.rawValue)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Small outlined rectangle with the aspect ratio's real proportions.
struct AspectShapeIcon: View {
    let width: CGFloat
    let height: CGFloat
    var maxSide: CGFloat = 14

    var body: some View {
        let scale = maxSide / max(width, height)
        RoundedRectangle(cornerRadius: 2.5, style: .continuous)
            .stroke(lineWidth: 1.4)
            .frame(width: max(6, width * scale), height: max(6, height * scale))
            .frame(width: maxSide, height: maxSide)
    }
}

/// Attached photo thumbnail with ✕ and the Strength slider (inside the composer box).
struct AttachmentRow: View {
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var models: ModelStore
    let image: UIImage

    private var canPaint: Bool { models.activeEngine == .mlx }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                ZStack(alignment: .topTrailing) {
                    ZStack {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                        if let mask = app.maskImage {
                            // Show the painted area in red on the thumbnail.
                            Color.red.opacity(0.55)
                                .mask(Image(uiImage: mask).resizable().scaledToFill().luminanceToAlpha())
                        }
                    }
                    .frame(width: 58, height: 58)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    Button {
                        app.removeAttachment()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.black)
                            .frame(width: 22, height: 22)
                            .background(Circle().fill(Color.white))
                            .frame(width: 34, height: 34) // bigger touch target
                            .contentShape(Rectangle())
                    }
                    .offset(x: 12, y: -12)
                    .accessibilityLabel("Remove photo")
                }

                if app.extendOriginal != nil {
                    // Extend ignores Strength: the new area is always made from fresh noise.
                    VStack(alignment: .leading, spacing: 2) {
                        Label("New area is always fully generated", systemImage: "sparkles")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.white)
                        Text("Strength only affects Repaint. Extend uses at least \(settingsStore.settings.sampler.isFastSampler ? settingsStore.settings.steps : max(25, settingsStore.settings.steps)) steps.")
                            .font(.system(size: 10))
                            .foregroundStyle(Color.white.opacity(0.7))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(app.maskImage == nil ? "Strength" : "Strength (painted area)")
                                .font(.system(size: 13, weight: .medium))
                            Spacer()
                            Text("\(Int((settingsStore.settings.strength * 100).rounded()))%")
                                .font(.system(size: 13, weight: .medium).monospacedDigit())
                        }
                        .foregroundStyle(.white)
                        Slider(value: $settingsStore.settings.strength, in: 0...1, step: 0.01)
                            .tint(Theme.accent)
                        Text("Will run \(GenerationSettings.stepsRun(steps: settingsStore.settings.steps, strength: settingsStore.settings.strength)) of \(settingsStore.settings.steps) steps · 100% ignores the photo")
                            .font(.system(size: 10).monospacedDigit())
                            .foregroundStyle(Color.white.opacity(0.7))
                }
                }
            }

            HStack(spacing: 6) {
                Button {
                    app.showMaskEditor = true
                } label: {
                    Label(app.maskImage == nil ? "Paint area" : (app.extendOriginal != nil ? "Repaint" : "Edit area"),
                          systemImage: "paintbrush.pointed")
                        .font(.system(size: 13, weight: .medium))
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 11)
                        .frame(height: 34)
                        .background(Capsule().fill(Color.white.opacity(canPaint ? 0.14 : 0.06)))
                        .foregroundStyle(Color.white.opacity(canPaint ? 1 : 0.4))
                }
                .buttonStyle(PressableStyle())
                .disabled(!canPaint || app.extendOriginal != nil)
                Button {
                    app.showExtendEditor = true
                } label: {
                    Label("Extend", systemImage: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 13, weight: .medium))
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 11)
                        .frame(height: 34)
                        .background(Capsule().fill(Color.white.opacity(canPaint ? 0.14 : 0.06)))
                        .foregroundStyle(Color.white.opacity(canPaint ? 1 : 0.4))
                }
                .buttonStyle(PressableStyle())
                .disabled(!canPaint || app.extendOriginal != nil)
                if app.maskImage != nil {
                    Button {
                        // Removing an extension also brings back the original photo.
                        if let original = app.extendOriginal { app.attachedImage = original }
                        app.extendOriginal = nil
                        app.maskImage = nil
                        app.maskStrokes = []
                    } label: {
                        Text(app.extendOriginal != nil ? "Undo extend" : "Remove area")
                            .font(.system(size: 12))
                            .lineLimit(1)
                            .fixedSize()
                            .foregroundStyle(Theme.textSecondary)
                            .frame(height: 34)
                    }
                    .buttonStyle(.plain)
                }
                Spacer(minLength: 0)
            }
            Text(!canPaint
                 ? "Describe the whole result you want, not the change. Paint area and Extend need an MLX model."
                 : (app.extendOriginal != nil
                    ? "Leave the box empty for an automatic prompt, or describe the full scene."
                    : "Describe the whole result you want, or leave it empty for an automatic prompt."))
                .font(.system(size: 10))
                .foregroundStyle(Color.white.opacity(0.55))
        }
        .padding(.horizontal, 4)
        .padding(.top, 4)
    }
}

/// "⚡ Lightning LoRA is on · Use fast settings" — one tap sets its steps, CFG and
/// sampler (the previous settings come back when the LoRA is turned off).
struct SpeedSuggestionBar: View {
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var models: ModelStore
    @State private var dismissed: Set<UUID> = []

    var body: some View {
        if models.activeEngine == .mlx, let lora = models.activeSpeedLoRA, let sp = lora.speed,
           !dismissed.contains(lora.id), !FastSettings.isUsing(lora),
           !FastSettings.looksFast(settingsStore.settings, for: sp) {
            HStack(spacing: 8) {
                Image(systemName: "bolt.fill")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(Color(red: 1.0, green: 0.82, blue: 0.3))
                VStack(alignment: .leading, spacing: 1) {
                    Text("\(sp.kind.label) LoRA is on")
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    Text(sp.summary)
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Button {
                    Haptics.light()
                    withAnimation(appSpring) { FastSettings.use(lora, settings: settingsStore, models: models) }
                    app.showToast("Fast settings on. Turn the LoRA off to undo.")
                } label: {
                    Text("Use fast settings")
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 12)
                        .frame(height: 30)
                        .background(Capsule().fill(Theme.accentGradient))
                        .foregroundStyle(.white)
                }
                .buttonStyle(PressableStyle())
                Button {
                    withAnimation(appSpring) { _ = dismissed.insert(lora.id) }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Theme.textSecondary)
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Hide suggestion")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Color.white.opacity(0.12), lineWidth: 1))
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}

/// "Queue · 3" while jobs are waiting; opens the queue list.
struct QueueChip: View {
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var generator: GenerationController

    var body: some View {
        if !generator.queue.isEmpty {
            HStack {
                Button {
                    Haptics.light()
                    app.showQueue = true
                } label: {
                    PillLabel(text: generator.queuePaused ? "Queue · \(generator.queue.count) · paused" : "Queue · \(generator.queue.count)",
                              systemImage: "list.number", highlighted: true, showsChevron: false)
                        .fixedSize()
                }
                .buttonStyle(PressableStyle())
                .accessibilityLabel("Queue, \(generator.queue.count) waiting")
                Spacer()
            }
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}

/// The waiting jobs: remove, move up / down, or clear all.
struct QueueSheet: View {
    @EnvironmentObject private var generator: GenerationController
    @Environment(\.dismiss) private var dismiss
    @State private var confirmClear = false

    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(title: "Queue") { dismiss() }
            if generator.queue.isEmpty {
                Text("Nothing is waiting. While an image is being made, tap Send to add more.")
                    .font(Theme.caption)
                    .foregroundStyle(Theme.textSecondary)
                    .multilineTextAlignment(.center)
                    .padding(30)
                Spacer()
            } else {
                List {
                    Section {
                        ForEach(Array(generator.queue.enumerated()), id: \.element.id) { index, job in
                            row(job, index: index)
                        }
                        .onDelete { offsets in
                            for i in offsets.sorted(by: >) where i < generator.queue.count {
                                generator.removeFromQueue(generator.queue[i].id)
                            }
                        }
                        .onMove { from, to in generator.moveQueue(from: from, to: to) }
                    } footer: {
                        Text("Jobs run one after another with the settings they had when you tapped Send. Up to \(GenerationController.maxQueue) can wait.")
                    }
                    Section {
                        Button(role: .destructive) { confirmClear = true } label: {
                            Label("Clear queue", systemImage: "trash")
                        }
                    }
                }
                .scrollContentBackground(.hidden)
            }
        }
        .confirmationDialog("Clear the queue?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Clear \(generator.queue.count)", role: .destructive) { generator.clearQueue() }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func row(_ job: QueuedGeneration, index: Int) -> some View {
        HStack(spacing: 10) {
            Text("#\(index + 2)")
                .font(.system(size: 12, weight: .bold).monospacedDigit())
                .foregroundStyle(Theme.textSecondary)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 3) {
                Text(job.prompt)
                    .font(.system(size: 14, weight: .medium))
                    .lineLimit(2)
                Text("\(job.modelName) · \(job.settings.batchSize) image\(job.settings.batchSize == 1 ? "" : "s") · \(job.size.0)×\(job.size.1)")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            VStack(spacing: 2) {
                Button { generator.moveInQueue(job.id, by: -1) } label: { Image(systemName: "chevron.up") }
                    .disabled(index == 0)
                Button { generator.moveInQueue(job.id, by: 1) } label: { Image(systemName: "chevron.down") }
                    .disabled(index == generator.queue.count - 1)
            }
            .buttonStyle(.borderless)
            .font(.system(size: 13, weight: .semibold))
            Button { generator.removeFromQueue(job.id) } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 20))
                    .foregroundStyle(Theme.textTertiary)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Remove from queue")
        }
        .padding(.vertical, 2)
    }
}
