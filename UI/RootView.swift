import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

/// The whole screen: top bar, tab content, floating composer, sheets.
struct RootView: View {
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var models: ModelStore
    @EnvironmentObject private var gallery: GalleryStore
    @EnvironmentObject private var photos: RecentPhotosStore
    @EnvironmentObject private var generator: GenerationController
    @Environment(\.scenePhase) private var scenePhase

    @State private var pickerItem: PhotosPickerItem?
    /// Left over from last time: the app was closed before an SDXL image was saved.
    @State private var pendingInfo: PendingDecodeInfo?
    @State private var pendingNote = ""

    // The body is split into small pieces: one long chain of modifiers is too much for
    // the Swift 6.1 type checker (Xcode 16.4) to handle in reasonable time.
    var body: some View {
        withObservers
            .onChange(of: scenePhase) { (_: ScenePhase, phase: ScenePhase) in
                scenePhaseChanged(phase)
            }
            .onAppear { appeared() }
            .onChange(of: app.tab) { (_: AppTab, tab: AppTab) in
                tabChanged(tab)
            }
    }

    // MARK: Body pieces

    /// Top bar, tab content, the floating composer and the toast.
    private var layout: some View {
        ZStack(alignment: .bottom) {
            Color.black.ignoresSafeArea()
            VStack(spacing: 0) {
                TopBar()
                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if app.tab == .imagine {
                ComposerView()
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .overlay {
            if app.tab == .chat && app.showChatDrawer {
                ChatHistoryDrawer()
            }
        }
        .overlay(alignment: .top) { toastOverlay }
        .animation(appSpring, value: app.tab)
    }

    @ViewBuilder
    private var toastOverlay: some View {
        if let toast = app.toast {
            AppToastView(text: toast)
                .padding(.top, 56)
                .transition(.move(edge: .top).combined(with: .opacity))
        }
    }

    /// Settings, queue, LoRAs, models and the image viewer.
    private var withSheets: some View {
        layout
            .sheet(isPresented: $app.showSettings) {
                stores(SettingsSheet()).settingsSheetStyle()
            }
            .sheet(isPresented: $app.showQueue) {
                stores(QueueSheet()).appSheetStyle(detents: [.medium, .large])
            }
            .sheet(isPresented: $app.showLoRASheet) {
                stores(LoRAQuickSheet()).appSheetStyle(detents: [.medium, .large])
            }
            .sheet(isPresented: $app.showModelsSheet) {
                stores(ModelsView(isSheet: true)).appSheetStyle(detents: [.large])
            }
            .fullScreenCover(item: $app.viewerItem) { (item: GalleryItem) in
                stores(ImageViewer(start: item))
            }
            .fullScreenCover(item: $app.viewerVideo) { (v: VideoItem) in
                stores(ImageViewer(startVideo: v))
            }
    }

    /// Extend editor, mask painter and camera.
    private var withEditors: some View {
        withSheets
            .sheet(isPresented: $app.showExtendEditor) { extendEditorSheet }
            .fullScreenCover(isPresented: $app.showMaskEditor) { maskEditorCover }
            .fullScreenCover(isPresented: $app.showCamera) {
                CameraPicker { (image: UIImage) in
                    app.attach(image)
                    app.uploadChoicePending = true
                }
                    .ignoresSafeArea()
            }
            .modifier(VideoSheetsHost())
            .modifier(VideoReadyBanner())
    }

    @ViewBuilder
    private var extendEditorSheet: some View {
        if let image = app.extendOriginal ?? app.attachedImage {
            stores(ExtendEditor(image: image) { (canvas: UIImage, mask: UIImage, w: Int, h: Int) in
                extendApplied(original: image, canvas: canvas, mask: mask, width: w, height: h)
            })
            .appSheetStyle(detents: [.large])
        }
    }

    @ViewBuilder
    private var maskEditorCover: some View {
        if let image = app.attachedImage {
            MaskEditor(image: image, initialStrokes: app.maskStrokes) { (mask: UIImage?, strokes: [MaskEditor.Stroke]) in
                maskSaved(mask: mask, strokes: strokes)
            }
            .preferredColorScheme(.dark)
        }
    }

    /// Photos picker, Files importer and the delete confirmation.
    private var withPickers: some View {
        withEditors
            .photosPicker(isPresented: $app.showPhotoPicker, selection: $pickerItem, matching: .images)
            .onChange(of: pickerItem) { (_: PhotosPickerItem?, newItem: PhotosPickerItem?) in
                photoPicked(newItem)
            }
            .fileImporter(isPresented: $app.showImageFileImporter, allowedContentTypes: [.image],
                          allowsMultipleSelection: false) { (result: Result<[URL], Error>) in
                imageFileImported(result)
            }
            .onChange(of: app.pendingDelete) { (_: GalleryItem?, item: GalleryItem?) in
                if item != nil { askDelete() }
            }
    }

    /// Reactions to store changes (toasts, errors, model and setting switches).
    private var withObservers: some View {
        withPickers
            .onChange(of: models.loraNote) { (_: String?, note: String?) in
                if let note = note {
                    app.showToast(note)
                    models.loraNote = nil
                }
            }
            .onChange(of: generator.notice) { (_: String?, message: String?) in
                if let message = message {
                    app.showToast(message)
                    generator.notice = nil
                }
            }
            .onChange(of: generator.lastUpscaled) { (_: UpscaleDone?, done: UpscaleDone?) in
                upscaleSaved(done)
            }
            .onChange(of: generator.errorMessage) { (_: String?, message: String?) in
                if let m = message {
                    PopupCenter.shared.notice("Generation", message: m) { generator.errorMessage = nil }
                }
            }
            .modifier(SettingsObservers(onLoRAsChanged: speedLoRAsChanged,
                                        onModelChanged: modelChanged,
                                        onPreload: preloadSelectedModel))
            .modifier(PerModelSettingsObserver())
    }

    // MARK: Actions used by the body

    /// "Upscaled 4x · Saved   View" (the viewer shows its own when it is open).
    private func upscaleSaved(_ done: UpscaleDone?) {
        guard let done = done, app.viewerItem == nil else { return }
        let item: GalleryItem = done.item
        app.showToast(done.toastText, actionTitle: "View") { [app] in
            app.viewerItem = item
        }
    }

    private var deleteBinding: Binding<Bool> {
        Binding(get: { app.pendingDelete != nil },
                set: { if !$0 { app.pendingDelete = nil } })
    }

    private func confirmDelete() {
        if let item = app.pendingDelete {
            withAnimation(appSpring) { gallery.delete(item) }
        }
        app.pendingDelete = nil
    }

    private func extendApplied(original: UIImage, canvas: UIImage, mask: UIImage, width: Int, height: Int) {
        app.extendOriginal = original
        app.attachedImage = canvas
        app.maskImage = mask
        app.maskStrokes = []
        app.mode = .edit
        // The canvas's own shape is used while it is attached; your chosen aspect
        // ratio stays for normal images. (Extend always fully generates the new area.)
        settingsStore.silently { $0.strength = 0.95 }
        app.showToast("Canvas \(width)×\(height). Describe the full scene.")
    }

    private func maskSaved(mask: UIImage?, strokes: [MaskEditor.Stroke]) {
        let hadMask = app.maskImage != nil
        app.maskImage = mask
        app.maskStrokes = strokes
        if mask != nil && !hadMask {
            // Painted edits default to 75 % strength.
            settingsStore.settings.strength = GenerationSettings.maskStrengthDefault
        }
    }

    private func photoPicked(_ newItem: PhotosPickerItem?) {
        guard let newItem = newItem else { return }
        Task {
            if let data = try? await newItem.loadTransferable(type: Data.self),
               let image = UIImage(data: data) {
                app.attach(image, data: data)
                app.uploadChoicePending = true
            } else {
                app.showToast("Couldn't load that photo")
            }
            pickerItem = nil
        }
    }

    private func imageFileImported(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result, let url = urls.first else { return }
        let accessed = url.startAccessingSecurityScopedResource()
        let data = try? Data(contentsOf: url)
        if accessed { url.stopAccessingSecurityScopedResource() }
        if let data = data, let image = UIImage(data: data) {
            app.attach(image, data: data)
            app.uploadChoicePending = true
        } else {
            app.showToast("Couldn't open that image")
        }
    }

    private func modelChanged() {
        settingsStore.ensureSamplerSupported(by: models.activeEngine)
        applySettingsForSelectedModel(announce: true)
        preloadSelectedModel()
    }

    private func scenePhaseChanged(_ phase: ScenePhase) {
        if phase == .active {
            photos.refreshStatus()
            generator.resumeQueue()
            if !generator.isGenerating { preloadSelectedModel() }
        } else if phase == .background {
            // Waiting jobs start again when the app is back.
            generator.pauseQueue()
        }
    }

    /// Leaving the Chat frees the chat model (Imagine needs the memory).
    private func tabChanged(_ tab: AppTab) {
        if tab == .imagine {
            ChatController.shared.leaveChat()
        } else if tab != .chat {
            ChatController.shared.isVisible = false
        }
    }

    private func appeared() {
        app.gallery = gallery
        ChatController.shared.connect(generator: generator, models: models, settings: settingsStore, gallery: gallery)
        UpscalerDownloader.shared.connect(models)
        LinkImportStore.shared.connect(models)
        CloudCostReminder.shared.start()
        RemovedModels.migrate()
        KeyboardDoneOverlay.shared.start()
        RemoteServers.shared.resolveAll()
        generator.onOpenServers = { [weak app] in
            app?.showSettings = true
        }
        _ = EditingModels.shared
        // The last edit closed the app: the next edits use a smaller safe size.
        if UserDefaults.standard.bool(forKey: "edit.inProgress") {
            UserDefaults.standard.set(false, forKey: "edit.inProgress")
            EditSizing.safeSize = true
        }
        _ = ChatModelStore.shared
        settingsStore.currentSpeed = models.activeSpeedLoRA?.speed
        settingsStore.ensureSamplerSupported(by: models.activeEngine)
        generator.onUseSize = { [settingsStore] (w: Int, h: Int) in
            settingsStore.silently { (s: inout GenerationSettings) in
                s.width = w
                s.height = h
            }
        }
        if let level = settingsStore.settings.qualityLevel {
            settingsStore.applyQuality(level, model: models.selectedModel)
        }
        if let info = PendingDecode.leftover() {
            // Don't load the big model first: "Finish last image" needs the memory.
            pendingInfo = info
            pendingNote = PendingDecode.crashNote(for: info)
            showPendingPopup(info)
        } else {
            preloadSelectedModel()
        }
    }

    private var pendingTitle: String {
        PendingDecode.hasLatents ? "Finish last image?" : "The last image didn't finish"
    }

    private var pendingMessage: String {
        let extra: String = PendingDecode.hasLatents
            ? "\n\nThe finished picture data was saved, so it can still be turned into the image."
            : "\n\nThis note is also saved in crash-notes.txt (Files app › Mace it AI)."
        return pendingNote + extra
    }

    /// "Finish last image?" (themed): Finish / Discard, or just OK when nothing was saved.
    private func showPendingPopup(_ info: PendingDecodeInfo) {
        let discard: () -> Void = {
            PendingDecode.clear()
            preloadSelectedModel()
        }
        if PendingDecode.hasLatents {
            PopupCenter.shared.choice(pendingTitle, message: pendingMessage, confirmTitle: "Finish last image",
                                      cancelTitle: "Discard", onConfirm: {
                Task {
                    let message = await generator.finishPending(info, gallery: gallery)
                    app.showToast(message)
                    preloadSelectedModel()
                }
            }, onCancel: discard)
        } else {
            PopupCenter.shared.notice(pendingTitle, message: pendingMessage, onDismiss: discard)
        }
    }

    /// Delete confirmation for an image (from a long-press menu).
    private func askDelete() {
        PopupCenter.shared.choice("Delete this image?", message: nil, confirmTitle: "Delete", cancelTitle: "Cancel",
                                  destructive: true, onConfirm: { confirmDelete() },
                                  onCancel: { app.pendingDelete = nil })
    }

    /// On a model switch: its linked preset (if auto-apply is on), otherwise its saved
    /// recommended settings, otherwise the chosen quality level adapted to the model.
    private func applySettingsForSelectedModel(announce: Bool) {
        let model = models.selectedModel
        // SDXL and SD 1.5 use different sizes: keep the shape, change the size.
        defer { adaptSizeToFamily(model) }
        if settingsStore.settings.autoApplyLinkedPresets,
           let preset = PresetStore.shared.preset(forModel: model?.id) {
            settingsStore.applyPreset(preset, models: models)
            if announce { app.showToast("Applied preset: \(preset.name)") }
            return
        }
        if let model = model, model.recommended != nil || model.looksAnime {
            settingsStore.applyRecommended(for: model)
            if announce, model.recommended != nil { app.showToast("Using \(model.displayName)'s recommended settings") }
            return
        }
        if let level = settingsStore.settings.qualityLevel {
            settingsStore.applyQuality(level, model: model)
        }
    }

    /// A speed LoRA was turned on or off: keep "Fast" in step and restore settings.
    private func speedLoRAsChanged() {
        // Only ONE speed LoRA at a time: the one just turned on stays.
        let speedOn: [ImportedLoRA] = models.enabledLoRAs.filter { (l: ImportedLoRA) -> Bool in l.speed != nil }
        let current: UUID? = FastSettings.activeLoRAID
        if speedOn.count > 1 {
            let keep: ImportedLoRA = speedOn.first { $0.id != current } ?? speedOn[0]
            for l in speedOn where l.id != keep.id { models.setLoRAEnabled(l.id, false) }
            app.showToast("Only one speed LoRA at a time: “\(keep.displayName)” is on, the other was turned off")
        }
        // A speed LoRA was just turned on: its preset once (a default, then yours to change).
        if let l = models.enabledLoRAs.first(where: { $0.speed != nil }), l.id != current,
           models.activeEngine == .mlx, let sp = l.speed {
            FastSettings.use(l, settings: settingsStore, models: models)
            settingsStore.currentSpeed = sp
            app.showToast("Speed LoRA on: \(sp.summary). You can change them; turning it off brings yours back.")
            return
        }
        settingsStore.currentSpeed = models.activeSpeedLoRA?.speed
        if FastSettings.restoreIfNeeded(settings: settingsStore, models: models) {
            app.showToast("Speed LoRA off: your previous settings are back")
            return
        }
        if settingsStore.settings.qualityLevel == .fast {
            settingsStore.applyQuality(.fast, model: models.selectedModel)
        }
    }

    private func adaptSizeToFamily(_ model: ImportedModel?) {
        guard model?.lockedSize == nil else { return }
        let s = settingsStore.settings
        let xl = model?.isSDXL == true
        let size = SizePresets.adapt(width: s.width, height: s.height, sdxl: xl)
        if size.0 != s.width || size.1 != s.height || (xl && s.hiresFix) {
            var updated = s
            updated.width = size.0
            updated.height = size.1
            if xl { updated.hiresFix = false }
            settingsStore.settings = updated
        }
    }

    /// Loads the selected Core ML model in the background so the first image starts fast.
    private func preloadSelectedModel() {
        generator.preload(model: models.selectedModel, settings: settingsStore.settings)
    }

    @ViewBuilder
    private var content: some View {
        switch app.tab {
        case .imagine:
            VStack(spacing: 4) {
                PhotoStrip()
                FeedView()
            }
            .transition(.opacity)
        case .chat:
            ChatView()
                .transition(.opacity)
        case .gallery:
            GalleryView()
                .transition(.opacity)
        }
    }

    /// Sheets get their own copy of every store.
    private func stores<V: View>(_ view: V) -> some View {
        view.withAppStores(app: app, settings: settingsStore, models: models,
                           gallery: gallery, photos: photos, generator: generator)
            .preferredColorScheme(.dark)
    }
}

/// Settings and model changes that reload or re-apply things (kept separate so the
/// root view's body stays small for the type checker).
private struct SettingsObservers: ViewModifier {
    let onLoRAsChanged: () -> Void
    let onModelChanged: () -> Void
    let onPreload: () -> Void
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var models: ModelStore

    func body(content: Content) -> some View {
        content
            .onChange(of: models.enabledLoRAs.map(\.id)) { (_: [UUID], _: [UUID]) in onLoRAsChanged() }
            .onChange(of: models.selectedModelID) { (_: UUID?, _: UUID?) in onModelChanged() }
            .onChange(of: settingsStore.settings.keepModelInMemory) { (_: Bool, keep: Bool) in
                if keep { onPreload() }
            }
            .onChange(of: settingsStore.settings.coreMLCompute) { (_: CoreMLCompute, _: CoreMLCompute) in onPreload() }
            // Core ML: reload with or without the safety checker.
            .onChange(of: settingsStore.settings.safeMode) { (_: Bool, _: Bool) in onPreload() }
    }
}

/// Settings are kept per model: switching the selected model (phone or server) saves the
/// old model's values and restores the new one's.
private struct PerModelSettingsObserver: ViewModifier {
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var models: ModelStore
    @ObservedObject private var pc: PCLink = PCLink.shared

    private var key: String { SelectedModelKey.current(models: models, pc: pc) }

    func body(content: Content) -> some View {
        content
            .onChange(of: key) { (old: String, new: String) in
                let had: Bool = settingsStore.switchModelSettings(from: old, to: new)
                // "Use best settings when I switch models": the first time a model is chosen.
                if !had && BestSettingsStore.autoApply { applyBest() }
            }
    }
}

private extension PerModelSettingsObserver {
    func applyBest() {
        let file: String
        if pc.isActive {
            guard let m = pc.effectiveModel, PCLink.isSDXLName(m) || pc.usesNonSDXLModel else { return }
            file = (m as NSString).lastPathComponent
        } else {
            guard let m = models.selectedModel else { return }
            file = m.name.hasSuffix(".safetensors") ? m.name : m.name + ".safetensors"
        }
        let store = settingsStore
        Task { @MainActor in
            // Only a hash-verified result is applied by itself; otherwise the family's defaults.
            let outcome = await BestSettingsFinder.find(file: file, lora: false)
            var use: BestSettings? = nil
            switch outcome {
            case .verified(let b, _): use = (b.verified == true || !BestSettingsFinder.verifiedOnly) ? b : BestSettingsFinder.familyDefaults(file)
            case .familyDefaults(let d, _, _): use = d
            case .found(let b): use = b.verified == true ? b : BestSettingsFinder.familyDefaults(file)
            case .choices, .none: use = nil
            }
            if let b = use {
                store.silently { (s: inout GenerationSettings) in b.apply(to: &s) }
            }
        }
    }
}
