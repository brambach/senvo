import Foundation
import FoundationModels
#if canImport(SenvoCore)
import SenvoCore
#endif

@MainActor
enum LocalWriter {
    private enum Issue: LocalizedError {
        case unsupported, disabled, preparing, unavailable, failed

        var errorDescription: String? {
            switch self {
            case .unsupported: return "This device doesn’t support Apple Intelligence. You can still edit the reply."
            case .disabled: return "Apple Intelligence is off. Enable it in Settings or edit the reply manually."
            case .preparing: return "Apple Intelligence is getting ready. Edit manually or try again later."
            case .unavailable: return "On-device writing isn’t available right now. You can still edit manually."
            case .failed: return "Local writing couldn’t finish. Try a shorter request or edit the reply manually."
            }
        }
    }

    static func write(instruction: String, context: String, existing: String, style: String) async throws -> String {
        try Task.checkCancellation()
        let prompt = try LocalWritingInput.prompt(
            instruction: instruction, context: context, existing: existing, style: style
        )
        let model = SystemLanguageModel.default
        switch model.availability {
        case .available: break
        case .unavailable(.deviceNotEligible): throw Issue.unsupported
        case .unavailable(.appleIntelligenceNotEnabled): throw Issue.disabled
        case .unavailable(.modelNotReady): throw Issue.preparing
        default: throw Issue.unavailable
        }
        // A fresh tool-free session per request prevents cross-account history.
        let session = LanguageModelSession(model: model, instructions: LocalWritingInput.instructions)
        let body: String
        do {
            let result = try await session.respond(to: prompt)
            body = result.content
        } catch {
            try Task.checkCancellation()
            throw Issue.failed
        }
        try Task.checkCancellation()
        return try LocalWritingInput.validatedBody(body)
    }
}
