import SwiftUI
import UniformTypeIdentifiers

struct Composer: View {
    let s: Session
    let d: Desk
    let draft: MailDraft
    @State private var recipient: String
    @State private var copies: String
    @State private var expanded: Bool
    var readingFile: Bool { s.importingDraftID == draft.id }
    @Environment(\.accessibilityReduceMotion) var reduce
    init(s: Session, d: Desk, draft: MailDraft) {
        self.s = s
        self.d = d
        self.draft = draft
        _recipient = State(initialValue: draft.to.joined(separator: ", "))
        _copies = State(initialValue: draft.cc.joined(separator: ", "))
        _expanded = State(initialValue: draft.threadID == nil || draft.needsIdentity || draft.to.isEmpty)
    }

    var body: some View {
        @Bindable var session = s
        VStack(alignment: .leading, spacing: 10) {
            if s.phase == .idle {
                editor
            } else {
                capture
            }
        }
        .padding(14)
        .background {
            if s.phase == .recording || s.phase == .preparing || s.phase == .finishing {
                RoundedRectangle(cornerRadius: 23).fill(Color(red: 0.10, green: 0.16, blue: 0.17).opacity(0.97))
            } else {
                Color.clear.glassEffect(.regular, in: .rect(cornerRadius: 23))
            }
        }
        .overlay(RoundedRectangle(cornerRadius: 23).stroke(.white.opacity(0.25), lineWidth: 0.75).allowsHitTesting(false))
        .fileImporter(isPresented: $session.choosingFile, allowedContentTypes: [.data]) { result in
            switch result {
            case .success(let url):
                guard s.importingDraftID == nil, d.editingID == draft.id, s.phase == .idle else { return }
                s.importingDraftID = draft.id
                Task { await attach(url) }
            case .failure(let error): d.report(error)
            }
        }
    }
    @ViewBuilder var editor: some View {
        if draft.deliveryPending {
            Label("Delivery unconfirmed", systemImage: "exclamationmark.triangle").font(.headline)
            Text("Check Gmail Sent. Senvo will not send a second copy.").font(.callout)
            Text(draft.body).lineLimit(3).textSelection(.enabled)
            Button("Check Sent") { Task { await d.reconcile() } }
        } else {
            if draft.needsNewParent(in: d.state) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("The original reply target changed. Check the conversation and recipients.").font(.caption)
                    if let latest = d.thread?.latest, latest.messageID != nil {
                        Button("Use latest message and keep recipients") {
                            d.updateParent(of: draft, to: latest)
                            expanded = true
                        }
                    } else {
                        Button("Continue as a new message") { d.detach(draft); expanded = true }
                    }
                }.disabled(d.accountWork.contains(draft.account))
            }
            Button { expanded.toggle() } label: {
                HStack {
                    Text("From").foregroundStyle(.secondary)
                    Text(draft.from).lineLimit(1).truncationMode(.middle)
                    if d.owner?.demo == true { Text("Demo").foregroundStyle(.secondary) }
                    Spacer()
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                }.font(.callout)
            }.buttonStyle(.plain)
            if expanded {
                addressing
            } else {
                Text("To " + (draft.to + draft.cc).joined(separator: ", ")).font(.callout)
                    .foregroundStyle(.secondary).lineLimit(2)
            }
            Divider()
            TextEditor(text: Binding(get: { d.editingID == draft.id ? d.draft?.body ?? draft.body : draft.body }, set: { value in d.edit(draftID: draft.id) { $0.body = value } }))
                .scrollContentBackground(.hidden).font(.body).frame(minHeight: 60, idealHeight: 104, maxHeight: d.thread == nil ? 335 : 145)
                .accessibilityLabel("Message body").accessibilityIdentifier("composer.body")
            if !draft.attachments.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach(draft.attachments) { file in
                            Button {
                                d.edit(draftID: draft.id) { $0.attachments.removeAll { $0.id == file.id } }
                            } label: { Label(file.filename, systemImage: "xmark.circle") }.help("Remove attachment")
                        }
                    }
                }.fixedSize(horizontal: false, vertical: true)
            }
            if let t = d.thread {
                ForEach(d.proposal) { action in
                    HStack {
                        Label(action.rawValue + " this thread?", systemImage: action.icon).font(.callout)
                        Spacer()
                        Button("Skip") { d.proposal.removeAll { $0 == action } }.buttonStyle(.plain)
                        Button(action.rawValue) {
                            let change = Change(key: t.id, action: action, add: action.adds)
                            Task { await d.perform(change) }
                        }.buttonStyle(.borderedProminent).disabled(d.accountWork.contains(t.account))
                    }.padding(8).background(.thinMaterial, in: .rect(cornerRadius: 12))
                }
            }
            HStack(spacing: 10) {
                Button { s.begin(voice: true) } label: {
                    Label(draft.body.isEmpty ? "Speak" : "Revise", systemImage: "waveform")
                }.buttonStyle(.glass).disabled(draft.needsIdentity)
                Menu {
                    Button("Type instruction") { s.begin(voice: false) }
                    if d.previousBody != nil { Button("Undo rewrite") { d.undoWriting() } }
                    if d.owner?.demo == true && d.thread?.gmailID == "demo-0" && draft.body.isEmpty {
                        Button("Try sample instruction") { s.playSample() }
                    }
                    Button("Discard draft", role: .destructive) { s.panel = .removeDraft }
                } label: { Image(systemName: "ellipsis.circle").padding(3) }.menuIndicator(.hidden).fixedSize()
                Spacer()
                if readingFile { ProgressView().controlSize(.small) }
                else {
                    Button { s.choosingFile = true } label: { Image(systemName: "paperclip") }
                        .buttonStyle(.plain).accessibilityLabel("Add attachment")
                }
                Button { s.showSend() } label: { Label("Send", systemImage: "paperplane.fill") }
                    .buttonStyle(.glassProminent)
                    .accessibilityIdentifier("composer.review")
                    .disabled(readingFile || draft.needsIdentity || draft.needsNewParent(in: d.state) || d.accountWork.contains(draft.account))
            }
        }
    }

    @ViewBuilder var addressing: some View {
        if let a = d.owner, a.identities.count > 1 || draft.needsIdentity || !a.identities.contains(draft.from) {
            Menu {
                ForEach(a.identities, id: \.self) { address in
                    Button(address) { d.edit(draftID: draft.id) { $0.from = address; $0.needsIdentity = false } }
                }
            } label: {
                Text(draft.needsIdentity ? "Choose a sending identity" : "Change sender")
            }
        }
        Group {
            TextField("To · separate addresses with commas", text: Binding(get: { recipient }, set: { text in
                recipient = text
                d.edit(draftID: draft.id) { $0.to = MailDraft.addresses(text) }
            }))
            TextField("Cc", text: Binding(get: { copies }, set: { text in
                copies = text
                d.edit(draftID: draft.id) { $0.cc = MailDraft.addresses(text) }
            }))
            if draft.threadID == nil {
                TextField("Subject", text: Binding(get: { draft.subject }, set: { text in d.edit(draftID: draft.id) { $0.subject = text } }))
            }
        }
        .autocorrectionDisabled()
        #if os(iOS)
        .textInputAutocapitalization(.never)
        #endif
        .textFieldStyle(.roundedBorder)
    }

    @ViewBuilder var capture: some View {
        switch s.phase {
        case .recording, .preparing, .finishing:
            VStack(alignment: .leading, spacing: 10) {
                Text(draft.from + " → " + draft.to.joined(separator: ", ")).font(.caption).lineLimit(2)
                Divider().overlay(.white.opacity(0.22))
                HStack {
                    if s.phase == .recording {
                        Circle().fill(Color.orange).frame(width: 9, height: 9)
                        Text("Listening").fontWeight(.medium)
                        Text(s.started, style: .timer).monospacedDigit()
                    } else {
                        ProgressView().controlSize(.small)
                        Text(s.phase == .preparing ? "Starting…" : "Transcribing…")
                    }
                    Spacer()
                    Label("On device", systemImage: "lock").font(.caption)
                }
                VoiceWave(active: s.phase == .recording && !reduce)
                    .frame(height: 38).accessibilityHidden(true)
                Text(s.instruction.isEmpty ? "Say what you want to write…" : s.instruction)
                    .lineLimit(4).truncationMode(.head)
                HStack {
                    Button("Cancel") { s.abort() }.buttonStyle(.plain)
                    Spacer()
                    if s.phase == .recording {
                        Button(s.holding ? "Release V to draft" : "Done") { s.finish() }
                            .buttonStyle(.borderedProminent)
                    }
                }
            }.foregroundStyle(.white)
        case .typed:
            Text("What should the reply say?").font(.headline)
            if let reason = s.lastError { Text(reason).font(.caption).foregroundStyle(.secondary) }
            TextField("Write an instruction", text: Binding(get: { s.instruction }, set: { s.instruction = $0 }), axis: .vertical)
                .lineLimit(2...4).textFieldStyle(.roundedBorder)
            HStack {
                Button("Cancel") { s.abort() }
                Spacer()
                Button("Use as text") { s.write(verbatim: true) }.disabled(s.instruction.isEmpty)
                Button("Draft") { s.submit() }.buttonStyle(.borderedProminent).disabled(s.instruction.isEmpty)
            }
        case .consent:
            Text("Use \(s.cloud?.rawValue ?? "cloud AI") once?").font(.headline)
            Text("Only the instruction below goes to the provider. It may contain private details. Audio, addresses and email content are not added.").font(.caption)
            ScrollView { Text(s.instruction).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                .frame(maxHeight: 92)
            if s.cloud == .chatGPT {
                HStack {
                    Text("Using ChatGPT plan")
                    Link("Manage usage", destination: URL(string: "https://chatgpt.com/settings/usage")!)
                }.font(.caption)
            }
            HStack {
                Button("Cancel") { s.abort() }
                Spacer()
                Button("Keep local") { s.write() }
                Button("Allow once") { if let provider = s.cloud { s.write(using: provider) } }.buttonStyle(.borderedProminent)
            }
        case .writing:
            HStack {
                ProgressView().controlSize(.small)
                Text("Writing a draft…")
                Spacer()
                Button("Cancel") { s.abort() }
            }
        case .idle: EmptyView()
        }
    }

    private func attach(_ url: URL) async {
        let id = draft.id
        let allowed = 15_000_000 - draft.attachments.reduce(0) { $0 + $1.size }
        defer { if s.importingDraftID == id { s.importingDraftID = nil } }
        do {
            let file = try await Task.detached(priority: .userInitiated) { () -> MailAttachment in
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let info = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentTypeKey])
                guard info.isRegularFile == true, let size = info.fileSize, size <= allowed else { throw MailIssue.attachment }
                let bytes = try Data(contentsOf: url)
                guard bytes.count <= allowed else { throw MailIssue.attachment }
                return MailAttachment(id: UUID().uuidString, messageID: "", filename: url.lastPathComponent,
                    mimeType: info.contentType?.preferredMIMEType ?? "application/octet-stream", size: bytes.count, data: bytes)
            }.value
            guard d.editingID == id else { return }
            d.edit(draftID: draft.id) { $0.attachments.append(file) }
        } catch { d.report(error) }
    }
}

private struct VoiceWave: View {
    let active: Bool
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !active)) { frame in
            let t = active ? frame.date.timeIntervalSinceReferenceDate : 0
            Canvas { context, size in
                let count = max(12, Int(size.width / 6))
                let step = size.width / CGFloat(count)
                for index in 0..<count {
                    let x = Double(index)
                    let level = active ? abs(sin(x * 0.21 + t * 3) * cos(x * 0.71 - t * 4.2)) : 0.13
                    let h = 3 + CGFloat(level) * (size.height - 4)
                    let rect = CGRect(x: CGFloat(index) * step, y: (size.height - h) / 2, width: 3.4, height: h)
                    context.fill(Path(roundedRect: rect, cornerRadius: 2), with: .color(.mint.opacity(0.68 + level * 0.3)))
                }
            }
        }
    }
}
