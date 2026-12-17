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
    @ObservedObject private var chat: ChatController = ChatController.shared
    @State private var helperSheet: HelperSheetItem?
    /// Settings › Generation › Auto-improve my prompts.
    @AppStorage("helper.autoImprove") private var autoImprove = false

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
// Split into small pieces so older compilers (Xcode 16.4) type-check it quickly.
private var composerBox: some View {
    VStack(alignment: .leading, spacing: 12) {
        if app.uploadChoicePending && app.attachedImage != nil {
            UploadChoiceRow()
                .transition(.move(edge: .bottom).combined(with: .opacity))
        }
        if let image = app.attachedImage {
            AttachmentRow(image: image)
                .transition(.move(edge: .bottom).combined(with: .opacity))
        }
        HStack(alignment: .top, spacing: 6) {
            promptField
            if focused {
                // Hides the keyboard (same style as the other composer buttons).
                CircleIconButton(systemName: "chevron.down", size: 36) { focused = false }
                    .accessibilityLabel("Hide keyboard")
                    .transition(.scale.combined(with: .opacity))
            }
            PromptWandButton(text: $app.prompt, family: PromptRewriter.family(models: models))
        }
        if chat.helperBusy {
            PromptHelperBusyLine()
        }
        if usesAutoPrompt {
            autoPromptButton
        }
        bottomRow
    }
    .padding(12)
    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 30, style: .continuous))
    .overlay(
        RoundedRectangle(cornerRadius: 30, style: .continuous)
            .stroke(Color.white.opacity(0.12), lineWidth: 1)
    )
    .shadow(color: .black.opacity(0.35), radius: 24, y: 10)
    .modifier(FieldShimmer(active: chat.helperBusy))
    .sheet(item: $helperSheet) { (item: HelperSheetItem) in
        PromptHelperSheet(item: item, onUse: { (r: HelperResult) in
            PromptHelperApply.use(positive: r.positive, negative: r.negative, sizeID: r.sizeID,
                                  app: app, settings: settingsStore, models: models)
        }, onRetry: { (c: HelperStyle) in runHelper(c) }, onRestyle: { (c: HelperStyle, done: @escaping (HelperResult?) -> Void) in
            chat.improvePrompt(text: item.result.original, photo: app.attachedImage, choice: c) { (r: Result<HelperResult, Error>) in
                switch r {
                case .success(let v): DispatchQueue.main.async { done(v) }
                case .failure(let e): app.showToast(e.localizedDescription); DispatchQueue.main.async { done(nil) }
                }
            }
        })
        .environmentObject(settingsStore)
        .environmentObject(models)
        .themedSheetStyle(detents: [.medium, .large])
    }
}

/// Prompt helper: the typed text and/or the attached photo → a clean English prompt.
private func runHelper(_ choice: HelperStyle) {
    let text = app.prompt
    let photo: UIImage? = app.attachedImage
    guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || photo != nil else {
        app.showToast("Type an idea or attach a photo first")
        return
    }
    focused = false
    chat.improvePrompt(text: text, photo: photo, choice: choice) { (result: Result<HelperResult, Error>) in
        switch result {
        case .success(let r): helperSheet = HelperSheetItem(result: r, choice: choice)
        case .failure(let e): app.showToast(e.localizedDescription)
        }
    }
}

private var promptPlaceholder: String {
    needsPhoto ? "Attach a photo to edit…" : "Type to imagine…"
}

private var promptField: some View {
    TextField(promptPlaceholder, text: $app.prompt, axis: .vertical)
        .lineLimit(1...5)
        .font(.system(size: 17))
        .foregroundStyle(.white)
        .tint(Theme.accent)
        .focused($focused)
        .submitLabel(.send)
        .padding(.horizontal, 6)
        .padding(.top, 4)
        .onChange(of: app.prompt) { (oldValue: String, newValue: String) in
            promptChanged(from: oldValue, to: newValue)
            // Typing: get the Prompt helper model ready in the background.
            if oldValue.isEmpty && !newValue.isEmpty { chat.preloadPromptHelper() }
        }
}

/// Never start generating here: only the Send button does that. A typed Return
/// closes the keyboard; pasted line breaks become spaces.
private func promptChanged(from oldValue: String, to newValue: String) {
    guard newValue.contains("\n") else { return }
    let typedReturn: Bool = newValue.count == oldValue.count + 1
        && newValue.hasSuffix("\n") && String(newValue.dropLast()) == oldValue
    let lines: [String] = newValue.replacingOccurrences(of: "\r", with: "")
        .split(separator: "\n", omittingEmptySubsequences: true)
        .map { (line: Substring) -> String in line.trimmingCharacters(in: .whitespaces) }
    app.prompt = lines.joined(separator: " ")
    if typedReturn { focused = false }
}

/// Tap to put the automatic prompt in the box and change it.
private var autoPromptButton: some View {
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

private var bottomRow: some View {
    HStack(spacing: 8) {
        attachButton
        modeMenu
        Spacer(minLength: 0)
        tokenCounter
        rightButton
    }
}

private var attachButton: some View {
    AttachMenu {
        Image(systemName: "plus")
            .font(.system(size: 19, weight: .light))
            .foregroundStyle(needsPhoto ? Color.black : Color.white)
            .frame(width: 42, height: 42)
            .background(Circle().fill(needsPhoto ? Color.white : Color.white.opacity(0.1)))
            .contentShape(Circle())
    }
    .accessibilityLabel("Attach a photo")
}

/// Core ML text encoders stop at 77 tokens: show how many are used.
@ViewBuilder
private var tokenCounter: some View {
    if models.activeEngine == .coreML, !app.prompt.isEmpty,
       let n = TokenCounter.shared.count(app.prompt) {
        let over: Bool = n > 77
        Text("\(n)/77")
            .font(.system(size: 12, weight: .semibold).monospacedDigit())
            .foregroundStyle(over ? Color.orange : Theme.textTertiary)
            .accessibilityLabel(over ? "\(n) of 77 tokens, the end will be cut" : "\(n) of 77 tokens")
    }
}

    private var modeItems: [ThemedMenuItem] {
        var items: [ThemedMenuItem] = GenerationMode.allCases.map { (mode: GenerationMode) -> ThemedMenuItem in
            ThemedMenuItem(title: mode.displayName, systemImage: mode.symbol, selected: app.mode == mode,
                           disabled: mode == .edit && !models.activeCanEdit, action: {
                withAnimation(appSpring) { app.mode = mode }
                if mode == .edit && app.attachedImage == nil {
                    app.showToast("Tap + to attach the photo to edit")
                }
            })
        }
        if !models.activeCanEdit {
            items.append(ThemedMenuItem(title: "Edit Picture needs a model with VAEEncoder", systemImage: "info.circle",
                                        disabled: true))
        }
        return items
    }

    private var modeMenu: some View {
        ThemedMenu(items: modeItems, title: "Mode", width: 250, arrowEdge: .bottom) {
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
                    .overlay(alignment: .topTrailing) { RouteBadge() }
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
                        PopupCenter.shared.confirm("Stop all?",
                                                   message: "Stops the current image and removes everything waiting in the queue.",
                                                   confirmTitle: "Stop all (\(generator.queue.count + 1))") {
                            generator.stopAll()
                        }
                    }
                    .accessibilityLabel("Stop")
                    .accessibilityHint("Long-press to stop all")
            }
            .transition(.scale.combined(with: .opacity))
        } else if hasText || usesAutoPrompt {
            CircleIconButton(systemName: "arrow.up", size: 42, filled: true) {
                send()
            }
            .overlay(alignment: .topTrailing) { RouteBadge() }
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
        // "Auto-improve my prompts": the helper writes the prompt first, then it's made.
        if autoImprove && !auto && hasText && !chat.helperBusy {
            // The Prompt helper's rules (one positive prompt for the selected model); Info shows
            // "Your words" and "Prompt sent".
            let original = app.prompt
            let family: PromptRewriter.Family = PromptRewriter.family(models: models)
            Task { @MainActor in
                let rewritten: String? = await PromptRewriter.rewrite(original, family: family, character: false)
                enqueue(prompt: rewritten ?? original, negative: app.oneShotNegative, original: rewritten == nil ? nil : original, auto: false)
                app.oneShotNegative = nil
            }
            return
        }
        enqueue(prompt: auto ? app.autoPromptText : app.prompt, negative: app.oneShotNegative, original: nil, auto: auto)
        app.oneShotNegative = nil
    }

    /// Queues one picture (everything is copied now, so later changes don't affect it).
    private func enqueue(prompt: String, negative: String?, original: String?, auto: Bool) {
        let wasBusy = generator.isGenerating
        var settings = settingsStore.settings
        if let n = negative { settings.negativePrompt = n }
        // Everything is copied now, so later changes don't affect this job.
        let added = generator.enqueue(prompt: prompt,
                                      mode: app.mode,
                                      inputImage: app.mode == .edit ? app.attachedImage : nil,
                                      mask: app.maskImage,
                                      settings: settings,
                                      model: models.selectedModel,
                                      loras: models.enabledLoRAs,
                                      gallery: gallery,
                                      hiddenSuffix: auto ? AutoPrompt.continuation : nil,
                                      isExtend: app.extendOriginal != nil,
                                      originalPrompt: original)
        if added && wasBusy {
            app.showToast("Queued · #\(generator.queue.count + 1)")
        }
    }
}

/// Frosted pills floating above the composer: the model menu, then every aspect
/// ratio as its own pill (selected = solid white with black text).
struct QuickChips: View {
    @ObservedObject private var pc: PCLink = PCLink.shared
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
                    if pc.isActive {
                        PCLoRAChipView()
                    } else {
                        LoRAChipView()
                    }
                    ImagesChipView()
                    AspectChipView()
                    if app.mode == .edit && models.selectedModel?.isSDXL == true {
                        EditEngineChip()
                    }
                    if app.mode == .edit && pc.isActive && pc.lists.qwenReady {
                        QwenEditChip()
                    }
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
        return ThemedMenu(items: aspectItems(current: current), title: "Image shape", width: 250, arrowEdge: .bottom) {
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

    private func aspectItems(current: AspectRatio?) -> [ThemedMenuItem] {
        if let locked = models.activeLockedSize {
            return [ThemedMenuItem(title: "\(locked.width)×\(locked.height)",
                                   subtitle: "This Core ML model only supports this size. Use an MLX model for other shapes.",
                                   systemImage: "lock", disabled: true)]
        }
        return AspectRatio.allCases.map { (ratio: AspectRatio) -> ThemedMenuItem in
            let icon: String = ratio.size.width == ratio.size.height ? "square"
                : (ratio.size.width > ratio.size.height ? "rectangle" : "rectangle.portrait")
            return ThemedMenuItem(title: ratio.rawValue, subtitle: "\(ratio.size.width)×\(ratio.size.height)",
                                  systemImage: icon, selected: current == ratio, action: {
                var updated = settingsStore.settings
                updated.width = ratio.size.width
                updated.height = ratio.size.height
                settingsStore.settings = updated
            })
        }
    }

    private func imageCountItems(maxTogether: Int) -> [ThemedMenuItem] {
        let s = settingsStore.settings
        var items: [ThemedMenuItem] = (1...4).map { (n: Int) -> ThemedMenuItem in
            ThemedMenuItem(title: "\(n) image\(n == 1 ? "" : "s")", selected: s.batchSize == n,
                           disabled: s.parallelBatch && n > maxTogether,
                           action: { settingsStore.settings.batchSize = n })
        }
        items.append(ThemedMenuItem(title: s.parallelBatch ? "Made at the same time" : "Made one by one",
                                    systemImage: "info.circle", disabled: true))
        return items
    }

    private var modelItems: [ThemedMenuItem] {
        var items: [ThemedMenuItem] = [ThemedMenuItem(title: "Preview", subtitle: "Test images, no model",
                                                      systemImage: "sparkles", selected: !pc.isActive && models.selectedModelID == nil,
                                                      action: {
            pc.usePhone()
            models.selectPreview()
            settingsStore.ensureSamplerSupported(by: .preview)
        })]
        for model in models.models {
            items.append(ThemedMenuItem(title: model.displayName, subtitle: models.loraSummary(for: model),
                                        systemImage: "cube", selected: !pc.isActive && models.selectedModelID == model.id, action: {
                pc.usePhone()
                models.select(model)
                settingsStore.ensureSamplerSupported(by: model.engine)
            }))
        }
        items.append(contentsOf: pc.modelMenuItems())
        items.append(ThemedMenuItem.divider())
        items.append(ThemedMenuItem(title: "Models & LoRAs…", systemImage: "square.stack.3d.up",
                                    action: { app.showModelsSheet = true }))
        return items
    }

    /// "Images · 2": how many images one Send makes (1–4).
    private var imagesChip: some View {
        let s = settingsStore.settings
        let maxTogether = GenerationController.maxParallel(kind: models.activeEngine, width: s.width, height: s.height)
        return ThemedMenu(items: imageCountItems(maxTogether: maxTogether), title: "Images per send", width: 240,
                          arrowEdge: .bottom) {
            PillLabel(text: "Images · \(s.batchSize)", systemImage: "square.grid.2x2",
                      highlighted: s.batchSize > 1)
        }
        .accessibilityLabel("Number of images: \(s.batchSize)")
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
        ThemedMenu(items: modelItems, title: "Model", width: 280, arrowEdge: .bottom) {
            PillLabel(text: pc.isActive ? (pc.effectiveModel.map { PCLink.displayName($0) } ?? "PC") : models.activeModelName,
                      systemImage: pc.isActive ? pc.icon : "cube", showsChevron: true, maxCharacters: 14)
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
        ThemedMenu(items: [ThemedMenuItem(title: "Only \(width)×\(height)",
                                           subtitle: "Core ML models are built for one image size. Use an MLX model or Preview for other aspect ratios.",
                                           systemImage: "lock", disabled: true)],
                   width: 270, arrowEdge: .bottom) {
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
    private var extending: Bool { app.extendOriginal != nil }

    // Small pieces so older compilers (Xcode 16.4) type-check it quickly.
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                thumbnail
                if extending {
                    extendNote
                } else {
                    strengthControl
                }
            }
            actionButtons
            Text(hint)
                .font(.system(size: 10))
                .foregroundStyle(Color.white.opacity(0.55))
        }
        .padding(.horizontal, 4)
        .padding(.top, 4)
    }

    private var thumbnail: some View {
        ZStack(alignment: .topTrailing) {
            thumbnailImage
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
    }

    private var thumbnailImage: some View {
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
    }

    /// The steps Extend really runs (same rule as GenerationController).
    private var extendSteps: Int {
        ExtendTuning.steps(settingsStore.settings.steps, speedLoRA: speedLoRAName != nil)
    }

    /// The speed LoRA that sets the steps (MLX only), if one is on.
    private var speedLoRAName: String? {
        models.activeEngine == .mlx ? models.activeSpeedLoRA?.displayName : nil
    }

    /// Extend ignores Strength: the new area is always made from fresh noise.
    private var extendNote: some View {
        VStack(alignment: .leading, spacing: 2) {
            Label("New area is always fully generated", systemImage: "sparkles")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.white)
            Text(extendStepsText)
                .font(.system(size: 10))
                .foregroundStyle(Color.white.opacity(0.7))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var extendStepsText: String {
        if let name = speedLoRAName {
            return "Strength only affects Repaint. Extend runs \(extendSteps) steps (speed LoRA “\(name)”), plus a short seam pass."
        }
        return "Strength only affects Repaint. Extend runs \(extendSteps) steps (at least \(ExtendTuning.minimumSteps)), plus a short seam pass."
    }

    private var strengthPercent: Int { Int((settingsStore.settings.strength * 100).rounded()) }

    private var stepsLine: String {
        let s = settingsStore.settings
        let run: Int = GenerationSettings.stepsRun(steps: s.steps, strength: s.strength)
        return "Will run \(run) of \(s.steps) steps · 100% ignores the photo"
    }

    private var strengthControl: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(app.maskImage == nil ? "Strength" : "Strength (painted area)")
                    .font(.system(size: 13, weight: .medium))
                Spacer()
                Text("\(strengthPercent)%")
                    .font(.system(size: 13, weight: .medium).monospacedDigit())
            }
            .foregroundStyle(.white)
            Slider(value: $settingsStore.settings.strength, in: 0...1, step: 0.01)
                .tint(Theme.accent)
            Text(stepsLine)
                .font(.system(size: 10).monospacedDigit())
                .foregroundStyle(Color.white.opacity(0.7))
        }
    }

    private var paintTitle: String {
        if app.maskImage == nil { return "Paint area" }
        return extending ? "Repaint" : "Edit area"
    }

    private var actionButtons: some View {
        HStack(spacing: 6) {
            pillButton(paintTitle, icon: "paintbrush.pointed") { app.showMaskEditor = true }
            pillButton("Extend", icon: "arrow.up.left.and.arrow.down.right") { app.showExtendEditor = true }
            AttachmentAnimatePill(image: app.extendOriginal ?? image)
            if app.maskImage != nil {
                removeAreaButton
            }
            Spacer(minLength: 0)
        }
    }

    private func pillButton(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.system(size: 13, weight: .medium))
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 11)
                .frame(height: 34)
                .background(Capsule().fill(Color.white.opacity(canPaint ? 0.14 : 0.06)))
                .foregroundStyle(Color.white.opacity(canPaint ? 1 : 0.4))
        }
        .buttonStyle(PressableStyle())
        .disabled(!canPaint || extending)
    }

    private var removeAreaButton: some View {
        Button {
            // Removing an extension also brings back the original photo.
            if let original = app.extendOriginal { app.attachedImage = original }
            app.extendOriginal = nil
            app.maskImage = nil
            app.maskStrokes = []
        } label: {
            Text(extending ? "Undo extend" : "Remove area")
                .font(.system(size: 12))
                .lineLimit(1)
                .fixedSize()
                .foregroundStyle(Theme.textSecondary)
                .frame(height: 34)
        }
        .buttonStyle(.plain)
    }

    private var hint: String {
        if !canPaint {
            return "Describe the whole result you want, not the change. Paint area and Extend need an MLX model."
        }
        return extending
            ? "Leave the box empty for an automatic prompt, or describe the full scene."
            : "Describe the whole result you want, or leave it empty for an automatic prompt."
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
        .themedConfirm(isPresented: $confirmClear, title: "Clear the queue?",
                       message: "Everything waiting is removed.", confirmTitle: "Clear \(generator.queue.count)") {
            generator.clearQueue()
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
