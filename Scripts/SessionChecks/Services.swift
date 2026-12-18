import Foundation

// Hooks run before the async result returns, even if the caller cancelled.
// This simulates a non-cooperative service without timers, polling or a live model.
enum SimulatedError: LocalizedError {
    case offline
    var errorDescription: String? { "Simulated service failure" }
}

@MainActor
final class LocalSpeech {
    var onInterruption: ((Error) -> Void)?
    var partial: ((String) -> Void)?
    var startHook: (() throws -> Void)?
    var stopHook: (() throws -> Void)?
    var transcript = SampleMail.instruction
    private(set) var starts = 0
    private(set) var stops = 0
    private(set) var cancels = 0

    func start(partial: @escaping (String) -> Void) async throws {
        starts += 1
        self.partial = partial
        try startHook?()
    }
    func stop() async throws -> String {
        stops += 1
        try stopHook?()
        return transcript
    }
    func cancel() {
        cancels += 1
        partial = nil
    }
}

@MainActor
enum LocalWriter {
    struct Input: Equatable {
        let instruction: String
        let context: String
        let existing: String
        let style: String
    }
    static var inputs: [Input] = []
    static var hook: (() throws -> Void)?

    static func write(instruction: String, context: String, existing: String, style: String) async throws -> String {
        inputs.append(Input(instruction: instruction, context: context, existing: existing, style: style))
        try hook?()
        return SampleMail.answer
    }
}

@MainActor
final class GoogleAuth {
    var login = SampleMail.work
    private(set) var requests: [String] = []
    private(set) var removed: [String] = []
    func connect() async throws -> String { login }
    func reject(_ token: String, for email: String) {}
    func token(for email: String) async throws -> String {
        // Never create an authenticated client. Even tests of account removal stay offline.
        requests.append(email)
        throw SimulatedError.offline
    }
    func disconnect(_ email: String) throws { removed.append(email) }
}

@MainActor
final class ProviderHub {
    struct Request: Equatable {
        let provider: CloudProvider
        let account: String
        let instruction: String
    }
    var writeHook: (() throws -> Void)?
    var disconnectHook: (() throws -> Void)?
    private(set) var requests: [Request] = []
    private(set) var removed: [String] = []

    func write(_ provider: CloudProvider, account: String, instruction: String) async throws -> String {
        requests.append(Request(provider: provider, account: account, instruction: instruction))
        try writeHook?()
        return "See you Thursday."
    }
    func disconnect(_ provider: CloudProvider, account: String, forgetRegistration: Bool = false) async throws {
        try disconnectHook?()
        if forgetRegistration { removed.append(account + "/" + provider.rawValue) }
    }
}
