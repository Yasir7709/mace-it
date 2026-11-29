import SwiftUI

/// Quick LoRA controls opened from the LoRA chip above the composer:
/// enable toggles, weight sliders and trigger words for every imported LoRA.
struct LoRAQuickSheet: View {
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var models: ModelStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if models.activeEngine != .mlx {
                    Section {
                        Label("LoRAs work with MLX models only (single-file .safetensors checkpoints). Select an MLX model to use them.",
                              systemImage: "info.circle")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                if models.loras.isEmpty {
                    Section {
                        Text("No LoRAs yet. Import SD 1.5 LoRA .safetensors files in Models › Import File.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Button {
                            dismiss()
                            app.showModelsSheet = true
                        } label: {
                            Label("Open Models & LoRAs", systemImage: "square.stack.3d.up")
                        }
                    }
                } else {
                    Section {
                        ForEach(models.sortedLoRAs) { lora in
                            LoRACard(lora: lora)
                        }
                    } footer: {
                        Text("Weights from -1.0 to 2.0 (0.8 is a good start). Several LoRAs can be on at once. Changing them takes a few seconds before the next image.")
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .navigationTitle("LoRAs")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
        }
    }
}
