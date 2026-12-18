// Developer only. This file is outside the app and library targets.
import Foundation
import Dispatch

@main
enum Bench {
    static func main() throws {
        print("Synthetic SQLite and mail filtering, ms. Five runs per median.")
        print("threads\tseed\treopen\tdraft\tstar\tinbox\taccount+unread\tsearch")
        for count in [750, 1_500, 50_000] { try run(count: count) }
    }

    private static func run(count: Int) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("Bench.sqlite")
        var state = fixture(count)
        let store = try MailStore(url: url)
        let seed = try time(repetitions: 1) { _ in try store.save(state) }
        let reopen = try time { _ in
            let snapshot = try MailStore(url: url).load()
            precondition(snapshot.threads.count == count && snapshot.accounts.count == 3)
        }
        let draft = try time { n in
            state.drafts[0].body = "Quick edit \(n)"
            try store.save(state)
        }
        let star = try time { n in
            if n.isMultiple(of: 2) { state.threads[count - 1].labels.insert("STARRED") }
            else { state.threads[count - 1].labels.remove("STARRED") }
            try store.save(state)
        }
        let inbox = time { _ in
            let list = state.visible(account: nil, folder: .inbox, unread: false, search: "")
            precondition(list.count == count && list[0].modified >= list[count - 1].modified)
        }
        let unread = time { _ in
            let list = state.visible(account: state.accounts[0].id, folder: .inbox, unread: true, search: "")
            precondition(list.count == (count + 14) / 15)
        }
        let search = time { _ in
            let list = state.visible(account: nil, folder: .all, unread: false, search: "agenda")
            precondition(list.count == (count + 6) / 7)
        }
        let measurements = [seed, reopen, draft, star, inbox, unread, search]
        print("\(count)\t" + measurements.map { String(format: "%.2f", $0) }.joined(separator: "\t"))
    }

    private static func time(repetitions: Int = 5, _ operation: (Int) throws -> Void) rethrows -> Double {
        var samples: [Double] = []
        for n in 0..<repetitions {
            let start = DispatchTime.now().uptimeNanoseconds
            try operation(n)
            samples.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
        }
        return samples.sorted()[repetitions / 2]
    }

    private static func fixture(_ count: Int) -> MailState {
        var state = MailState()
        for n in 0..<3 {
            let address = "account\(n)@example.test"
            state.accounts.append(MailAccount(id: address, name: "Account \(n)", demo: true))
        }
        state.threads.reserveCapacity(count)
        for n in 0..<count {
            let address = state.accounts[n % 3].id
            let text = (n.isMultiple(of: 7) ? "Agenda" : "Update") + String(repeating: " sample text", count: 21)
            let timestamp = Double(1_700_000_000 + ((n * 7919) % count))
            let message = MailMessage(id: "\(n)", sender: "friend@example.test", name: "Sender",
                                      to: [address], cc: [], replyTo: nil, date: Date(timeIntervalSince1970: timestamp),
                                      body: text, messageID: "<\(n)@example.test>", references: [], attachments: [])
            let labels: Set<String> = n.isMultiple(of: 5) ? ["INBOX", "UNREAD"] : ["INBOX"]
            state.threads.append(MailThread(account: address, gmailID: "\(n / 3)", subject: "Subject \(n)",
                                            labels: labels, messages: [message]))
        }
        let owner = state.accounts[0].id
        state.drafts.append(MailDraft(id: "synthetic", account: owner, from: owner))
        return state
    }
}
