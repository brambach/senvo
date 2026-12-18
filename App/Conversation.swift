import SwiftUI
import UniformTypeIdentifiers

struct AttachmentDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.data]
    let data: Data
    init(_ data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let bytes = configuration.file.regularFileContents else { throw MailIssue.attachment }
        data = bytes
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

struct Conversation: View {
    let s: Session
    let d: Desk
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var attachment: AttachmentDocument?
    @State private var filename = ""
    @State private var exporting = false
    @State private var downloading = false

    var body: some View {
        VStack(spacing: 0) {
            actions
            if let thread = d.thread {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 18) {
                            HStack {
                                Text(thread.subject.isEmpty ? "(No subject)" : thread.subject)
                                    .font(.title.bold()).textSelection(.enabled)
                                Spacer()
                                if let account = d.owner {
                                    Label(account.name, systemImage: account.symbol)
                                        .font(.caption).lineLimit(1).padding(.vertical, 5).padding(.horizontal, 10)
                                        .glassEffect()
                                }
                            }.padding(.top, 12)
                            ForEach(thread.messages) { message in
                                if message.id != thread.messages.first?.id { Divider() }
                                messageCard(message, thread: thread).id(message.id)
                            }
                            if thread.gmailID == "demo-0", d.owner?.demo == true {
                                HStack {
                                    ForEach([false, true], id: \.self) { coast in
                                        Button {
                                            s.coast = coast
                                            s.panel = .cover
                                        } label: {
                                            HStack(spacing: 7) {
                                                CoverArt(coast: coast).aspectRatio(1.63, contentMode: .fit)
                                                    .frame(width: 49, height: 30).clipShape(.rect(cornerRadius: 6))
                                                Text(coast ? "Coastline" : "Ridgeline").font(.caption)
                                            }.padding(6).padding(.trailing, 4)
                                        }.buttonStyle(.plain).glassEffect(.regular.interactive(), in: .rect(cornerRadius: 11))
                                        .disabled(s.phase != .idle)
                                    }
                                }
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 6).padding(.bottom, 12)
                    }
                    .onChange(of: thread.id, initial: true) { _, _ in
                        if thread.messages.count > 1, let id = thread.latest?.id { proxy.scrollTo(id, anchor: .top) }
                    }
                }
            } else if d.draft == nil {
                ContentUnavailableView("Conversation unavailable", systemImage: "envelope.open")
            } else {
                Text(d.draft?.threadID == nil ? "New message" : "Original message unavailable")
                    .font(.title2.bold()).frame(maxWidth: .infinity, alignment: .leading).padding(.vertical)
                Spacer(minLength: 0)
            }
            if let draft = d.draft {
                Composer(s: s, d: d, draft: draft).id(draft.id)
                    .transition(.scale(scale: 0.94, anchor: .bottom).combined(with: .opacity))
            } else if d.thread != nil {
                HStack {
                    Button { d.start() } label: {
                        Label("Reply", systemImage: "arrowshape.turn.up.left")
                            .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                    }.buttonStyle(.plain)
                    Menu {
                        Button("Reply all") { d.start(.all) }
                        Button("Forward text") { d.start(.forward) }
                        Button("Type instruction") { s.begin(voice: false) }
                        if d.thread?.gmailID == "demo-0", d.owner?.demo == true {
                            Button("Try sample instruction") { s.playSample() }
                                .accessibilityIdentifier("thread.trySample")
                        }
                    } label: { Image(systemName: "ellipsis.circle").padding(5) }.menuIndicator(.hidden).fixedSize()
                        .accessibilityLabel("More reply options").accessibilityIdentifier("thread.replyMenu")
                    Button { s.begin(voice: true) } label: { Label("Voice reply", systemImage: "waveform") }
                        .buttonStyle(.glassProminent)
                }
                .padding(9).glassEffect(.regular, in: .rect(cornerRadius: 22))
            }
        }
        .animation(reduced ? nil : .snappy(duration: 0.29), value: d.editingID)
        .animation(reduced ? nil : .snappy(duration: 0.25), value: s.phase)
        .padding(.horizontal, 15).padding(.bottom, 14)
        .frame(maxWidth: 860, maxHeight: .infinity)
        .frame(maxWidth: .infinity)
        .fileExporter(isPresented: $exporting, document: attachment, contentType: .data,
                      defaultFilename: filename) { result in
            if case .failure(let error) = result { d.report(error) }
            attachment = nil
        }
    }

    var actions: some View {
        HStack(spacing: 17) {
            Button { d.back() } label: {
                Label(d.folder.rawValue, systemImage: "chevron.left")
            }.lineLimit(1)
            Spacer()
            if let t = d.thread {
                Group {
                    Button { s.requestAction(.star, thread: t) } label: {
                        Image(systemName: t.starred ? "star.fill" : "star")
                            .foregroundStyle(t.starred ? Color.orange : Color.primary)
                    }.accessibilityLabel(t.starred ? "Unstar" : "Star")
                    Button { s.requestAction(.archive, thread: t) } label: {
                        Image(systemName: t.labels.contains("INBOX") ? "archivebox" : "tray.and.arrow.down")
                    }.accessibilityLabel("Toggle archive")
                    Menu {
                        Button(t.isUnread ? "Mark read" : "Mark unread") { s.requestAction(.read, thread: t) }
                        Button("Reply all") { d.start(.all) }
                        Button("Forward text only") { d.start(.forward) }
                        Button(t.labels.contains("TRASH") ? "Restore" : "Move to Trash", role: .destructive) {
                            s.requestAction(.trash, thread: t)
                        }
                    } label: { Image(systemName: "ellipsis.circle") }.menuIndicator(.hidden).fixedSize()
                    #if os(macOS)
                    Divider().frame(height: 16)
                    Button { d.step(-1) } label: { Image(systemName: "chevron.up") }.help("Previous")
                    Button { d.step(1) } label: { Image(systemName: "chevron.down") }.help("Next")
                    #endif
                }.disabled(s.phase != .idle)
            }
        }.buttonStyle(.plain).font(.body).frame(minHeight: 42)
    }

    func messageCard(_ message: MailMessage, thread: MailThread) -> some View {
        let name = message.name.isEmpty ? message.sender : message.name
        let letters = name.split(separator: " ").compactMap { $0.first }.prefix(2)
        return VStack(alignment: .leading, spacing: 15) {
            HStack(spacing: 11) {
                Text(String(letters).uppercased()).font(.subheadline.weight(.semibold))
                    .frame(width: 40, height: 40).foregroundStyle(.white)
                    .background((message.isSent == true ? Color.teal : Color(red: 0.84, green: 0.40, blue: 0.28)).gradient, in: Circle())
                VStack(alignment: .leading, spacing: 3) {
                    Text(name).fontWeight(.semibold)
                    if name != message.sender { Text(message.sender).font(.caption).foregroundStyle(.secondary) }
                    Text("To " + (message.to + message.cc).joined(separator: ", "))
                        .font(.caption).foregroundStyle(.secondary)
                }.textSelection(.enabled)
                Spacer()
                Text(message.date.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text(verbatim: message.body).textSelection(.enabled).lineSpacing(4)
                .accessibilityIdentifier("thread.messageBody")
                .font(.system(.body, design: .default)).fixedSize(horizontal: false, vertical: true)
            ForEach(message.attachments) { file in
                Button {
                    Task { await download(file, account: thread.account) }
                } label: {
                    Label(file.filename, systemImage: "arrow.down.doc").lineLimit(1)
                }.disabled(downloading || s.phase != .idle)
            }
            if downloading { ProgressView() }
        }
    }

    private func download(_ file: MailAttachment, account: String) async {
        guard !downloading, file.size <= 15_000_000 else { d.report(MailIssue.attachment); return }
        let original = d.thread?.id
        downloading = true
        defer { downloading = false }
        do {
            let bytes: Data
            if let data = file.data { bytes = data }
            else {
                guard d.state.account(account)?.demo == false else { throw MailIssue.missing }
                bytes = try await d.client(account).attachment(messageID: file.messageID, id: file.id)
            }
            guard d.thread?.account == account, d.thread?.id == original, s.phase == .idle,
                  bytes.count <= 15_000_000 else { throw MailIssue.cancelled }
            attachment = AttachmentDocument(bytes)
            filename = (file.filename as NSString).lastPathComponent
            exporting = true
        } catch { d.report(error) }
    }
}

struct CoverPreview: View {
    let coast: Bool
    @Environment(\.dismiss) var dismiss
    var body: some View {
        VStack(alignment: .trailing) {
            Button("Done") { dismiss() }
            CoverArt(coast: coast).aspectRatio(1.63, contentMode: .fit).clipShape(.rect(cornerRadius: 15))
        }.padding()
        #if os(macOS)
        .frame(width: 560)
        #endif
    }
}
