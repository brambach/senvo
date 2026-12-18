import XCTest

/// Signed UI runs only. These tests use the canned instruction and never
/// request microphone access, sign into a service or invoke a drafting model.
final class SenvoUITests: XCTestCase {
    @MainActor
    func testReviewCancelAndSendInDemo() throws {
        let demo = DemoMailbox()
        try demo.launch()
        defer { demo.app.terminate() }
        try demo.openSarah()
        try demo.trySample()
        _ = try demo.review()
        try demo.activate(demo.control("review.edit"))
        XCTAssertTrue(demo.control("review.confirm").waitForNonExistence(timeout: 5))
        try demo.requireDraft()

        // Check the entire review again after Edit. Only this verified
        // practice button can reach the final click.
        let practiceButton = try demo.review()
        try demo.activate(practiceButton)
        try demo.requireText("Practice reply saved to Sent. No email left Senvo.")
        try demo.openSarah()
        try demo.requireText(demo.answer, identifier: "thread.messageBody")
        XCTAssertFalse(demo.control("composer.body").exists)
    }

    @MainActor
    func testFreshLaunchDoesNotResumePreviousPracticeDraft() throws {
        let demo = DemoMailbox()
        try demo.launch()
        defer { demo.app.terminate() }
        try demo.openSarah()
        try demo.trySample()
        _ = try demo.review()
        try demo.activate(demo.control("review.edit"))
        try demo.requireDraft()
        demo.app.terminate()

        try demo.launch()
        try demo.openSarah()
        try demo.requireElement(demo.control("thread.replyMenu"), "Fresh thread must offer Reply")
        XCTAssertFalse(demo.control("composer.body").exists)
        XCTAssertFalse(demo.control("review.confirm").exists)
    }
}

@MainActor
private struct DemoMailbox {
    let app = XCUIApplication()
    let answer = "Thursday works for me. Could you send over the agenda beforehand?"

    func launch() throws {
        #if DEBUG
        app.launchArguments = ["-SenvoUITest"]
        app.launch()
        // Never fall back to an ordinary installation, even if that inbox
        // also contains the default demonstration messages.
        do {
            try requireElement(control("demo.uitest"), "Expected a disposable Debug test mailbox")
        } catch {
            app.terminate()
            throw error
        }
        #else
        throw XCTSkip("The disposable mailbox is available only in Debug.")
        #endif
    }

    func control(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    func requireElement(_ element: XCUIElement, _ description: String) throws {
        _ = try XCTUnwrap(element.waitForExistence(timeout: 8) ? element : nil, description)
    }

    func requireText(_ text: String, identifier: String? = nil) throws {
        // SwiftUI static text can expose its string in value on macOS
        // and label on iOS. Test both representations.
        let textMatch = NSPredicate(format: "label == %@ OR value == %@", text, text)
        let query = app.descendants(matching: .any)
        let candidates = identifier.map { query.matching(identifier: $0) } ?? query
        try requireElement(candidates.matching(textMatch).firstMatch, "Expected “\(text)”")
    }

    func activate(_ element: XCUIElement) throws {
        try requireElement(element, "Expected a control in the practice mailbox")
        guard element.wait(for: \.isHittable, toEqual: true, timeout: 5), element.isEnabled else {
            throw InteractionFailure.unavailable(element.identifier)
        }
        #if os(macOS)
        element.click()
        #else
        element.tap()
        #endif
    }

    func openSarah() throws {
        try requireElement(control("demo.uitest"), "Expected the isolated sample inbox")
        try activate(control("demo.sarah"))
        try requireText("Summer field guide")
        try requireText("Sarah Chen")
    }

    func trySample() throws {
        try activate(control("thread.replyMenu"))
        let sample = control("thread.trySample")
        // Some native menus expose only the item title, without its SwiftUI ID.
        if sample.waitForExistence(timeout: 2) {
            try activate(sample)
        } else {
            #if os(macOS)
            try activate(app.menuItems["Try sample instruction"])
            #else
            try activate(app.buttons["Try sample instruction"])
            #endif
        }
        try requireDraft()
        XCTAssertFalse(control("review.confirm").exists)
    }

    func requireDraft() throws {
        try requireElement(control("composer.body"), "Expected an editable reply")
        try requireElement(control("composer.review"), "Expected manual review")
    }

    func review() throws -> XCUIElement {
        try activate(control("composer.review"))
        try requireElement(control("review.edit"), "Expected Edit in the review")
        try requireText("This stays in the sample mailbox.")
        try requireText("From  jamie@studio.example")
        try requireText("To  sarah@studio.example")
        try requireText(answer)
        let confirm = control("review.confirm")
        try requireElement(confirm, "Missing practice confirmation")
        #if os(macOS)
        let isPractice = confirm.title == "Send in demo" || confirm.label == "Send in demo"
        #else
        let isPractice = confirm.label == "Send in demo"
        #endif
        return try XCTUnwrap(isPractice ? confirm : nil, "Refusing any non-demo send action")
    }

    private enum InteractionFailure: Error {
        case unavailable(String)
    }
}
