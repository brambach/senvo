import SwiftUI
#if os(macOS)
import AppKit
#endif

@main
struct SenvoApp: App {
    #if os(macOS)
    @NSApplicationDelegateAdaptor(SenvoDelegate.self) private var delegate
    #endif
    nonisolated static var isolatedTest: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-SenvoUITest")
        #else
        false
        #endif
    }
    var body: some Scene {
        #if os(macOS)
        Window("Senvo", id: "inbox") {
            Launch().frame(minWidth: 800, minHeight: 615)
                .containerBackground(.clear, for: .window)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1160, height: 790)
        .commands { CommandGroup(replacing: .newItem) {} }
        #else
        WindowGroup { Launch() }
        #endif
    }
}

struct Launch: View {
    @State private var session: Session?
    @State private var errorMessage: String?
    @State private var retry = 0

    var body: some View {
        Group {
            if let session { Workspace(session: session, desk: session.desk) }
            else if let errorMessage {
                ContentUnavailableView {
                    Label("Couldn’t open Senvo", systemImage: "externaldrive.badge.exclamationmark")
                } description: { Text(errorMessage) } actions: {
                    Button("Try again") { self.errorMessage = nil; retry += 1 }
                }
            } else { ProgressView("Opening Senvo…") }
        }
        .task(id: retry) {
            guard session == nil else { return }
            do {
                let (state, db) = try await Task.detached(priority: .userInitiated) {
                    let support = try FileManager.default.url(for: .applicationSupportDirectory,
                        in: .userDomainMask, appropriateFor: nil, create: true)
                    var folder = support.appendingPathComponent("Senvo", isDirectory: true)
                    #if DEBUG
                    if SenvoApp.isolatedTest {
                        folder = FileManager.default.temporaryDirectory.appendingPathComponent(
                            "Senvo-UI-" + UUID().uuidString, isDirectory: true)
                    }
                    #endif
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    var flags = URLResourceValues()
                    flags.isExcludedFromBackup = true
                    try folder.setResourceValues(flags)
                    let url = folder.appendingPathComponent("Mail.sqlite")
                    let fresh = !FileManager.default.fileExists(atPath: url.path)
                    let store = try MailStore(url: url)
                    var state = try store.load()
                    if fresh {
                        state = SampleMail.make()
                        try store.save(state)
                    }
                    return (state, store)
                }.value
                session = Session(state: state, store: db)
            } catch { errorMessage = error.localizedDescription }
        }
    }
}

struct Workspace: View {
    @Bindable var session: Session
    @Bindable var desk: Desk
    @Environment(\.scenePhase) private var lifecycle
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        ZStack {
            GlassBackdrop()
            VStack(spacing: 0) {
                #if os(macOS)
                DesktopBar(s: session)
                #endif
                if let problem = desk.diskProblem {
                    HStack {
                        Label(problem, systemImage: "exclamationmark.triangle")
                        Button("Retry") { Task { try? await desk.saveNow() } }
                    }.padding(8).foregroundStyle(.orange)
                }
                if desk.reading {
                    Conversation(s: session, d: desk)
                        .transition(.opacity.combined(with: .move(edge: .trailing)))
                } else {
                    Inbox(s: session, d: desk)
                        .transition(.opacity.combined(with: .move(edge: .leading)))
                }
            }
            .disabled(desk.sending || session.importingDraftID != nil)
            .animation(reduced ? nil : .snappy(duration: 0.28), value: desk.reading)
            if desk.sending { ProgressView("Sending…").padding(20).glassEffect() }
        }
        .overlay(alignment: .top) {
            if let message = desk.message {
                HStack(spacing: 12) {
                    Text(message).font(.callout).fixedSize(horizontal: false, vertical: true)
                    if let undo = desk.undo {
                        Button("Undo") {
                            desk.message = nil
                            Task { await desk.perform(undo) }
                        }.bold()
                    }
                    Button { desk.message = nil } label: { Image(systemName: "xmark") }
                        .buttonStyle(.plain).accessibilityLabel("Dismiss")
                }
                .padding(.horizontal, 16).padding(.vertical, 12)
                .glassEffect(.regular, in: .rect(cornerRadius: 18))
                .padding(.horizontal, 16).padding(.top, 8)
                .task(id: message) {
                    do { try await Task.sleep(for: .seconds(desk.undo == nil ? 9 : 6)) }
                    catch { return }
                    if desk.message == message { desk.message = nil }
                }
            }
        }
        .sheet(item: $session.panel, onDismiss: {
            session.review = nil
            let command = session.afterPalette
            session.afterPalette = nil
            command?()
        }) { panel in
            switch panel {
            case .settings: Preferences(session: session)
            case .commands: CommandPalette(s: session, d: desk)
            case .help: ShortcutList()
            case .send: SendReview(s: session)
            case .cover: CoverPreview(coast: session.coast)
            case .removeDraft: DiscardReview(s: session)
            }
        }
        .onChange(of: lifecycle) { _, phase in
            if phase != .active {
                if session.phase == .recording || session.phase == .preparing || session.phase == .finishing { session.abort() }
                Task { try? await desk.saveNow() }
            }
        }
        .task(id: lifecycle) {
            guard lifecycle == .active else { return }
            while !Task.isCancelled {
                if session.panel == nil, !session.connecting, session.phase == .idle {
                    await desk.sync()
                }
                do { try await Task.sleep(for: .seconds(120)) } catch { break }
            }
        }
        .onDisappear {
            session.abort()
            Task { try? await desk.saveNow() }
        }
        #if os(macOS)
        .background(HotKeys(session: session))
        .onAppear { SenvoDelegate.activeSession = session }
        #endif
    }
}

struct GlassBackdrop: View {
    @Environment(\.accessibilityReduceTransparency) var opaque
    @Environment(\.colorScheme) var appearance
    var body: some View {
        let night = appearance == .dark
        ZStack {
            if opaque { (night ? Color(white: 0.11) : .white) }
            else {
                Rectangle().fill(.regularMaterial)
                LinearGradient(colors: [
                    Color(red: 0.42, green: 0.64, blue: 0.65).opacity(0.22),
                    Color(red: 1, green: 0.85, blue: 0.59).opacity(night ? 0.07 : 0.21),
                    Color(red: 0.19, green: 0.47, blue: 0.45).opacity(night ? 0.17 : 0.22)
                ], startPoint: .topLeading, endPoint: .bottomTrailing)
            }
        }.ignoresSafeArea()
    }
}

#if os(macOS)
@MainActor
final class SenvoDelegate: NSObject, NSApplicationDelegate {
    static weak var activeSession: Session?
    private var waiting = false

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let session = Self.activeSession else { return .terminateNow }
        if waiting { return .terminateLater }
        if session.desk.sending || session.importingDraftID != nil {
            session.desk.show("Finish sending or attaching your file before quitting.")
            return .terminateCancel
        }
        waiting = true
        session.abort()
        Task { @MainActor in
            var quit = true
            do { try await session.desk.saveNow() }
            catch {
                let alert = NSAlert()
                alert.messageText = "Your latest changes could not be saved."
                alert.informativeText = "Keep Senvo open to retry saving or quit and lose unsaved changes."
                alert.addButton(withTitle: "Keep open")
                alert.addButton(withTitle: "Quit without saving")
                quit = alert.runModal() == .alertSecondButtonReturn
            }
            self.waiting = false
            sender.reply(toApplicationShouldTerminate: quit)
        }
        return .terminateLater
    }
}

struct HotKeys: NSViewRepresentable {
    let session: Session
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        context.coordinator.start(view, session)
        return view
    }
    func updateNSView(_ view: NSView, context: Context) {}
    func makeCoordinator() -> Monitor { Monitor() }
    static func dismantleNSView(_ view: NSView, coordinator: Monitor) { coordinator.end() }

    @MainActor final class Monitor {
        var handle: Any?
        func end() {
            if let handle { NSEvent.removeMonitor(handle) }
            handle = nil
        }
        func start(_ view: NSView, _ session: Session) {
            handle = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak view, weak session] event in
                guard let session, let window = view?.window else { return event }
                if event.type == .keyUp {
                    if (event.keyCode == 9 || event.charactersIgnoringModifiers?.lowercased() == "v") && session.holding { session.finish(); return nil }
                    return event
                }
                guard window.isKeyWindow, session.panel == nil, window.attachedSheet == nil,
                      !session.busyWithFile else { return event }
                let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
                let value = event.charactersIgnoringModifiers?.lowercased() ?? ""
                if modifiers == [.command] {
                    if event.isARepeat { return event }
                    switch value {
                    case "k": session.run("commands")
                    case ",": session.run("settings")
                    case "n": session.run("c")
                    case "\r": session.run("send")
                    case "r": Task { await session.desk.sync() }
                    default: return event
                    }
                    return nil
                }
                guard modifiers.isEmpty || (modifiers == [.shift] && value == "?") else { return event }
                if event.keyCode == 53 {
                    if let editor = window.firstResponder as? NSTextView, editor.hasMarkedText() { return event }
                    if window.firstResponder is NSTextView { window.makeFirstResponder(nil) }
                    else { session.run("escape") }
                    return nil
                }
                if window.firstResponder is NSTextView || window.firstResponder is NSTextField { return event }
                let key = [UInt16(125):"down", 126:"up", 36:"return"][event.keyCode] ?? value
                guard ["j","k","down","up","return","r","c","e","s","u","v","1","2","3","4","5","6","7","8","9","?","/"].contains(key) else { return event }
                if !event.isARepeat || ["j","k","up","down"].contains(key) { session.run(key) }
                return nil
            }
        }
    }
}
#endif
