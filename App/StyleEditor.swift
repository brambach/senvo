import SwiftUI

/// Keep proposed changes local until Save. The caller binds the sheet to a
/// fixed account and supplies only that account's own sent message bodies.
struct StyleEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Binding private var style: WritingStyle
    @State private var proposal: WritingStyle
    @State private var example = ""
    @State private var includeSent = false
    @State private var confirmReset = false
    @State private var feedback = ""
    @State private var analyzing = false
    private let samples: [String]
    private let account: String?

    init(style: Binding<WritingStyle>, samples: [String], account: String? = nil) {
        _style = style
        _proposal = State(initialValue: style.wrappedValue)
        self.samples = Array(samples.prefix(100))
        self.account = account
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if let account {
                        LabeledContent("From", value: account)
                    }
                    Picker("Tone", selection: $proposal.tone) {
                        ForEach(WritingStyle.Tone.allCases, id: \.self) { tone in
                            Text(tone.rawValue).tag(tone)
                        }
                    }
                    Text(proposal.summary)
                        .foregroundStyle(.secondary)
                } header: {
                    Text("This account")
                }

                Section {
                    Text(proposal.preview)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                        .padding(.vertical, 6)
                } header: {
                    Text("Example reply")
                } footer: {
                    Text("A preview of your settings using a fictional meeting invitation.")
                }

                Section {
                    if !samples.isEmpty {
                        Toggle("Include recent sent mail (up to \(samples.count))", isOn: $includeSent)
                    }
                    TextField("Paste a reply you wrote", text: $example, axis: .vertical)
                        .lineLimit(3...7)
                        .autocorrectionDisabled()
                    Button {
                        analyze()
                    } label: {
                        Label(analyzing ? "Analyzing…" : "Analyze on this device", systemImage: "waveform")
                    }
                    .disabled(analyzing || (!includeSent && example.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
                    if !feedback.isEmpty {
                        Text(feedback).font(.callout).foregroundStyle(.secondary)
                    }
                } header: {
                    Text("Learn from your writing")
                } footer: {
                    Text("Analysis replaces previous patterns. Only counts of English writing habits are saved, including greetings, length and punctuation. Examples stay out of your style profile and drafting prompts.")
                }

                Section {
                    Button("Reset this account’s style", role: .destructive) { confirmReset = true }
                        .disabled(proposal == WritingStyle() && example.isEmpty && !includeSent)
                        .confirmationDialog("Reset this account’s style?", isPresented: $confirmReset, titleVisibility: .visible) {
                            Button("Reset style", role: .destructive) {
                                proposal = WritingStyle()
                                example = ""
                                includeSent = false
                                feedback = ""
                            }
                        } message: {
                            Text("Save to remove this account’s learned patterns and restore its natural tone. Your mail stays unchanged.")
                        }
                }
            }
            .formStyle(.grouped)
            .disabled(analyzing)
            .navigationTitle("Writing style")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        style = proposal
                        dismiss()
                    }
                    .disabled(analyzing)
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 480, idealWidth: 520, minHeight: 520, idealHeight: 640)
        #endif
    }

    private func analyze() {
        let pasted = example.trimmingCharacters(in: .whitespacesAndNewlines)
        let selected = (pasted.isEmpty ? [] : [pasted]) + (includeSent ? samples : [])
        let previous = proposal
        analyzing = true
        feedback = ""
        Task {
            let learned = await Task.detached(priority: .userInitiated) {
                var result = WritingStyle()
                result.tone = previous.tone
                result.learn(from: selected)
                return result
            }.value
            analyzing = false
            guard learned.sampleCount > 0 else {
                feedback = "No reply text found. Try pasting a message without quoted mail."
                return
            }
            proposal = learned
            example = ""
            includeSent = false
            feedback = "Preview updated. Save to use this style for this account."
        }
    }
}
