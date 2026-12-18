import Foundation

enum SampleMail {
    static let work = "jamie@studio.example"
    static let personal = "jamie@home.example"
    static let instruction = "Tell her Thursday works, ask for the agenda, and star this thread."
    static let answer = "Thursday works for me. Could you send over the agenda beforehand?"

    static func make(now: Date = Date()) -> MailState {
        let examples: [(String, String, String, String, String, String)] = [
            ("Sarah Chen", work, "sarah@studio.example", "Summer field guide", "I narrowed it down to two covers for the summer field guide. Do you have 20 minutes on Thursday at 2 PM to pick a direction before we go to print?", "Thanks,\nSarah"),
            ("Theo Martin", personal, "theo@home.example", "Saturday on the trail", "The north trail is open again. Want to meet at the footbridge at eight? I can bring coffee if you grab pastries.", "Theo"),
            ("Maya Patel", work, "maya@studio.example", "Type samples from the printer", "The new proofs just arrived. The serif looks sharper on the uncoated stock. Can you take a look after lunch?", "Maya"),
            ("Ben Torres", work, "ben@press.example", "Revised launch schedule", "We moved the photo shoot to Friday to catch the morning light. Could you send the final shot list by Wednesday?", "Ben"),
            ("Harbor Books", personal, "lou@books.example", "Your book is ready for pickup", "A copy of The Night Garden is waiting for you at the front desk. We’ll hold it until Sunday afternoon.", "Lou at Harbor Books"),
            ("Alex Kim", work, "alex@studio.example", "Copy edits for the trail maps", "I caught a few old route names in the captions. Is there still time for a quick round of edits?", "Alex"),
            ("Nina Park", personal, "nina@home.example", "Dinner at ours?", "We’re making pasta on Sunday. Free to join us around six? Bring a friend if you like.", "Nina"),
            ("Julian Brooks", work, "julian@studio.example", "A few notes on the new site", "The map legend gets a little tight on smaller screens. Happy to sketch an alternative if that would help.", "Julian"),
            ("Emi Sato", personal, "emi@film.example", "Film club picks", "I voted for the documentary. What did you pick? We still have until Saturday to change our minds.", "Emi"),
            ("Olivia Bell", work, "olivia@studio.example", "Studio keys", "I found the spare set in the conference room. Want me to leave them at reception?", "Olivia")
        ]
        var threads = [MailThread]()
        for (index, example) in examples.enumerated() {
            let (name, owner, sender, subject, body, sign) = example
            let id = "demo-\(index)"
            var labels: Set<String> = ["INBOX"]
            if [1, 2, 4, 5, 7, 8].contains(index) { labels.insert("UNREAD") }
            if [2, 6].contains(index) { labels.insert("STARRED") }
            let seconds = index < 6 ? 180 + 1530 * index : 86400 + 5400 * index
            let message = MailMessage(id: id, sender: sender, name: name, to: [owner], cc: [],
                replyTo: nil, date: now.addingTimeInterval(-Double(seconds)),
                body: "Hey Jamie,\n\n\(body)\n\n\(sign)", messageID: "<\(id)@studio.example>",
                references: [], attachments: [])
            threads.append(MailThread(account: owner, gmailID: id, subject: subject,
                                      labels: labels, messages: [message]))
        }
        return MailState(accounts: [
            MailAccount(id: work, name: "Work", demo: true),
            MailAccount(id: personal, name: "Personal", demo: true)
        ], threads: threads)
    }
}
