import SwiftUI

/// Small "!" button on every LoRA row (pictures and videos).
struct LoRAInfoButton: View {
    let file: String
    let worksWith: String
    var trigger: String? = nil
    var strength: Double? = nil
    @State private var open = false

    var body: some View {
        Button(action: { Haptics.light(); open = true }) {
            Image(systemName: "exclamationmark.circle")
                .font(.system(size: 15))
                .foregroundStyle(Theme.textSecondary)
                .frame(width: 30, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("About this LoRA")
        .sheet(isPresented: $open) {
            ThemedSheet(title: LoRAInfoStore.humanName(file), onClose: { open = false }) {
                ScrollView {
                    LoRAInfoCard(file: file, worksWith: worksWith, trigger: trigger, strength: strength)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 24)
                }
            }
            .themedSheetStyle(detents: [.medium])
        }
    }
}

/// What it does · How to use it · Works with (filled from the web once, then cached).
struct LoRAInfoCard: View {
    let file: String
    let worksWith: String
    var trigger: String? = nil
    var strength: Double? = nil
    @ObservedObject private var store: LoRAInfoStore = LoRAInfoStore.shared

    private var info: LoRAInfo? { store.info(file) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let i = info {
                LoRAInfoLine(icon: "sparkles", title: "What it does", text: i.does)
                LoRAInfoLine(icon: "text.cursor", title: "How to use it", text: howTo(i))
                LoRAInfoLine(icon: "cube", title: "Works with", text: i.worksWith.isEmpty ? worksWith : i.worksWith)
                HStack {
                    Text(i.source).font(.system(size: 11)).foregroundStyle(Theme.textTertiary)
                    Spacer(minLength: 6)
                    SmallGlassPill(title: "Look up again") {
                        store.refresh(file: file, fallbackWorksWith: worksWith, knownTrigger: trigger, knownStrength: strength)
                    }
                }
            } else {
                HStack(spacing: 8) {
                    ProgressView().tint(Theme.accent)
                    Text("Reading the LoRA's page…").font(Theme.caption).foregroundStyle(Theme.textSecondary)
                }
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Theme.surface))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Theme.border, lineWidth: 1))
        .onAppear {
            store.load(file: file, fallbackWorksWith: worksWith, knownTrigger: trigger, knownStrength: strength)
        }
    }

    private func howTo(_ i: LoRAInfo) -> String {
        var parts: [String] = []
        if let t = i.trigger, !t.isEmpty { parts.append("Trigger word: " + t) } else { parts.append("No trigger word needed") }
        parts.append("Strength: " + (i.strength ?? "0.8 (a good start)"))
        return parts.joined(separator: " · ")
    }
}

struct LoRAInfoLine: View {
    let icon: String
    let title: String
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon).font(.system(size: 14)).foregroundStyle(Theme.accentGradient).frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.textSecondary)
                Text(text).font(.system(size: 14)).foregroundStyle(Theme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
    }
}

/// A phone LoRA's "!" sheet: the info card, then its full controls (on / off, weight).
struct LoRAInfoSheet: View {
    let lora: ImportedLoRA
    let onClose: () -> Void

    var body: some View {
        ThemedSheet(title: lora.displayName, onClose: onClose) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    LoRAInfoCard(file: lora.relativePath, worksWith: lora.familyValue.displayName,
                                 trigger: (lora.triggerWords ?? []).first, strength: lora.weight)
                    LoRACard(lora: lora, showInfo: false)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
            }
        }
    }
}
