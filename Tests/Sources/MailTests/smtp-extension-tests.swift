import Foundation
import IMAP
import Mail
import MailConnection
import SMTP
import TestFlows

enum SMTPExtensionTests {
    static let ehloWithDSN = [
        "250-mx.example.com",
        "250-DSN",
        "250 8BITMIME",
    ]

    /// RET, ENVID, NOTIFY and ORCPT go out only when the server offers DSN.
    static func deliveryNotifications() async throws {
        let envelope = SMTPEnvelope(
            data: SessionTests.data,
            sender: try MailFixtures.address("bounce@example.com"),
            recipients: [try MailFixtures.address("jan+news@example.org")],
            envelopeID: "nl-1 x@example.com",
            notifications: .failures
        )
        let accepted = ["250 OK", "250 OK", "354 Go ahead", "250 OK"]

        let offered = ScriptedTransport([MailFixtures.greeting] + ehloWithDSN + accepted + ["221 Bye"])
        _ = await SMTPSession(transport: offered, clientName: "c").submit([envelope])
        let commands = await offered.commands()
        try Expect.contains(commands, "MAIL FROM:<bounce@example.com> RET=HDRS ENVID=nl-1+20x@example.com", "RET and xtext ENVID")
        try Expect.contains(commands, "RCPT TO:<jan+news@example.org> NOTIFY=FAILURE ORCPT=rfc822;jan+2Bnews@example.org", "NOTIFY and ORCPT")

        let plain = ScriptedTransport([MailFixtures.greeting] + MailFixtures.ehlo + accepted + ["221 Bye"])
        _ = await SMTPSession(transport: plain, clientName: "c").submit([envelope])
        let plainCommands = await plain.commands()
        try Expect.contains(plainCommands, "MAIL FROM:<bounce@example.com>", "No parameters without DSN")
        try Expect.contains(plainCommands, "RCPT TO:<jan+news@example.org>", "Plain RCPT")

        var never = SMTPDeliveryNotifications.failures
        never.notify = []
        never.originalRecipient = false
        let quiet = ScriptedTransport([MailFixtures.greeting] + ehloWithDSN + accepted + ["221 Bye"])
        _ = await SMTPSession(transport: quiet, clientName: "c").submit([
            SMTPEnvelope(data: SessionTests.data, sender: envelope.sender, recipients: envelope.recipients, notifications: never),
        ])
        try Expect.contains(await quiet.commands(), "RCPT TO:<jan+news@example.org> NOTIFY=NEVER", "NEVER")
    }

    /// The client sets the Message-ID first, so ENVID and header agree.
    static func envelopeIDIsMessageID() async throws {
        let transport = ScriptedTransport([MailFixtures.greeting] + ehloWithDSN + ["250 OK", "250 OK", "354 Go ahead", "250 OK", "221 Bye"])
        let client = SMTPClient(
            configuration: SMTPConfiguration(host: "smtp.example.com"),
            renderer: MailFixtures.renderer(),
            connector: { _ in transport }
        )
        var message = try MailFixtures.message()
        message.messageID = nil
        _ = try await client.send(message, notifications: .failures)

        let written = await transport.written.joined()
        let mail = try Expect.notNil(await transport.commands().first { $0.hasPrefix("MAIL FROM") }, "MAIL FROM")
        let envid = try Expect.notNil(mail.components(separatedBy: "ENVID=").last, "ENVID")
        try Expect.contains(written, "Message-ID: <\(envid)>", "Same identifier in the header")
    }

    static func pacing() async throws {
        let clock = FakeClock()
        let pacer = SMTPPacer(interval: .milliseconds(100), now: { clock.now }, sleep: { clock.advance($0) })
        for _ in 0..<3 {
            await pacer.wait()
        }
        try Expect.equal(clock.sleeps, [.milliseconds(100), .milliseconds(100)], "First at once, then one slot apart")

        clock.pass(.seconds(1))
        await pacer.wait()
        try Expect.equal(clock.sleeps.count, 2, "A late caller does not wait")

        let transport = ScriptedTransport(
            [MailFixtures.greeting] + MailFixtures.ehlo
                + ["250 OK", "250 OK", "354 Go ahead", "250 OK"]
                + ["250 OK", "250 OK", "354 Go ahead", "250 OK", "221 Bye"]
        )
        let paced = FakeClock()
        let sessionPacer = SMTPPacer(interval: .milliseconds(500), now: { paced.now }, sleep: { paced.advance($0) })
        let outcomes = await SMTPSession(transport: transport).submit(
            [
                try SessionTests.envelope("bounce@example.com", ["a@example.org"]),
                try SessionTests.envelope("bounce@example.com", ["b@example.org"]),
            ],
            pacer: sessionPacer
        )
        try Expect.equal(outcomes.map(\.isDelivered), [true, true], "Both sent")
        try Expect.equal(paced.sleeps, [.milliseconds(500)], "The second waited its slot")
    }

    /// Reports among a mailbox's messages, found by Content-Type and parsed.
    static func deliveryReportsInMailbox() async throws {
        let bounce = Data(DeliveryStatusTests.bounce.utf8)
        let plain = Data("Subject: report card\r\nContent-Type: text/plain\r\n\r\nNot a bounce\r\n".utf8)
        let transport = ScriptedTransport(["* OK ready", "* CAPABILITY IMAP4rev1", "A1 OK done"])
        let session = IMAPSession(transport: transport)
        _ = try await session.start()

        await transport.feed(Data("* 1 EXISTS\r\nA2 OK [READ-ONLY] examined\r\n* SEARCH 3 7\r\nA3 OK searched\r\n".utf8))
        await transport.feed(Data("* 1 FETCH (UID 3 BODY[] {\(plain.count)}\r\n".utf8) + plain + Data(")\r\n".utf8))
        await transport.feed(Data("* 2 FETCH (UID 7 BODY[] {\(bounce.count)}\r\n".utf8) + bounce + Data(")\r\nA4 OK fetched\r\n".utf8))

        try await session.select("INBOX")
        let reports = try await session.deliveryReports(.since(Date(timeIntervalSince1970: 1_796_000_000)))

        try Expect.equal(reports.map(\.uid), [IMAPUID(7)], "Only the real report")
        try Expect.equal(reports.first?.report.permanentFailures.map(\.address?.raw), ["jan@example.org"], "Parsed")
        let commands = await transport.commands()
        try Expect.true(commands.contains { $0.contains("UID SEARCH") && $0.contains("SINCE") && $0.contains("HEADER") && $0.contains("report") }, "Narrowed on the server: \(commands)")
        try Expect.equal(commands.filter { $0.contains("UID FETCH") && $0.contains("BODY.PEEK[]") }.count, 1, "One fetch, never marks read: \(commands)")
    }
}

final class FakeClock: @unchecked Sendable {
    private let lock = NSLock()
    private var time: Duration = .zero
    private var recorded: [Duration] = []

    var now: Duration {
        lock.withLock { time }
    }

    var sleeps: [Duration] {
        lock.withLock { recorded }
    }

    /// A sleep: time passes and is recorded.
    func advance(
        _ duration: Duration
    ) {
        lock.withLock {
            time += duration
            recorded.append(duration)
        }
    }

    /// Time passing outside the pacer.
    func pass(
        _ duration: Duration
    ) {
        lock.withLock { time += duration }
    }
}
