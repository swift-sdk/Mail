import Foundation
import IMAP
import IO
import Mail
@_spi(Testing) import MailIndex
import SQLite
import TestFlows

/// Records what a fake transport was asked to do.
final class Recorder<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Value] = []

    func append(
        _ value: Value
    ) {
        lock.withLock { values.append(value) }
    }

    var all: [Value] {
        lock.withLock { values }
    }
}

enum UnsubscribeTests {
    static let deals = [
        "List-Id: Deals <deals.shop.example>",
        "List-Unsubscribe: <https://shop.example/u/1>, <mailto:leave@shop.example>",
        "List-Unsubscribe-Post: List-Unsubscribe=One-Click",
    ]

    /// An index of one INBOX: a list with one-click (twice), a club with
    /// mailto only, a blog with a plain link.
    static func index() async throws -> MailIndex {
        var lines = ["* OK ready", "* CAPABILITY IMAP4rev1 UIDPLUS", "A1 OK done"]
        lines += ["* LIST (\\HasNoChildren) \"/\" \"INBOX\"", "A2 OK listed"]
        lines += ["* 4 EXISTS", "* OK [UIDVALIDITY 5] v", "* OK [UIDNEXT 5] n", "A3 OK [READ-ONLY] examined"]
        lines += ["* SEARCH 1 2 3 4", "A4 OK searched"]
        let to = ("contact", "example.com")
        lines += IndexTests.fetch(1, uid: 1, flags: "", from: ("Shop", "news", "shop.example"), to: to, subject: "Deals", headers: deals)
        lines += IndexTests.fetch(
            2, uid: 2, flags: "", from: ("Shop", "news", "shop.example"), to: to, subject: "More deals",
            headers: deals.map { $0.replacingOccurrences(of: "/u/1", with: "/u/2") }
        )
        lines += IndexTests.fetch(
            3, uid: 3, flags: "", from: ("Club", "club", "vereniging.example"), to: to, subject: "Nieuwsbrief",
            headers: ["List-Unsubscribe: <mailto:uit@vereniging.example?subject=afmelden>"]
        )
        lines += IndexTests.fetch(
            4, uid: 4, flags: "", from: ("Blog", "blog", "blog.example"), to: to, subject: "Post",
            headers: ["List-Unsubscribe: <http://blog.example/unsub>"]
        )
        lines += ["A5 OK fetched"]

        let session = IMAPSession(transport: ScriptedTransport(lines))
        try await session.start()
        let index = try MailIndex(path: ":memory:")
        _ = try await index.sync(session)
        return index
    }

    static func candidatesAndMethods() async throws {
        let index = try await index()
        try Expect.equal(try await index.schemaVersion(), MailIndex.migrations.count, "Migrated")

        let candidates = try await index.unsubscribeCandidates()
        try Expect.equal(
            candidates.map(\.key),
            ["deals.shop.example", "blog@blog.example", "club@vereniging.example"],
            "By list, else sender; largest first"
        )
        let deals = candidates[0]
        try Expect.equal(deals.count, 2, "Both list messages")
        try Expect.true(deals.isList, "A list")
        try Expect.equal(deals.unsubscribe.url?.absoluteString, "https://shop.example/u/2", "Newest message's link")
        try Expect.equal(deals.recipients, ["contact@example.com"], "Who is subscribed")
        try Expect.equal(deals.method(allowingMailto: false), .oneClick, "One-click")
        try Expect.equal(candidates[1].method(allowingMailto: true), .link, "Plain link")
        try Expect.equal(candidates[2].method(allowingMailto: true), .mailto, "Mailto when allowed")

        let filtered = try await index.unsubscribeCandidates(MailIndexFilter(domain: "vereniging.example"))
        try Expect.equal(filtered.map(\.key), ["club@vereniging.example"], "Filtered by domain")
    }

    static func unsubscribeRecordsEachAttempt() async throws {
        let index = try await index()
        let posts = Recorder<(URL, String)>()
        let sent = Recorder<MailMessage>()
        let unsubscriber = MailUnsubscriber(
            index: index,
            post: { url, body in
                posts.append((url, String(decoding: body, as: UTF8.self)))
                return 200
            },
            send: { sent.append($0) },
            identities: [try NamedAddress("other@example.com"), try NamedAddress("contact@example.com", name: "Contact")]
        )

        var results: [MailUnsubscription] = []
        for candidate in try await index.unsubscribeCandidates() {
            results.append(try await unsubscriber.unsubscribe(candidate))
        }
        try Expect.equal(results.map(\.method), [.oneClick, .link, .mailto], "Methods")
        try Expect.equal(results[0].outcome, .done, "One-click done")
        try Expect.equal(results[1].outcome, .manual("open http://blog.example/unsub"), "Link left to a person")
        try Expect.equal(results[2].outcome, .done, "Mailto sent")

        try Expect.equal(posts.all.map(\.0.absoluteString), ["https://shop.example/u/2"], "One POST")
        try Expect.equal(posts.all.first?.1, "List-Unsubscribe=One-Click", "RFC 8058 body")
        let message = try Expect.notNil(sent.all.first, "Mailto message")
        try Expect.equal(message.to.map(\.address.raw), ["uit@vereniging.example"], "To the list address")
        try Expect.equal(message.subject, "afmelden", "Subject from the URI")
        try Expect.equal(message.from.address.raw, "contact@example.com", "From the subscribed identity")

        try Expect.equal(try await index.unsubscriptions().count, 3, "Every attempt recorded")
        let again = try await index.unsubscribeCandidates()
        try Expect.true(again[0].previous?.isDone ?? false, "Known as done")
        try Expect.false(again[1].previous?.isDone ?? true, "Manual is not done")

        let failing = MailUnsubscriber(index: index, post: { _, _ in 500 })
        let failed = try await failing.unsubscribe(again[0])
        try Expect.equal(failed.outcome, .failed("HTTP 500"), "Server error is a failure")
        let manual = try await failing.unsubscribe(again[2])
        try Expect.equal(manual.outcome, .manual("send a message to mailto:uit@vereniging.example?subject=afmelden"), "Mailto without a sender stays manual")
    }

    /// An index from before the migration: columns added, messages cleared for
    /// a full re-fetch, plans kept.
    static func migratesOldIndex() async throws {
        let path = NSTemporaryDirectory() + "mail-index-\(UUID().uuidString).sqlite"
        defer { try? FileSystem.default.remove(URL(fileURLWithPath: path)) }
        do {
            let old = try SQLiteDatabase(path: path)
            try old.execute(MailIndex.schema)
            try old.execute(
                """
                INSERT INTO mailboxes (name, role, uid_validity, uid_next, synced_at) VALUES ('INBOX', 'inbox', 5, 40, 1.0);
                INSERT INTO messages (mailbox, uid, seen, answered, flagged, unsubscribable, attachment_count, is_sent)
                VALUES ('INBOX', 39, 0, 0, 0, 1, 0, 0);
                INSERT INTO plans (id, created_at, summary, body) VALUES ('p1', 1.0, 's', '{}');
                """
            )
        }

        let index = try MailIndex(path: path)
        try Expect.equal(try await index.schemaVersion(), MailIndex.migrations.count, "Version set")
        try Expect.equal(try await index.totals().messages, 0, "Messages cleared for re-fetch")
        try Expect.equal(try await index.mailbox("INBOX")?.uidNext, 1, "Next sync starts over")
        try Expect.equal(try await index.unsubscriptions().count, 0, "New table present")

        // Opening again applies nothing twice.
        let reopened = try MailIndex(path: path)
        try Expect.equal(try await reopened.schemaVersion(), MailIndex.migrations.count, "Still the same version")
    }
}
