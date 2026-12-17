import SwiftUI
import UIKit

/// Full-screen viewer with Save, Share, Remix, Edit and Metadata.
struct ImageViewer: View {
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var gallery: GalleryStore
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var models: ModelStore
    @EnvironmentObject private var generator: GenerationController
    @Environment(\.dismiss) private var dismiss

    @State private var selection: String
    @State private var showUpscale = false
    /// The upscale that just finished (the floating card shows "View" for a moment).
    @State private var finishedUpscale: UpscaleDone?
    @State private var showMetadata = false
    @State private var confirmDelete = false
    @State private var chromeVisible = true
    @State private var saving = false
    @State private var copied = false
    /// Hidden (Safe mode) images the person chose to reveal — only possible with Safe mode off.
    @State private var revealed: Set<String> = []
    @ObservedObject private var videoStore: VideoStore = VideoStore.shared
    @State private var showVideoInfo = false
    @State private var confirmDeleteVideo = false

    init(start: GalleryItem) {
        _selection = State(initialValue: start.id)
    }

    /// Opened on a video (the same viewer; swipe to pictures and other videos).
    init(startVideo: VideoItem) {
        _selection = State(initialValue: "v:" + startVideo.id)
    }

    private var current: GalleryItem? {
        gallery.items.first { $0.id == selection }
    }

    private var currentVideo: VideoItem? {
        guard selection.hasPrefix("v:") else { return nil }
        return videoStore.item(String(selection.dropFirst(2)))
    }

    /// Pictures and videos, newest first (like the Imagine feed).
    private var entries: [FeedEntry] { FeedEntry.merged(gallery.items, videoStore.items) }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            TabView(selection: $selection) {
                ForEach(entries) { (e: FeedEntry) in
                    page(e)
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
                    } else if let v = currentVideo {
                        ViewerVideoBar(item: v, onInfo: { showVideoInfo = true }, onDelete: { confirmDeleteVideo = true },
                                       onClose: { dismiss() })
                    }
                }
                .transition(.opacity)
            }
            floatingLayer
            popoverLayer
        }
        .sheet(isPresented: $showMetadata) {
            if let item = current {
                MetadataSheet(item: item)
                    .environmentObject(app)
                    .appSheetStyle(detents: [.medium, .large])
            }
        }
        .themedConfirm(isPresented: $confirmDelete, title: "Delete this image?",
                       message: "Copies already saved to Photos stay there.", confirmTitle: "Delete") {
            deleteCurrent()
        }
        .overlay(alignment: .top) {
            if let toast = app.toast {
                AppToastView(text: toast).padding(.top, 60)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .onChange(of: generator.lastUpscaled) { (_: UpscaleDone?, done: UpscaleDone?) in
            upscaleSaved(done)
        }
        .onChange(of: gallery.items.count) { _, newCount in
            if newCount == 0 && videoStore.items.isEmpty { dismiss() }
        }
        .sheet(isPresented: $showVideoInfo) {
            if let v = currentVideo {
                VideoInfoSheet(item: v, onClose: { showVideoInfo = false })
                    .themedSheetStyle(detents: [.medium, .large])
            }
        }
        .themedConfirm(isPresented: $confirmDeleteVideo, title: "Delete this video?",
                       message: "Copies already saved to Photos stay there.", confirmTitle: "Delete") {
            deleteCurrentVideo()
        }
    }

    private var topBar: some View {
        HStack {
            CircleIconButton(systemName: "xmark") { dismiss() }
            Spacer()
            if let item = current, item.metadata.safeHidden == true {
                if settingsStore.settings.safeMode {
                    Label("Hidden by Safe mode", systemImage: "eye.slash")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.75))
                } else if FileManager.default.fileExists(atPath: SafeMode.originalURL(for: item.imageURL).path) {
                    AppTextButton(title: revealed.contains(item.id) ? "Hide" : "Show original",
                                  systemImage: revealed.contains(item.id) ? "eye.slash" : "eye") {
                        if revealed.contains(item.id) { revealed.remove(item.id) } else { revealed.insert(item.id) }
                    }
                }
            } else if let item = current {
                Text(item.metadata.createdAt.formatted(date: .abbreviated, time: .shortened))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.7))
            }
            Spacer()
            if let item = current {
                ViewerMoreMenu(item: item,
                               onUseForEdit: { edit(item) },
                               onExtend: {
                                   dismiss()
                                   ImageActions.extend(item, app: app)
                               },
                               onShowInGallery: {
                                   dismiss()
                                   ImageActions.showInGallery(app: app)
                               },
                               onDelete: { confirmDelete = true })
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }

    private func bottomBar(_ item: GalleryItem) -> some View {
        VStack(spacing: 10) {
            // Prompt with a copy button (long-press the text to copy too).
            HStack(alignment: .top, spacing: 8) {
                Text(item.metadata.prompt)
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .onLongPressGesture { copyPrompt(item.metadata.prompt) }
                Button {
                    copyPrompt(item.metadata.prompt)
                } label: {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(copied ? Theme.accent : Theme.textSecondary)
                        .frame(width: 30, height: 30)
                        .background(Circle().fill(Theme.fillStrong))
                        .contentTransition(.symbolEffect(.replace))
                }
                .buttonStyle(PressableStyle())
                .accessibilityLabel("Copy prompt")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))

            // Actions: one frosted pill, evenly spaced, same icon size and weight.
            HStack(spacing: 0) {
                barButton("Save", saving ? "hourglass" : "square.and.arrow.down") { save(item) }
                ShareLink(item: item.imageURL) {
                    barLabel("Share", "square.and.arrow.up")
                }
                .buttonStyle(BarButtonStyle())
                barButton("Remix", "arrow.triangle.2.circlepath") { remix(item) }
                barButton("Edit", "wand.and.rays") { edit(item) }
                barButton("Animate", "video") {
                    dismiss()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { VideoController.shared.animate(item) }
                }
                barButton("Upscale", "arrow.up.left.and.arrow.down.right") { upscaleTapped() }
                barButton("Info", "info.circle") { showMetadata = true }
            }
            .padding(.vertical, 6)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().stroke(Theme.stroke, lineWidth: 1))
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 8)
    }

    private func barButton(_ title: String, _ systemImage: String, action: @escaping () -> Void) -> some View {
        Button {
            Haptics.light()
            action()
        } label: {
            barLabel(title, systemImage)
        }
        .buttonStyle(BarButtonStyle())
    }

    private func barLabel(_ title: String, _ systemImage: String) -> some View {
        VStack(spacing: 3) {
            Image(systemName: systemImage)
                .font(.system(size: 18, weight: .regular))
                .frame(height: 22)
            Text(title)
                .font(.system(size: 10, weight: .medium))
                .lineLimit(1)
        }
        .foregroundStyle(Theme.textPrimary)
        .frame(maxWidth: .infinity, minHeight: 50)
        .contentShape(Rectangle())
    }

    /// The blurred copy, or the original when revealed (Safe mode off only).
    private func displayURL(_ item: GalleryItem) -> URL {
        if item.metadata.safeHidden == true, !settingsStore.settings.safeMode, revealed.contains(item.id) {
            let original = SafeMode.originalURL(for: item.imageURL)
            if FileManager.default.fileExists(atPath: original.path) { return original }
        }
        return item.imageURL
    }

    /// Copies the prompt with a light tap and a short "Copied" checkmark.
    private func copyPrompt(_ prompt: String) {
        UIPasteboard.general.string = prompt
        Haptics.light()
        withAnimation(appSpring) { copied = true }
        app.showToast("Copied")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
            withAnimation(appSpring) { copied = false }
        }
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
            app.attachedSourcePrompt = item.metadata.prompt
            app.prompt = ""
            dismiss()
            app.focusRequest += 1
        }
    }

    // MARK: Upscale layers

    /// Picture-in-picture card of the NEW image being upscaled (the original stays untouched).
    @ViewBuilder
    private var floatingLayer: some View {
        if generator.upscaleStatus != nil || finishedUpscale != nil {
            UpscaleFloatingPreview(status: generator.upscaleStatus, done: finishedUpscale,
                                   bottomInset: chromeVisible ? 150 : 24,
                                   onOpen: { (item: GalleryItem) in openUpscaled(item) },
                                   onStop: { generator.stopUpscale() },
                                   onTapWhileRunning: { stillRunningHint() })
                .transition(.opacity)
        }
    }

    /// The small glass popover above the Upscale button (tap outside to close).
    @ViewBuilder
    private var popoverLayer: some View {
        if showUpscale, let item = current {
            ZStack {
                Color.black.opacity(0.001)
                    .ignoresSafeArea()
                    .onTapGesture { closeUpscalePopover() }
                GeometryReader { (geo: GeometryProxy) in
                    UpscalePopover(sourceWidth: item.metadata.width, sourceHeight: item.metadata.height,
                                   upscalers: models.upscalers, selectedID: models.activeUpscaler?.id,
                                   onSelectUpscaler: { (up: ImportedUpscaler) in models.selectUpscaler(up) },
                                   onPick: { (factor: Int) in upscaleCurrent(factor) })
                        .position(x: popoverX(width: geo.size.width), y: geo.size.height - 132)
                }
            }
            .transition(.scale(scale: 0.85, anchor: .bottomTrailing).combined(with: .opacity))
        }
    }

    /// Centre of the Upscale button (5th of 6 in the bar), kept on screen.
    private func popoverX(width: CGFloat) -> CGFloat {
        let bar: CGFloat = width - 28
        let centre: CGFloat = 14 + bar * (4.5 / 6)
        return min(max(centre, 12 + 118), width - 12 - 118)
    }

    private func closeUpscalePopover() {
        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { showUpscale = false }
    }

    private func openUpscaled(_ item: GalleryItem) {
        withAnimation(appSpring) {
            selection = item.id
            finishedUpscale = nil
        }
    }

    private func stillRunningHint() {
        let pct: Int = generator.upscaleStatus?.percent ?? 0
        app.showToast("The new image opens when it is ready · \(pct)%")
    }

    /// "Upscaled 4x · Saved   View", and the floating card shows "View" for a few seconds.
    private func upscaleSaved(_ done: UpscaleDone?) {
        guard let done = done else { return }
        let item: GalleryItem = done.item
        withAnimation(appSpring) { finishedUpscale = done }
        app.showToast(done.toastText, actionTitle: "View") {
            openUpscaled(item)
        }
        let id: UUID = done.id
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
            if finishedUpscale?.id == id {
                withAnimation(appSpring) { finishedUpscale = nil }
            }
        }
    }

    private func upscaleTapped() {
        if models.activeUpscaler == nil && !PCLink.shared.canUpscale {
            app.showToast(UpscaleActions.noUpscalerNote)
        } else {
            withAnimation(.spring(response: 0.32, dampingFraction: 0.78)) { showUpscale.toggle() }
        }
    }

    private func upscaleCurrent(_ factor: Int) {
        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { showUpscale = false }
        guard let item = current else { return }
        UpscaleActions.start(item, factor: factor, models: models, generator: generator, gallery: gallery, app: app)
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

/// Full-resolution image with natural zooming: pinch where you want to zoom, pan in any
/// direction while zoomed, double-tap to zoom into that spot and again to reset.
/// Built on UIScrollView, which keeps the image within its edges.
struct FullImage: View {
    let url: URL
    var onSingleTap: () -> Void = {}
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            if let image = image {
                ZoomableImage(image: image, onSingleTap: onSingleTap)
            } else {
                ProgressView().tint(Theme.accent)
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

struct ZoomableImage: UIViewRepresentable {
    let image: UIImage
    let onSingleTap: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onSingleTap: onSingleTap) }

    func makeUIView(context: Context) -> CenteringScrollView {
        let scroll = CenteringScrollView()
        scroll.backgroundColor = .clear
        scroll.minimumZoomScale = 1
        scroll.maximumZoomScale = 4
        scroll.bouncesZoom = true
        scroll.showsHorizontalScrollIndicator = false
        scroll.showsVerticalScrollIndicator = false
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.delegate = context.coordinator

        let imageView = UIImageView(image: image)
        imageView.contentMode = .scaleAspectFit
        imageView.isUserInteractionEnabled = true
        scroll.addSubview(imageView)
        scroll.imageView = imageView
        context.coordinator.scrollView = scroll

        let doubleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.doubleTapped(_:)))
        doubleTap.numberOfTapsRequired = 2
        scroll.addGestureRecognizer(doubleTap)
        let singleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.singleTapped(_:)))
        singleTap.numberOfTapsRequired = 1
        singleTap.require(toFail: doubleTap)
        scroll.addGestureRecognizer(singleTap)
        return scroll
    }

    func updateUIView(_ scroll: CenteringScrollView, context: Context) {
        context.coordinator.onSingleTap = onSingleTap
        if scroll.imageView?.image !== image {
            scroll.imageView?.image = image
            scroll.setZoomScale(1, animated: false)
            scroll.setNeedsLayout()
        }
    }

    final class Coordinator: NSObject, UIScrollViewDelegate {
        var onSingleTap: () -> Void
        weak var scrollView: CenteringScrollView?

        init(onSingleTap: @escaping () -> Void) {
            self.onSingleTap = onSingleTap
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? {
            return (scrollView as? CenteringScrollView)?.imageView
        }

        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            (scrollView as? CenteringScrollView)?.centerImage()
        }

        @objc func singleTapped(_ gesture: UITapGestureRecognizer) {
            onSingleTap()
        }

        /// Zoom into the tapped spot, or back to fit when already zoomed.
        @objc func doubleTapped(_ gesture: UITapGestureRecognizer) {
            guard let scroll = scrollView, let imageView = scroll.imageView else { return }
            if scroll.zoomScale > scroll.minimumZoomScale + 0.01 {
                scroll.setZoomScale(scroll.minimumZoomScale, animated: true)
                return
            }
            let point = gesture.location(in: imageView)
            let scale: CGFloat = 3
            let size = CGSize(width: scroll.bounds.width / scale, height: scroll.bounds.height / scale)
            let rect = CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2,
                              width: size.width, height: size.height)
            scroll.zoom(to: rect, animated: true)
        }
    }
}

/// Scroll view that fits the image on screen at zoom 1 and keeps it centred.
final class CenteringScrollView: UIScrollView {
    var imageView: UIImageView?
    private var lastBounds: CGSize = .zero

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let imageView = imageView, let image = imageView.image else { return }
        if bounds.size != lastBounds && zoomScale <= minimumZoomScale + 0.001 {
            lastBounds = bounds.size
            // Frame of the image when it fits the screen (aspect fit).
            let iw = max(1, image.size.width), ih = max(1, image.size.height)
            let fit = min(bounds.width / iw, bounds.height / ih)
            let size = CGSize(width: iw * fit, height: ih * fit)
            imageView.frame = CGRect(origin: .zero, size: size)
            contentSize = size
        }
        centerImage()
    }

    /// Centres the image when it is smaller than the screen in a direction.
    func centerImage() {
        guard let imageView = imageView else { return }
        let offsetX = max(0, (bounds.width - contentSize.width) / 2)
        let offsetY = max(0, (bounds.height - contentSize.height) / 2)
        imageView.center = CGPoint(x: contentSize.width / 2 + offsetX, y: contentSize.height / 2 + offsetY)
    }
}

/// Every setting used for an image.
struct MetadataSheet: View {
    let item: GalleryItem
    @Environment(\.dismiss) private var dismiss

    private func loraDetail(_ lora: ImageMetadata.LoRAUse) -> String {
        let weight = String(format: "%.2f", lora.weight)
        if let a = lora.appliedLayers, let t = lora.totalLayers {
            return "\(weight) · \(a) of \(t) layers"
        }
        return weight
    }
    @EnvironmentObject private var app: AppState

    private var m: ImageMetadata { item.metadata }

    // Split into sections so older compilers (Xcode 16.4) type-check it quickly.
    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(title: "Info") { dismiss() }
            List {
                Section {
                    EditResendEntry(picture: item, video: nil)
                        .listRowBackground(Color.clear)
                }
                upscaleSection
                promptSection
                settingsSection
                speedSection
                lorasSection
            }
            .scrollContentBackground(.hidden)
        }
    }

    /// "Upscaled 4x with RealESRGAN_x4plus", shown first for upscaled copies.
    @ViewBuilder
    private var upscaleSection: some View {
        if let name = m.upscaledWith {
            Section("Upscale") {
                Label("Upscaled \(m.upscaleFactor ?? 0)x with \(name)", systemImage: "arrow.up.left.and.arrow.down.right")
                if let from = m.upscaledFrom {
                    LabeledContent("Original size", value: from)
                }
                if let note = m.upscaleNote {
                    LabeledContent("Note", value: note)
                }
            }
        }
    }

    @ViewBuilder
    private var promptSection: some View {
        Section("Prompt") {
            HStack(alignment: .top, spacing: 8) {
                Text(m.prompt).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                CopyIconButton(text: m.prompt, label: "Copy prompt")
            }
            if !m.negativePrompt.isEmpty && m.qwen != true {
                LabeledContent("Negative", value: m.negativePrompt)
            }
            // The Gallery only keeps the full-quality original (never the preview).
            LabeledContent("Shown", value: "original \(m.width)×\(m.height)")
            if let del = ServerCleanup.shared.status(item.id) { LabeledContent("Deleted from server", value: del) }
        }
        if let original = m.originalPrompt {
            Section("Prompt helper") {
                FinalPromptRow(title: "Your words", text: original)
                FinalPromptRow(title: "Prompt sent", text: m.helperPrompt ?? m.prompt)
            }
        }
        if m.finalPrompt != nil || m.finalNegativePrompt != nil {
            FinalPromptSection(positive: m.finalPrompt ?? "", negative: m.finalNegativePrompt ?? "",
                               notes: m.promptNotes, times: m.stageTimes,
                               edit: m.workingSize.map { (w: String) -> String in "\(m.editEngine ?? "Standard") · \(w)" + (m.editReport.map { "\n" + $0 } ?? "") })
        }
    }

    /// "13 (Edit Picture runs Steps × Strength)", or nil when all steps ran.
    private var stepsRunText: String? {
        if let hires = m.hiresStepsRun {
            let first: Int = max(0, (m.stepsRun ?? m.steps) - hires)
            return "\(first) + \(hires) hi-res pass"
        }
        guard let run = m.stepsRun, run != m.steps else { return nil }
        if m.hiresFix == true { return "\(run) (including the hi-res pass)" }
        if m.mode == .edit { return "\(run) (Edit Picture runs Steps × Strength)" }
        return nil
    }

    private var settingsSection: some View {
        Section("Settings") {
            if m.safeMode == true {
                Label(m.safeHidden == true ? "Made with Safe mode · hidden" : "Made with Safe mode",
                      systemImage: "checkmark.shield")
                    .foregroundStyle(Theme.accent)
            }
            if let name = m.characterName {
                LabeledContent("Character", value: name)
            }
            LabeledContent("Model", value: m.modelName)
            LabeledContent("Engine", value: m.remoteEngine ?? m.engine.displayName)
            if let t = m.remoteSeconds {
                LabeledContent("Time on PC", value: String(format: "%.1f s (queue → done)", t))
            }
            LabeledContent("Mode", value: m.mode.displayName)
            LabeledContent("Size", value: "\(m.width)×\(m.height)")
            LabeledContent("Steps", value: "\(m.steps)")
            if let run = stepsRunText {
                LabeledContent("Steps run", value: run)
            }
            LabeledContent("CFG scale", value: m.cfgNote ?? GenerationController.format(m.cfgScale))
            LabeledContent("Sampler", value: m.remoteSampler ?? m.sampler.displayName)
            seedRow
            extraSettings
        }
    }

    private var seedRow: some View {
        HStack {
            Text("Seed")
            Spacer()
            Text(String(m.seed)).foregroundStyle(.secondary).monospacedDigit()
            CopyIconButton(text: String(m.seed), label: "Copy seed")
        }
    }

    @ViewBuilder
    private var extraSettings: some View {
        if let strength = m.strength {
            LabeledContent("Strength", value: "\(Int((strength * 100).rounded()))%")
        }
        if m.qwen != true {
            LabeledContent("CLIP skip", value: "\(m.clipSkip)")
        }
        LabeledContent("Tiled VAE", value: m.tiledVAENote ?? (m.tiledVAE ? "On" : "Off"))
        if m.paintedArea == true {
            LabeledContent("Edit", value: "Painted area only")
        }
        if m.hiresFix == true {
            LabeledContent("Hi-res fix", value: "On (1.5×)")
        }
    }

    private func seconds(_ value: Double, digits: Int = 1) -> String {
        String(format: "%.\(digits)f s", value)
    }

    private var speedSection: some View {
        Section("Speed") {
            if let load = m.loadSeconds {
                LabeledContent("Model load", value: load < 0.05 ? "0 s (already in memory)" : seconds(load))
            }
            if let first = m.firstStepSeconds {
                LabeledContent("Before first step", value: seconds(first))
            }
            if let sps = m.secondsPerStep {
                LabeledContent("Seconds per step", value: seconds(sps, digits: 2))
            }
            if let decode = m.decodeSeconds {
                LabeledContent("Image decode", value: seconds(decode) + (m.fastDecode == true ? " (fast)" : ""))
            }
            memoryRows
            LabeledContent("Total", value: formatElapsed(m.durationSeconds))
            if let units = m.computeUnits {
                LabeledContent("Compute units", value: units)
            }
        }
    }

    @ViewBuilder
    private var memoryRows: some View {
        if let q = m.quantization {
            LabeledContent("Model size", value: q)
        }
        if let peak = m.peakMemoryBytes, peak > 0 {
            LabeledContent("Memory used", value: AppPaths.formatBytes(peak) + " peak")
        }
    }

    @ViewBuilder
    private var lorasSection: some View {
        if !m.loras.isEmpty {
            Section("LoRAs") {
                ForEach(m.loras, id: \.self) { (lora: ImageMetadata.LoRAUse) in
                    LabeledContent(lora.name, value: loraDetail(lora))
                }
            }
        }
    }
}

/// Info › "Sent to the model": exactly what the image model got (positive + negative),
/// including hidden words, Safe mode and nudity handling.
struct FinalPromptSection: View {
    let positive: String
    let negative: String
    var notes: String? = nil
    var times: String? = nil
    /// "Standard · Original 640×1228 → made at 832×1216"
    var edit: String? = nil

    var body: some View {
        Section("Sent to the model") {
            if let e = edit {
                FinalPromptRow(title: "Edit engine and working size", text: e)
            }
            if let t = times {
                FinalPromptRow(title: "Time and free memory per stage", text: t)
            }
            if let n = notes {
                FinalPromptRow(title: "Outfit, pose and view (worked out by the app)", text: n)
            }
            FinalPromptRow(title: "Final prompt", text: positive)
            FinalPromptRow(title: "Final negative prompt", text: negative.isEmpty ? "None" : negative)
        }
    }
}

struct FinalPromptRow: View {
    let title: String
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.textSecondary)
                Spacer()
                CopyIconButton(text: text, label: "Copy " + title.lowercased())
            }
            Text(text)
                .font(.system(size: 13))
                .foregroundStyle(Theme.textPrimary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 2)
    }
}

extension ImageViewer {
    /// One page: a picture (zoomable) or a video (player with controls).
    @ViewBuilder
    func page(_ e: FeedEntry) -> some View {
        switch e {
        case .image(let item):
            FullImage(url: displayURL(item), onSingleTap: {
                withAnimation(appSpring) { chromeVisible.toggle() }
            })
            .tag(item.id)
        case .video(let v):
            ViewerVideoPage(item: v, active: selection == "v:" + v.id, chromeVisible: chromeVisible,
                            onSingleTap: { withAnimation(appSpring) { chromeVisible.toggle() } },
                            onClose: { dismiss() })
                .tag("v:" + v.id)
        }
    }

    func deleteCurrentVideo() {
        guard let v = currentVideo else { return }
        let list = entries
        if let i = list.firstIndex(where: { $0.id == "v:" + v.id }) {
            let next = i + 1 < list.count ? i + 1 : i - 1
            if next >= 0 && next < list.count {
                switch list[next] {
                case .image(let item): selection = item.id
                case .video(let other): selection = "v:" + other.id
                }
            }
        }
        if let e = VideoExtend.entry(for: v) {
            CharacterStore.shared.update(e) { (x: inout ChatEntry) in x.videoID = nil }
        }
        VideoStore.shared.delete(v)
        if gallery.items.isEmpty && videoStore.items.isEmpty { dismiss() }
    }
}
