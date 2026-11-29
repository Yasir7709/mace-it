import SwiftUI
import UIKit

/// Full-screen viewer with Save, Share, Remix, Edit and Metadata.
struct ImageViewer: View {
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var gallery: GalleryStore
    @EnvironmentObject private var settingsStore: SettingsStore
    @Environment(\.dismiss) private var dismiss

    @State private var selection: String
    @State private var showMetadata = false
    @State private var confirmDelete = false
    @State private var chromeVisible = true
    @State private var saving = false

    init(start: GalleryItem) {
        _selection = State(initialValue: start.id)
    }

    private var current: GalleryItem? {
        gallery.items.first { $0.id == selection }
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            TabView(selection: $selection) {
                ForEach(gallery.items) { item in
                    FullImage(url: item.imageURL)
                        .tag(item.id)
                        .onTapGesture {
                            withAnimation(appSpring) { chromeVisible.toggle() }
                        }
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .ignoresSafeArea()

            if chromeVisible {
                VStack {
                    topBar
                    Spacer()
                    if let item = current {
                        bottomBar(item)
                    }
                }
                .transition(.opacity)
            }
        }
        .sheet(isPresented: $showMetadata) {
            if let item = current {
                MetadataSheet(item: item)
                    .environmentObject(app)
                    .presentationDetents([.medium, .large])
                    .presentationBackground(.ultraThinMaterial)
            }
        }
        .confirmationDialog("Delete this image?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { deleteCurrent() }
            Button("Cancel", role: .cancel) {}
        }
        .overlay(alignment: .top) {
            if let toast = app.toast {
                ToastView(text: toast).padding(.top, 60)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .onChange(of: gallery.items.count) { _, newCount in
            if newCount == 0 { dismiss() }
        }
    }

    private var topBar: some View {
        HStack {
            CircleIconButton(systemName: "xmark") { dismiss() }
            Spacer()
            if let item = current {
                Text(item.metadata.createdAt.formatted(date: .abbreviated, time: .shortened))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.7))
            }
            Spacer()
            Menu {
                Button(role: .destructive) {
                    confirmDelete = true
                } label: {
                    Label("Delete", systemImage: "trash")
                }
            } label: {
                CircleIconLabel(systemName: "ellipsis")
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }

    private func bottomBar(_ item: GalleryItem) -> some View {
        VStack(spacing: 12) {
            Text(item.metadata.prompt)
                .font(.system(size: 14))
                .foregroundStyle(.white)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 4)

            HStack(spacing: 0) {
                actionButton("Save", systemImage: saving ? "hourglass" : "arrow.down.to.line") {
                    save(item)
                }
                ShareLink(item: item.imageURL) {
                    actionLabel("Share", systemImage: "square.and.arrow.up")
                }
                .buttonStyle(PressableStyle())
                actionButton("Remix", systemImage: "arrow.triangle.2.circlepath") {
                    remix(item)
                }
                actionButton("Edit", systemImage: "wand.and.rays") {
                    edit(item)
                }
                actionButton("Info", systemImage: "info.circle") {
                    showMetadata = true
                }
            }
        }
        .padding(14)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }

    private func actionButton(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            actionLabel(title, systemImage: systemImage)
        }
        .buttonStyle(PressableStyle())
    }

    private func actionLabel(_ title: String, systemImage: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: systemImage)
                .font(.system(size: 18, weight: .semibold))
                .frame(height: 22)
            Text(title)
                .font(.system(size: 11, weight: .semibold))
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
    }

    // MARK: Actions

    private func save(_ item: GalleryItem) {
        guard !saving else { return }
        saving = true
        PhotoSaver.save(fileURL: item.imageURL) { _, message in
            saving = false
            app.showToast(message)
        }
    }

    /// Reuse the prompt and settings (with a fresh random seed so you get a variation).
    private func remix(_ item: GalleryItem) {
        let m = item.metadata
        var s = settingsStore.settings
        s.steps = m.steps
        s.cfgScale = m.cfgScale
        s.sampler = m.sampler
        s.width = m.width
        s.height = m.height
        s.negativePrompt = m.negativePrompt
        s.clipSkip = m.clipSkip
        s.seed = -1
        if let strength = m.strength { s.strength = strength }
        s.clamp()
        settingsStore.settings = s
        app.prompt = m.prompt
        if m.mode == .generate {
            app.mode = .generate
            app.attachedImage = nil
        }
        app.tab = .imagine
        dismiss()
        app.focusRequest += 1
    }

    /// Use this image as the Edit Picture input.
    private func edit(_ item: GalleryItem) {
        if let image = UIImage(contentsOfFile: item.imageURL.path) {
            app.attach(image)
            app.prompt = ""
            dismiss()
            app.focusRequest += 1
        }
    }

    private func deleteCurrent() {
        guard let item = current else { return }
        let items = gallery.items
        if let index = items.firstIndex(where: { $0.id == item.id }) {
            let nextIndex = index + 1 < items.count ? index + 1 : index - 1
            if nextIndex >= 0 && nextIndex < items.count {
                selection = items[nextIndex].id
            }
        }
        gallery.delete(item)
    }
}

/// Full-resolution image with pinch to zoom.
struct FullImage: View {
    let url: URL
    @State private var image: UIImage?
    @State private var scale: CGFloat = 1
    @State private var lastScale: CGFloat = 1

    var body: some View {
        ZStack {
            if let image = image {
                // Fit using the image's own pixel shape: no stretching, no cropping.
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(image.size.width / max(1, image.size.height), contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .scaleEffect(scale)
                    .gesture(
                        MagnificationGesture()
                            .onChanged { value in
                                scale = max(1, min(5, lastScale * value))
                            }
                            .onEnded { _ in
                                lastScale = scale
                                if scale < 1.05 {
                                    withAnimation(appSpring) { scale = 1; lastScale = 1 }
                                }
                            }
                    )
                    .onTapGesture(count: 2) {
                        withAnimation(appSpring) {
                            scale = scale > 1 ? 1 : 2.5
                            lastScale = scale
                        }
                    }
            } else {
                ProgressView().tint(.white)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: url) {
            let path = url.path
            let loaded = await Task.detached(priority: .userInitiated) { () -> UIImage? in
                return UIImage(contentsOfFile: path)
            }.value
            image = loaded
        }
    }
}

/// Every setting used for an image.
struct MetadataSheet: View {
    let item: GalleryItem
    @EnvironmentObject private var app: AppState

    var body: some View {
        let m = item.metadata
        NavigationStack {
            List {
                Section("Prompt") {
                    Text(m.prompt).textSelection(.enabled)
                    if !m.negativePrompt.isEmpty {
                        LabeledContent("Negative", value: m.negativePrompt)
                    }
                }
                Section("Settings") {
                    LabeledContent("Model", value: m.modelName)
                    LabeledContent("Engine", value: m.engine.displayName)
                    LabeledContent("Mode", value: m.mode.displayName)
                    LabeledContent("Size", value: "\(m.width)×\(m.height)")
                    LabeledContent("Steps", value: "\(m.steps)")
                    if let run = m.stepsRun, run != m.steps {
                        LabeledContent("Steps run", value: "\(run) (Edit Picture runs Steps × Strength)")
                    }
                    LabeledContent("CFG scale", value: GenerationController.format(m.cfgScale))
                    LabeledContent("Sampler", value: m.sampler.displayName)
                    LabeledContent("Seed", value: String(m.seed))
                    if let strength = m.strength {
                        LabeledContent("Strength", value: "\(Int((strength * 100).rounded()))%")
                    }
                    LabeledContent("CLIP skip", value: "\(m.clipSkip)")
                    LabeledContent("Tiled VAE", value: m.tiledVAE ? "On" : "Off")
                    if m.paintedArea == true {
                        LabeledContent("Edit", value: "Painted area only")
                    }
                    if m.hiresFix == true {
                        LabeledContent("Hi-res fix", value: "On (1.5×)")
                    }
                }
                Section("Speed") {
                    if let load = m.loadSeconds {
                        LabeledContent("Model load", value: load < 0.05 ? "0 s (already in memory)" : String(format: "%.1f s", load))
                    }
                    if let first = m.firstStepSeconds {
                        LabeledContent("Before first step", value: String(format: "%.1f s", first))
                    }
                    if let sps = m.secondsPerStep {
                        LabeledContent("Seconds per step", value: String(format: "%.2f s", sps))
                    }
                    if let decode = m.decodeSeconds {
                        LabeledContent("Image decode", value: String(format: "%.1f s", decode))
                    }
                    LabeledContent("Total", value: formatElapsed(m.durationSeconds))
                    if let units = m.computeUnits {
                        LabeledContent("Compute units", value: units)
                    }
                }
                if !m.loras.isEmpty {
                    Section("LoRAs") {
                        ForEach(m.loras, id: \.self) { lora in
                            LabeledContent(lora.name, value: String(format: "%.2f", lora.weight))
                        }
                    }
                }
                Section {
                    Button {
                        UIPasteboard.general.string = m.prompt
                        app.showToast("Prompt copied")
                    } label: {
                        Label("Copy prompt", systemImage: "doc.on.doc")
                    }
                    Button {
                        UIPasteboard.general.string = String(m.seed)
                        app.showToast("Seed copied")
                    } label: {
                        Label("Copy seed", systemImage: "number")
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .navigationTitle("Metadata")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}
