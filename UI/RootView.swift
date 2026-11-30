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
    @State private var showError = false
    /// Left over from last time: the app was closed before an SDXL image was saved.
    @State private var pendingInfo: PendingDecodeInfo?
    @State private var pendingNote = ""
    @State private var showPending = false

    var body: some View {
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
        .overlay(alignment: .top) {
            if let toast = app.toast {
                ToastView(text: toast)
                    .padding(.top, 56)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(appSpring, value: app.tab)
        .sheet(isPresented: $app.showSettings) {
            stores(SettingsSheet())
                .appSheetStyle(detents: [.medium, .large])
        }
        .sheet(isPresented: $app.showQueue) {
            stores(QueueSheet())
                .appSheetStyle(detents: [.medium, .large])
        }
        .sheet(isPresented: $app.showLoRASheet) {
            stores(LoRAQuickSheet())
                .appSheetStyle(detents: [.medium, .large])
        }
        .sheet(isPresented: $app.showModelsSheet) {
            stores(ModelsView(isSheet: true))
                .appSheetStyle(detents: [.large])
        }
        .fullScreenCover(item: $app.viewerItem) { item in
            stores(ImageViewer(start: item))
        }
        .sheet(isPresented: $app.showExtendEditor) {
            if let image = app.extendOriginal ?? app.attachedImage {
                stores(ExtendEditor(image: image) { canvas, mask, w, h in
                    app.extendOriginal = image
                    app.attachedImage = canvas
                    app.maskImage = mask
                    app.maskStrokes = []
                    app.mode = .edit
                    // The canvas's own shape is used while it is attached; your chosen
                    // aspect ratio stays for normal images.
                    settingsStore.silently {
                        // New area starts from blurred edges: let it change almost fully.
                        $0.strength = 0.95
                    }
                    app.showToast("Canvas \(w)×\(h). Describe the full scene.")
                })
                .appSheetStyle(detents: [.large])
            }
        }
        .fullScreenCover(isPresented: $app.showMaskEditor) {
            if let image = app.attachedImage {
                MaskEditor(image: image, initialStrokes: app.maskStrokes) { mask, strokes in
                    let hadMask = app.maskImage != nil
                    app.maskImage = mask
                    app.maskStrokes = strokes
                    if mask != nil && !hadMask {
                        // Painted edits default to 75 % strength.
                        settingsStore.settings.strength = GenerationSettings.maskStrengthDefault
                    }
                }
                .preferredColorScheme(.dark)
            }
        }
        .fullScreenCover(isPresented: $app.showCamera) {
            CameraPicker { image in
                app.attach(image)
            }
            .ignoresSafeArea()
        }
        .photosPicker(isPresented: $app.showPhotoPicker, selection: $pickerItem, matching: .images)
        .onChange(of: pickerItem) { _, newItem in
            guard let newItem = newItem else { return }
            Task {
                if let data = try? await newItem.loadTransferable(type: Data.self),
                   let image = UIImage(data: data) {
                    app.attach(image, data: data)
                } else {
                    app.showToast("Couldn't load that photo")
                }
                pickerItem = nil
            }
        }
        .fileImporter(isPresented: $app.showImageFileImporter, allowedContentTypes: [.image],
                      allowsMultipleSelection: false) { result in
            if case .success(let urls) = result, let url = urls.first {
                let accessed = url.startAccessingSecurityScopedResource()
                let data = try? Data(contentsOf: url)
                if accessed { url.stopAccessingSecurityScopedResource() }
                if let data = data, let image = UIImage(data: data) {
                    app.attach(image, data: data)
                } else {
                    app.showToast("Couldn't open that image")
                }
            }
        }
        .confirmationDialog("Delete this image?", isPresented: Binding(
            get: { app.pendingDelete != nil },
            set: { if !$0 { app.pendingDelete = nil } }
        ), titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                if let item = app.pendingDelete {
                    withAnimation(appSpring) { gallery.delete(item) }
                }
                app.pendingDelete = nil
            }
            Button("Cancel", role: .cancel) { app.pendingDelete = nil }
        }
        .onChange(of: models.loraNote) { _, note in
            if let note = note {
                app.showToast(note)
                models.loraNote = nil
            }
        }
        .onChange(of: generator.notice) { _, message in
            if let message = message {
                app.showToast(message)
                generator.notice = nil
            }
        }
        .onChange(of: generator.errorMessage) { _, message in
            showError = message != nil
        }
        .alert("Generation", isPresented: $showError) {
            Button("OK") { generator.errorMessage = nil }
        } message: {
            Text(generator.errorMessage ?? "")
        }
        .onChange(of: models.enabledLoRAs.map(\.id)) { _, _ in
            speedLoRAsChanged()
        }
        .onChange(of: models.selectedModelID) { _, _ in
            settingsStore.ensureSamplerSupported(by: models.activeEngine)
            applySettingsForSelectedModel(announce: true)
            preloadSelectedModel()
        }
        .onChange(of: settingsStore.settings.keepModelInMemory) { _, keep in
            if keep { preloadSelectedModel() }
        }
        .onChange(of: settingsStore.settings.coreMLCompute) { _, _ in
            preloadSelectedModel()
        }
        .onChange(of: settingsStore.settings.safeMode) { _, _ in
            preloadSelectedModel() // Core ML: reload with or without the safety checker
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                photos.refreshStatus()
                generator.resumeQueue()
                if !generator.isGenerating { preloadSelectedModel() }
            } else if phase == .background {
                // Waiting jobs start again when the app is back.
                generator.pauseQueue()
            }
        }
        .onAppear {
            app.gallery = gallery
            settingsStore.currentSpeed = models.activeSpeedLoRA?.speed
            settingsStore.ensureSamplerSupported(by: models.activeEngine)
            if let level = settingsStore.settings.qualityLevel {
                settingsStore.applyQuality(level, model: models.selectedModel)
            }
            if let info = PendingDecode.leftover() {
                // Don't load the big model first: "Finish last image" needs the memory.
                pendingInfo = info
                pendingNote = PendingDecode.crashNote(for: info)
                showPending = true
            } else {
                preloadSelectedModel()
            }
        }
        .alert(PendingDecode.hasLatents ? "Finish last image?" : "The last image didn't finish",
               isPresented: $showPending, presenting: pendingInfo) { info in
            if PendingDecode.hasLatents {
                Button("Finish last image") {
                    Task {
                        let message = await generator.finishPending(info, gallery: gallery)
                        app.showToast(message)
                        preloadSelectedModel()
                    }
                }
            }
            Button(PendingDecode.hasLatents ? "Discard" : "OK", role: .cancel) {
                PendingDecode.clear()
                preloadSelectedModel()
            }
        } message: { _ in
            Text(pendingNote + (PendingDecode.hasLatents
                ? "\n\nThe finished picture data was saved, so it can still be turned into the image."
                : "\n\nThis note is also saved in crash-notes.txt (Files app › Mace it AI)."))
        }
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
        case .models:
            ModelsView(isSheet: false)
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
