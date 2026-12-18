import SwiftUI
import UniformTypeIdentifiers

/// Models & LoRAs: import, select, delete, LoRA toggles and weights.
struct ModelsView: View {
    /// True when shown as a sheet from the menu button (adds a Done button).
    var isSheet: Bool = false

    @EnvironmentObject private var models: ModelStore
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var generator: GenerationController
    @Environment(\.dismiss) private var dismiss

    @State private var showImporter = false
    @State private var recommendedFor: ImportedModel?
    @State private var showIncompatible = false
    /// Open groups (all closed by default).
    @State private var openGroups: Set<String> = []
    @State private var infoModel: ImportedModel?
    @State private var infoLoRA: ImportedLoRA?
    @State private var showAddModel = false

    /// .safetensors, .zip, .mlmodelc / .mlpackage (folders) and plain files.
    private var importTypes: [UTType] {
        var types: [UTType] = [.zip, .folder, .package, .data]
        if let t = UTType(filenameExtension: "safetensors") { types.insert(t, at: 0) }
        if let t = UTType(filenameExtension: "mlpackage") { types.append(t) }
        if let t = UTType(filenameExtension: "mlmodelc") { types.append(t) }
        return types
    }

    // Split into pieces so older compilers (Xcode 16.4) type-check it quickly.
    var body: some View {
        VStack(spacing: 0) {
            header
            ModelsTabSwitcher(showChat: $app.modelsShowChat)
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
            if app.modelsShowChat {
                ChatModelsList()
            } else {
                modelList
            }
        }
        .background(Color.black.ignoresSafeArea())
        .sheet(item: $recommendedFor) { (model: ImportedModel) in
            RecommendedSheet(model: model)
                .environmentObject(models)
                .environmentObject(settingsStore)
                .environmentObject(app)
                .appSheetStyle(detents: [.medium, .large])
        }
        .overlay { importOverlay }
        .sheet(isPresented: $showAddModel) {
            AddModelSheet(chat: app.modelsShowChat,
                          onImportFile: {
                              showAddModel = false
                              DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { showImporter = true }
                          },
                          onClose: { showAddModel = false })
                .environmentObject(app)
                .environmentObject(models)
                .environmentObject(ChatModelStore.shared)
                .themedSheetStyle(detents: [.medium, .large])
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: importTypes,
                      allowsMultipleSelection: true) { (result: Result<[URL], Error>) in
            filesPicked(result)
        }
        .onChange(of: models.importMessages) { (_: [String], messages: [String]) in
            if !messages.isEmpty {
                PopupCenter.shared.notice("Import", message: messages.joined(separator: "\n\n"))
                models.importMessages = []
            }
        }
    }

    /// Image tab: four groups, one row each, closed by default (tap to open).
    private var modelList: some View {
        List {
            Section {
                ModelsGroupHeader(title: "Picture models", icon: "cube", count: models.models.count + 1,
                                  selected: models.selectedModel?.displayName ?? "Preview (no model)",
                                  open: openGroups.contains("models"), onTap: { toggleGroup("models") })
                    .modifier(CardListRow())
                if openGroups.contains("models") {
                    SDXLImportSizeRow().modifier(CardListRow())
                    PictureModelRows(onInfo: { (m: ImportedModel) in infoModel = m })
                }
            }
            Section {
                ModelsGroupHeader(title: "LoRAs", icon: "slider.horizontal.below.square.filled.and.square",
                                  count: models.loras.count, selected: loraSummary,
                                  open: openGroups.contains("loras"), onTap: { toggleGroup("loras") })
                    .modifier(CardListRow())
                if openGroups.contains("loras") {
                    LoRACompactRows(onInfo: { (l: ImportedLoRA) in infoLoRA = l })
                }
            }
            Section {
                ModelsGroupHeader(title: "Editing", icon: "wand.and.rays", count: EditingModels.shared.installed ? 1 : 0,
                                  selected: EditingModels.shared.installed ? "Inpaint Pro (on this iPhone)" : nil,
                                  open: openGroups.contains("editing"), onTap: { toggleGroup("editing") })
                    .modifier(CardListRow())
                if openGroups.contains("editing") { EditingSection(asRows: true) }
            }
            Section {
                ModelsGroupHeader(title: "Upscalers", icon: "arrow.up.left.and.arrow.down.right", count: models.upscalers.count,
                                  selected: models.activeUpscaler?.displayName,
                                  open: openGroups.contains("upscalers"), onTap: { toggleGroup("upscalers") })
                    .modifier(CardListRow())
                if openGroups.contains("upscalers") { UpscalersSection(asRows: true) }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .sheet(item: $infoModel) { (m: ImportedModel) in
            ModelInfoSheet(model: m, onClose: { infoModel = nil })
                .environmentObject(models)
                .environmentObject(generator)
                .environmentObject(settingsStore)
                .environmentObject(app)
                .themedSheetStyle(detents: [.medium, .large])
        }
        .sheet(item: $infoLoRA) { (l: ImportedLoRA) in
            LoRAInfoSheet(lora: l, onClose: { infoLoRA = nil })
                .environmentObject(models)
                .environmentObject(generator)
                .environmentObject(settingsStore)
                .environmentObject(app)
                .themedSheetStyle(detents: [.medium, .large])
        }
    }

    /// "2 on · detail-tweaker"
    private var loraSummary: String? {
        let on: [ImportedLoRA] = models.loras.filter { $0.enabled }
        guard !on.isEmpty else { return models.loras.isEmpty ? nil : "none on" }
        return "\(on.count) on · " + on.map { $0.displayName }.joined(separator: ", ")
    }

    private func toggleGroup(_ id: String) {
        if openGroups.contains(id) { openGroups.remove(id) } else { openGroups.insert(id) }
    }

    private var modelsSection: some View {
        Section {
            SDXLImportSizeRow()
                .modifier(CardListRow())
            if models.models.isEmpty {
                EmptyRow(icon: "cube.transparent",
                         text: "No models yet. Import an SD 1.5 or SDXL .safetensors checkpoint (Pony, Illustrious and NoobAI work too), or a Core ML model (.zip or folder).")
            }
            PreviewModelRow(selected: models.selectedModelID == nil)
                .modifier(CardListRow())
                .onTapGesture {
                    withAnimation(appSpring) { models.selectPreview() }
                    settingsStore.ensureSamplerSupported(by: .preview)
                }
            ForEach(models.models) { (model: ImportedModel) in
                modelRow(model)
            }
        } header: {
            Text("Base Models")
        }
    }

    private func modelRow(_ model: ImportedModel) -> some View {
        ModelCard(model: model, selected: models.selectedModelID == model.id,
                  onRecommended: { recommendedFor = model })
            .modifier(CardListRow())
            .contextMenu {
                Button { startRename(model) } label: { Label("Rename", systemImage: "pencil") }
                Button(role: .destructive) {
                    withAnimation { models.deleteModel(model) }
                } label: {
                    Label("Delete", systemImage: "trash")
                }
            }
            .tint(Color.primary)
            .onTapGesture {
                withAnimation(appSpring) { models.select(model) }
                settingsStore.ensureSamplerSupported(by: model.engine)
            }
            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                Button(role: .destructive) {
                    withAnimation { models.deleteModel(model) }
                } label: {
                    Label("Delete", systemImage: "trash")
                }
                Button { startRename(model) } label: { Label("Rename", systemImage: "pencil") }
                    .tint(.gray)
            }
    }

    /// Works / Partial first (sorted), then the ones this model can't use.
    private var usableLoRAs: [ImportedLoRA] {
        models.sortedLoRAs.filter { (l: ImportedLoRA) -> Bool in models.compatibility(l).isUsable }
    }

    private var incompatibleLoRAs: [ImportedLoRA] {
        models.sortedLoRAs.filter { (l: ImportedLoRA) -> Bool in !models.compatibility(l).isUsable }
    }

    private func loraRow(_ lora: ImportedLoRA) -> some View {
        LoRACard(lora: lora)
            .modifier(CardListRow())
            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                Button(role: .destructive) {
                    withAnimation { models.deleteLoRA(lora) }
                } label: {
                    Label("Delete", systemImage: "trash")
                }
            }
    }

    private var lorasSection: some View {
        Section {
            if models.loras.isEmpty {
                EmptyRow(icon: "slider.horizontal.below.square.filled.and.square",
                         text: "No LoRAs yet. Import an SD 1.5 or SDXL LoRA (.safetensors).")
            }
            ForEach(usableLoRAs) { (lora: ImportedLoRA) in
                loraRow(lora)
            }
            if !incompatibleLoRAs.isEmpty {
                IncompatibleHeaderRow(count: incompatibleLoRAs.count, expanded: showIncompatible) {
                    withAnimation(appSpring) { showIncompatible.toggle() }
                }
                .modifier(CardListRow())
                if showIncompatible {
                    ForEach(incompatibleLoRAs) { (lora: ImportedLoRA) in
                        loraRow(lora)
                    }
                }
            }
        } header: {
            Text("LoRAs")
        } footer: {
            Text("LoRAs work with MLX models only. Swipe left on a card to delete it.")
        }
    }

    @ViewBuilder
    private var importOverlay: some View {
        if models.isImporting {
            VStack(spacing: 12) {
                importProgressView
                Text(models.importStatus)
                    .font(.footnote)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.white)
                Text(models.importProgress == nil
                     ? "Big models can take a minute to copy."
                     : "Converting for MLX happens once. Keep the app open (about 1–3 minutes).")
                    .font(.caption)
                    .foregroundStyle(Color.white.opacity(0.6))
            }
            .padding(24)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .padding(40)
        }
    }

    @ViewBuilder
    private var importProgressView: some View {
        if let fraction = models.importProgress {
            ProgressView(value: fraction)
                .tint(Theme.accent)
                .frame(width: 200)
            Text("\(Int((fraction * 100).rounded()))%")
                .font(.footnote.monospacedDigit())
                .foregroundStyle(.white)
        } else {
            ProgressView().tint(Theme.accent)
        }
    }

    private func filesPicked(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            Task { await models.importFiles(urls) }
        case .failure(let error):
            models.importMessages = ["Couldn't open the file picker: \(error.localizedDescription)"]
        }
    }

    private func startRename(_ model: ImportedModel) {
        let id = model.id
        PopupCenter.shared.prompt("Rename model", message: "Shown on the model chip and in image info.",
                                  text: model.customName ?? model.displayName,
                                  secondaryTitle: "Use automatic name",
                                  onSecondary: { models.rename(id, to: "") }) { (name: String) in
            models.rename(id, to: name)
        }
    }

    private var header: some View {
        HStack {
            Text("Models")
                .font(.title2.weight(.bold))
                .foregroundStyle(.white)
            Spacer()
            AddModelPill { showAddModel = true }
                .disabled(models.isImporting)
            if isSheet {
                CircleIconButton(systemName: "xmark", size: 36) { dismiss() }
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, isSheet ? 20 : 8)
        .padding(.bottom, 4)
    }
}

struct EmptyRow: View {
    let icon: String
    let text: String
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 20))
                .foregroundStyle(.secondary)
            Text(text)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 6)
    }
}

/// Green "Works" / yellow "Partial" / red "Not compatible".
struct CompatibilityBadge: View {
    let compat: LoRACompatibility

    var body: some View {
        HStack(spacing: 4) {
            Circle().fill(compat.color).frame(width: 7, height: 7)
            Text(compat.title)
                .font(.system(size: 11, weight: .bold))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: true)
        }
        .foregroundStyle(compat.color)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Capsule().fill(compat.color.opacity(0.15)))
    }
}

/// Yellow "⚡ Speed" badge for Lightning / Hyper-SD / DMD2 / LCM / Turbo LoRAs.
struct SpeedBadge: View {
    let kind: SpeedLoRAKind
    /// The preset's steps ("Speed · 4 steps").
    var steps: Int? = nil

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "bolt.fill").font(.system(size: 9, weight: .bold))
            Text(steps.map { "Speed · \($0) steps" } ?? "Speed").font(.system(size: 10, weight: .bold))
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(Capsule().fill(Color(red: 1.0, green: 0.78, blue: 0.2).opacity(0.22)))
        .foregroundStyle(Color(red: 1.0, green: 0.82, blue: 0.3))
        .fixedSize()
        .accessibilityLabel("Speed LoRA (\(kind.label))")
    }
}
