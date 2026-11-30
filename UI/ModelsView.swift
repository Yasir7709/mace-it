import SwiftUI
import UniformTypeIdentifiers

/// Models & LoRAs: import, select, delete, LoRA toggles and weights.
struct ModelsView: View {
    /// True when shown as a sheet from the menu button (adds a Done button).
    var isSheet: Bool = false

    @EnvironmentObject private var models: ModelStore
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var app: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var showImporter = false
    @State private var showMessages = false
    @State private var renaming: ImportedModel?
    @State private var recommendedFor: ImportedModel?
    @State private var renameText: String = ""

    /// .safetensors, .zip, .mlmodelc / .mlpackage (folders) and plain files.
    private var importTypes: [UTType] {
        var types: [UTType] = [.zip, .folder, .package, .data]
        if let t = UTType(filenameExtension: "safetensors") { types.insert(t, at: 0) }
        if let t = UTType(filenameExtension: "mlpackage") { types.append(t) }
        if let t = UTType(filenameExtension: "mlmodelc") { types.append(t) }
        return types
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            List {
                Section {
                    SDXLImportSizeRow()
                    if models.models.isEmpty {
                        EmptyRow(icon: "cube.transparent",
                                 text: "No models yet. Import an SD 1.5 or SDXL .safetensors checkpoint (Pony, Illustrious and NoobAI work too), or a Core ML model (.zip or folder).")
                    }
                    PreviewModelRow(selected: models.selectedModelID == nil)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            withAnimation(appSpring) { models.selectPreview() }
                            settingsStore.ensureSamplerSupported(by: .preview)
                        }
                    ForEach(models.models) { model in
                        ModelCard(model: model, selected: models.selectedModelID == model.id,
                                  onRecommended: { recommendedFor = model })
                            .contentShape(Rectangle())
                            .contextMenu {
                                Button {
                                    startRename(model)
                                } label: {
                                    Label("Rename", systemImage: "pencil")
                                }
                                Button(role: .destructive) {
                                    withAnimation { models.deleteModel(model) }
                                } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                            }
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
                                Button {
                                    startRename(model)
                                } label: {
                                    Label("Rename", systemImage: "pencil")
                                }
                                .tint(.gray)
                            }
                    }
                } header: {
                    Text("Base Models")
                }

                Section {
                    if models.loras.isEmpty {
                        EmptyRow(icon: "slider.horizontal.below.square.filled.and.square",
                                 text: "No LoRAs yet. Import an SD 1.5 or SDXL LoRA (.safetensors).")
                    }
                    ForEach(models.sortedLoRAs) { lora in
                        LoRACard(lora: lora)
                            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                Button(role: .destructive) {
                                    withAnimation { models.deleteLoRA(lora) }
                                } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                            }
                    }
                } header: {
                    Text("LoRAs")
                } footer: {
                    Text("LoRAs work with MLX models only. Swipe left on a card to delete it.")
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .alert("Rename model", isPresented: Binding(
                get: { renaming != nil },
                set: { if !$0 { renaming = nil } }
            )) {
                TextField("Name", text: $renameText)
                Button("Save") {
                    if let model = renaming { models.rename(model.id, to: renameText) }
                    renaming = nil
                }
                Button("Use automatic name") {
                    if let model = renaming { models.rename(model.id, to: "") }
                    renaming = nil
                }
                Button("Cancel", role: .cancel) { renaming = nil }
            } message: {
                Text("Shown on the model chip and in image info.")
            }
        }
        .background(Color.black.ignoresSafeArea())
        .sheet(item: $recommendedFor) { model in
            RecommendedSheet(model: model)
                .environmentObject(models)
                .environmentObject(settingsStore)
                .environmentObject(app)
                .appSheetStyle(detents: [.medium, .large])
        }
        .overlay {
            if models.isImporting {
                VStack(spacing: 12) {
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
        .fileImporter(isPresented: $showImporter, allowedContentTypes: importTypes,
                      allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls):
                Task { await models.importFiles(urls) }
            case .failure(let error):
                models.importMessages = ["Couldn't open the file picker: \(error.localizedDescription)"]
            }
        }
        .onChange(of: models.importMessages) { _, messages in
            showMessages = !messages.isEmpty
        }
        .alert("Import", isPresented: $showMessages) {
            Button("OK") { models.importMessages = [] }
        } message: {
            Text(models.importMessages.joined(separator: "\n\n"))
        }
    }

    private func startRename(_ model: ImportedModel) {
        renameText = model.customName ?? model.displayName
        renaming = model
    }

    private var header: some View {
        HStack {
            Text("Models & LoRAs")
                .font(.title2.weight(.bold))
                .foregroundStyle(.white)
            Spacer()
            Button {
                showImporter = true
            } label: {
                Label("Import File", systemImage: "square.and.arrow.down")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(Capsule().fill(Color.white))
            }
            .buttonStyle(PressableStyle())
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

struct ModelCard: View {
    let model: ImportedModel
    let selected: Bool
    var onRecommended: (() -> Void)? = nil
    @EnvironmentObject private var models: ModelStore

    var body: some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(LinearGradient(colors: [Color.purple.opacity(0.7), Color.blue.opacity(0.6)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: 44, height: 44)
                .overlay(Image(systemName: "cube.fill").foregroundStyle(.white))

            VStack(alignment: .leading, spacing: 5) {
                Text(model.displayName)
                    .font(.system(size: 15, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(model.name)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                HStack(spacing: 6) {
                    EngineBadge(engine: model.engine)
                    Text(model.isSDXL ? model.familyLabel + (model.architecture.contains("Inpainting") ? " Inpainting" : "") : model.architecture)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if let q = model.quantLabel {
                        Text(q)
                            .font(.system(size: 10, weight: .semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Theme.fillStrong))
                            .foregroundStyle(Theme.textSecondary)
                            .lineLimit(1)
                            .fixedSize()
                    }
                    Text("· \(AppPaths.formatBytes(model.sizeBytes))")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize()
                }
                if let locked = model.lockedSize {
                    Text(model.canEditPictures
                         ? "\(locked.width)×\(locked.height) only · Edit Picture supported"
                         : "\(locked.width)×\(locked.height) only · no Edit Picture (no VAEEncoder)")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                if model.engine != .preview, let open = onRecommended {
                    Button(action: open) {
                        Label(model.recommended == nil ? "Recommended settings" : "Recommended settings · saved",
                              systemImage: "slider.horizontal.3")
                            .font(.system(size: 12, weight: .medium))
                            .padding(.horizontal, 10)
                            .frame(height: 28)
                            .background(Capsule().fill(Theme.fillStrong))
                            .foregroundStyle(Theme.textPrimary)
                    }
                    .buttonStyle(.plain)
                }
                if let summary = models.loraSummary(for: model) {
                    Text(summary)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                if model.engine == .mlx {
                    if model.needsConversion {
                        Button {
                            Task { await models.convert(model) }
                        } label: {
                            Label("Convert for MLX", systemImage: "arrow.triangle.2.circlepath")
                                .font(.system(size: 12, weight: .semibold))
                        }
                        .buttonStyle(.bordered)
                        .tint(Theme.accent)
                        .disabled(models.isImporting)
                        Text("Imported before Phase 3: convert once to use it.")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    } else {
                        Text(model.isSDXL
                             ? "Best at about 1024×1024 · Edit Picture supported · about 1–3 min per image"
                             : "Any size (multiples of 64) · Edit Picture supported")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            Spacer()
            if selected {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 22))
                    .foregroundStyle(.white)
                    .transition(.scale.combined(with: .opacity))
            } else {
                Image(systemName: "circle")
                    .font(.system(size: 22))
                    .foregroundStyle(Color.white.opacity(0.25))
            }
        }
        .padding(.vertical, 4)
    }
}

struct LoRACard: View {
    let lora: ImportedLoRA
    @EnvironmentObject private var models: ModelStore
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var generator: GenerationController
    @EnvironmentObject private var settingsStore: SettingsStore
    @State private var weight: Double = 0.8
    @State private var renaming = false
    @State private var newName = ""

    private var compat: LoRACompatibility { models.compatibility(lora) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(lora.displayName)
                        .font(.system(size: 15, weight: .semibold))
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        CompatibilityBadge(compat: compat)
                        if let sp = lora.speed { SpeedBadge(kind: sp.kind) }
                        Text("\(lora.familyValue.displayName) LoRA · \(AppPaths.formatBytes(lora.sizeBytes))")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    if let sp = lora.speed, compat.isUsable {
                        if FastSettings.isUsing(lora) && lora.enabled {
                            Text("Fast settings in use (\(sp.summary)). Turn the LoRA off to get your previous settings back.")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        } else {
                            Button {
                                Haptics.light()
                                FastSettings.use(lora, settings: settingsStore, models: models)
                                weight = sp.weight
                                app.showToast("Fast settings: \(sp.summary)")
                            } label: {
                                Label("Use fast settings · \(sp.summary)", systemImage: "bolt.fill")
                                    .font(.system(size: 12, weight: .semibold))
                                    .lineLimit(1)
                                    .padding(.horizontal, 10)
                                    .frame(height: 28)
                                    .background(Capsule().fill(Theme.accentGradient).opacity(0.85))
                                    .foregroundStyle(.white)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    if let t = lora.layersTotal, t > 0 {
                        let m = lora.layersMatched ?? 0
                        let low = Double(m) / Double(t) < 0.9
                        Text(low ? "Applies \(m) of \(t) layers — some parts of this LoRA can't be used"
                                 : "Applies \(m) of \(t) layers")
                            .font(.system(size: 11))
                            .foregroundStyle(low ? Color(red: 1, green: 0.8, blue: 0.3) : Color.secondary)
                    }
                    if case .incompatible(let reason) = compat {
                        Text(reason)
                            .font(.system(size: 11))
                            .foregroundStyle(Color(red: 1, green: 0.45, blue: 0.45))
                    }
                }
                Spacer()
                Toggle("Enabled", isOn: Binding(
                    get: { lora.enabled && compat.isUsable },
                    set: { models.setLoRAEnabled(lora.id, $0) }
                ))
                .labelsHidden()
                .disabled(!compat.isUsable)
                .overlay {
                    if !compat.isUsable {
                        // Tapping a disabled switch explains why.
                        Color.clear.contentShape(Rectangle()).onTapGesture {
                            app.showToast("\(lora.displayName): \(compat.detail)")
                        }
                    }
                }
            }
            HStack(spacing: 10) {
                Text("Weight")
                    .font(.system(size: 12, weight: .semibold))
                Slider(value: $weight, in: -1.0...2.0, step: 0.05) { editing in
                    if !editing { models.setLoRAWeight(lora.id, weight) }
                }
                .tint(Theme.accent)
                Text(String(format: "%.2f", weight))
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .frame(width: 40, alignment: .trailing)
            }
            .opacity(lora.enabled && compat.isUsable ? 1 : 0.45)
            .disabled(!compat.isUsable)

            if let words = lora.triggerWords, !words.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Trigger words · tap to add to the prompt")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(words, id: \.self) { word in
                                Button {
                                    addToPrompt(word)
                                } label: {
                                    Text(word)
                                        .font(.system(size: 12, weight: .medium))
                                        .lineLimit(1)
                                        .padding(.horizontal, 10)
                                        .frame(height: 30)
                                        .background(Capsule().fill(Color.white.opacity(0.1)))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }

            HStack(spacing: 8) {
                Button {
                    generator.testLoRA(lora, model: models.selectedModel, settings: settingsStore.settings, prompt: app.prompt)
                } label: {
                    Label("Test LoRA", systemImage: "checkmark.seal")
                        .font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 10)
                        .frame(height: 30)
                        .background(Capsule().fill(Color.white.opacity(0.1)))
                }
                .buttonStyle(.plain)
                .disabled(!compat.isUsable || generator.isGenerating)
                Button {
                    newName = lora.displayName
                    renaming = true
                } label: {
                    Label("Rename", systemImage: "pencil")
                        .font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 10)
                        .frame(height: 30)
                        .background(Capsule().fill(Color.white.opacity(0.1)))
                }
                .buttonStyle(.plain)
            }
            if let result = generator.loraTestResults[lora.id] {
                Text(result)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
        .opacity(compat.isUsable ? 1 : 0.6)
        .onAppear { weight = lora.weight }
        .onChange(of: lora.weight) { _, w in weight = w }
        .alert("Rename LoRA", isPresented: $renaming) {
            TextField("Name", text: $newName)
            Button("Save") { models.renameLoRA(lora.id, to: newName) }
            Button("Use file name") { models.renameLoRA(lora.id, to: "") }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("File: \(lora.name)")
        }
    }

    private func addToPrompt(_ word: String) {
        let current = app.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if current.lowercased().contains(word.lowercased()) {
            app.showToast("“\(word)” is already in the prompt")
            return
        }
        app.prompt = current.isEmpty ? word : current + ", " + word
        app.showToast("Added “\(word)” to the prompt")
        if !lora.enabled && compat.isUsable { models.setLoRAEnabled(lora.id, true) }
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
        }
        .foregroundStyle(compat.color)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Capsule().fill(compat.color.opacity(0.15)))
    }
}

/// The built-in Preview engine (fake test images), kept as a fallback.
struct PreviewModelRow: View {
    let selected: Bool

    var body: some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.white.opacity(0.08))
                .frame(width: 44, height: 44)
                .overlay(Image(systemName: "sparkles").font(.system(size: 17, weight: .light)).foregroundStyle(.white))
            VStack(alignment: .leading, spacing: 5) {
                Text("Preview")
                    .font(.system(size: 15, weight: .semibold))
                HStack(spacing: 6) {
                    EngineBadge(engine: .preview)
                    Text("Test images, no model needed")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 22))
                .foregroundStyle(selected ? Color.white : Color.white.opacity(0.25))
        }
        .padding(.vertical, 4)
    }
}

/// How big new SDXL conversions are: Automatic, Balanced (8-bit) or Small (4-bit).
struct SDXLImportSizeRow: View {
    @AppStorage(SDXLConverter.choiceKey) private var choice: String = "auto"

    private var autoBits: Int { SDXLConverter.defaultBits() }

    private var label: String {
        switch choice {
        case "8": return "Balanced (8-bit)"
        case "4": return "Small (4-bit)"
        default: return "Automatic · \(autoBits == 4 ? "Small (4-bit)" : "Balanced (8-bit)")"
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "square.stack.3d.down.right")
                .font(.system(size: 16))
                .foregroundStyle(Theme.textSecondary)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text("SDXL import size")
                    .font(.system(size: 14, weight: .medium))
                Text("Used when an SDXL file is converted. Small ≈ 3 GB and needs less memory; Balanced ≈ 4.4 GB, a little better quality.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 6)
            Menu {
                Picker("SDXL import size", selection: $choice) {
                    Text("Automatic (\(autoBits == 4 ? "4-bit" : "8-bit") on this phone)").tag("auto")
                    Text("Balanced (8-bit)").tag("8")
                    Text("Small (4-bit)").tag("4")
                }
            } label: {
                Text(label)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                    .padding(.horizontal, 10)
                    .frame(height: 28)
                    .background(Capsule().fill(Theme.fillStrong))
                    .foregroundStyle(Theme.textPrimary)
            }
        }
        .padding(.vertical, 4)
    }
}

/// Yellow "⚡ Speed" badge for Lightning / Hyper-SD / DMD2 / LCM / Turbo LoRAs.
struct SpeedBadge: View {
    let kind: SpeedLoRAKind

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "bolt.fill").font(.system(size: 9, weight: .bold))
            Text("Speed").font(.system(size: 10, weight: .bold))
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(Capsule().fill(Color(red: 1.0, green: 0.78, blue: 0.2).opacity(0.22)))
        .foregroundStyle(Color(red: 1.0, green: 0.82, blue: 0.3))
        .fixedSize()
        .accessibilityLabel("Speed LoRA (\(kind.label))")
    }
}
