import SwiftUI

/// "Edit & resend" in a picture's or video's Info (only for jobs made on a server after this update).
struct EditResendEntry: View {
    let picture: GalleryItem?
    let video: VideoItem?
    @State private var open = false

    private var key: String { video.map { "video-" + $0.id } ?? picture?.id ?? "" }
    private var job: SentJob? { SentJobStore.shared.job(for: key) }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ThemedPillButton(title: "Edit & resend", systemImage: "slider.horizontal.below.square.and.square.filled",
                             style: .gradient, height: 40) {
                Haptics.light()
                open = true
            }
            .disabled(job == nil)
            .opacity(job == nil ? 0.45 : 1)
            if job == nil {
                Text("Only for pictures and videos made on a server after this update.")
                    .font(.system(size: 11)).foregroundStyle(Theme.textTertiary)
            }
        }
        .sheet(isPresented: $open) {
            if let j = job {
                EditResendSheet(job: j, picture: picture, video: video, onClose: { open = false })
                    .themedSheetStyle(detents: [.large])
            }
        }
    }
}

/// Final positive and negative, every value of the job, or the raw workflow JSON; Send runs
/// exactly that job and saves the result next to the original.
struct EditResendSheet: View {
    let job: SentJob
    let picture: GalleryItem?
    let video: VideoItem?
    let onClose: () -> Void
    @StateObject private var runner: DevResend = DevResend()
    @State private var graphText: String = ""
    @State private var tab: String = "Fields"
    @State private var problems: [String]? = nil

    var body: some View {
        ThemedSheet(title: "Edit & resend", onClose: onClose) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    Text(job.kind.title).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                    ThemedSegmented(options: [(title: "Fields", value: "Fields"), (title: "Workflow JSON", value: "JSON")],
                                    selection: $tab)
                    if tab == "JSON" {
                        MonoEditor(text: $graphText, placeholder: "ComfyUI API JSON", height: 420)
                            .onChange(of: graphText) { (_: String, _: String) in problems = nil }
                    } else {
                        ResendFields(graphText: $graphText)
                    }
                    if let p = problems { ValidateResult(problems: p) }
                    ResendButtons(runner: runner, onValidate: validate, onSend: send)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 30)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .onAppear { if graphText.isEmpty { graphText = job.graphJSON } }
    }

    private func validate() {
        Haptics.light()
        problems = DevJobs.validate(graphText, kind: job.kind)
    }

    private func send() {
        Haptics.light()
        runner.send(graphText: graphText, job: job, picture: picture, video: video)
    }
}

/// Final positive / negative and every plain value of the graph, node by node.
struct ResendFields: View {
    @Binding var graphText: String

    private var graph: [String: Any]? { DevGraphEdit.parse(graphText) }

    var body: some View {
        if let g = graph {
            ResendPromptField(title: "Final positive", text: DevGraphEdit.text(g, link: "positive")) { (v: String) in
                if let t = DevGraphEdit.setText(graphText, link: "positive", value: v) { graphText = t }
            }
            ResendPromptField(title: "Final negative", text: DevGraphEdit.text(g, link: "negative")) { (v: String) in
                if let t = DevGraphEdit.setText(graphText, link: "negative", value: v) { graphText = t }
            }
            ForEach(DevGraphEdit.fields(g)) { (f: DevField) in
                ResendValueRow(field: f) { (v: String) in
                    if let t = DevGraphEdit.set(graphText, node: f.node, input: f.input, value: DevGraphEdit.typed(f, v)) {
                        graphText = t
                    }
                }
            }
        } else {
            Text("The workflow JSON isn't valid. Fix it in the Workflow JSON tab.")
                .font(Theme.caption).foregroundStyle(Theme.danger)
        }
    }
}

struct ResendPromptField: View {
    let title: String
    let text: String
    let onCommit: (String) -> Void
    @State private var value: String = ""
    @State private var loaded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.textSecondary)
            ThemedTextField(placeholder: "(empty)", text: $value, multiline: true, maxLines: 12)
                .onChange(of: value) { (_: String, v: String) in if loaded { onCommit(v) } }
        }
        .onAppear {
            value = text
            DispatchQueue.main.async { loaded = true }
        }
    }
}

/// "6 · KSampler · steps  [ 28 ]"
struct ResendValueRow: View {
    let field: DevField
    let onCommit: (String) -> Void
    @State private var value: String = ""
    @State private var loaded = false

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(field.input).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.textPrimary)
                Text(field.node + " · " + field.nodeClass).font(.system(size: 10)).foregroundStyle(Theme.textTertiary)
            }
            .frame(width: 130, alignment: .leading)
            TextField("", text: $value)
                .font(.system(size: 13, design: .monospaced))
                .foregroundStyle(Theme.textPrimary)
                .tint(Theme.accent)
                .keyboardType(field.isNumber ? .numbersAndPunctuation : .default)
                .autocorrectionDisabled(true)
                .textInputAutocapitalization(.never)
                .padding(.horizontal, 10)
                .frame(height: 36)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.07)))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Theme.border, lineWidth: 1))
                .onChange(of: value) { (_: String, v: String) in if loaded { onCommit(v) } }
        }
        .onAppear {
            value = field.value
            DispatchQueue.main.async { loaded = true }
        }
    }
}

struct ResendButtons: View {
    @ObservedObject var runner: DevResend
    let onValidate: () -> Void
    let onSend: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                ThemedPillButton(title: "Validate", systemImage: "checkmark.seal", style: .glass, height: 44, action: onValidate)
                if runner.busy {
                    ThemedPillButton(title: "Stop", systemImage: "stop.fill", style: .glass, height: 44) { runner.cancel() }
                } else {
                    ThemedPillButton(title: "Send", systemImage: "paperplane.fill", style: .gradient, height: 44, action: onSend)
                }
            }
            if !runner.status.isEmpty {
                Text(runner.status).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
