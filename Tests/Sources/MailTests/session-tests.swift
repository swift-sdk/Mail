import Foundation
import Mail
import MailConnection
import SMTP
import Testing

enum SessionTests {
    static func multiLineReply() async throws {
        let transport = ScriptedTransport(MailFixtures.ehlo)
        let reply = try await SMTPReply.read(from: transport)
        try Expect.equal(reply.code, 250, "Code")
        try Expect.equal(reply.lines, ["mx.example.com", "SIZE 35882577", "AUTH LOGIN PLAIN XOAUTH2", "8BITMIME"], "Lines")

        try await Expect.throwsError("Mixed codes") {
            _ = try await SMTPReply.read(from: ScriptedTransport(["250-a", "251 b"]))
        }
        try await Expect.throwsError("Garbage") {
            _ = try await SMTPReply.read(from: ScriptedTransport(["hello"]))
        }
    }

    static func dotStuffing() throws {
        let stuffed = SMTPSession.dotStuffed(Data(".start\r\nmid.dle\r\n.\r\nend".utf8))
        try Expect.equal(
            String(decoding: stuffed, as: UTF8.self),
            "..start\r\nmid.dle\r\n..\r\nend\r\n",
            "Leading dots doubled, final CRLF added"
        )
    }

    static func submitWithAuth() async throws {
        let transport = ScriptedTransport(
            [MailFixtures.greeting] + MailFixtures.ehlo + [
                "235 2.7.0 Accepted",
                "250 2.1.0 OK",
                "250 2.1.5 OK",
                "354 Go ahead",
                "250 2.0.0 OK queued as ABC123",
                "221 2.0.0 Bye",
            ]
        )
        let delivery = try await SMTPSession(transport: transport, clientName: "client.example.com").submit(
            Data("Subject: x\r\nMIME-Version: 1.0\r\n\r\nHi\r\n".utf8),
            from: try MailFixtures.address("levi@example.com"),
            to: [try MailFixtures.address("jan@example.org")],
            credentials: MailCredentials(username: "levi", password: "secret")
        )

        let token = Data("\0levi\0secret".utf8).base64EncodedString()
        try Expect.equal(
            await transport.commands(),
            [
                "EHLO client.example.com",
                "AUTH PLAIN \(token)",
                "MAIL FROM:<levi@example.com>",
                "RCPT TO:<jan@example.org>",
                "DATA",
                "QUIT",
            ],
            "Command sequence"
        )
        try Expect.equal(delivery.accepted.map(\.raw), ["jan@example.org"], "Accepted")
        try Expect.equal(delivery.reply.lines, ["2.0.0 OK queued as ABC123"], "Queue reply")
    }

    static func partialRejection() async throws {
        let transport = ScriptedTransport(
            [MailFixtures.greeting] + MailFixtures.ehlo + [
                "250 OK",
                "550 5.1.1 No such user",
                "250 OK",
                "354 Go ahead",
                "250 OK",
                "221 Bye",
            ]
        )
        let delivery = try await SMTPSession(transport: transport).submit(
            Data("Hi\r\n".utf8),
            from: try MailFixtures.address("levi@example.com"),
            to: [try MailFixtures.address("nobody@example.org"), try MailFixtures.address("jan@example.org")]
        )
        try Expect.equal(delivery.accepted.map(\.raw), ["jan@example.org"], "Accepted")
        try Expect.equal(delivery.rejected.map(\.recipient.raw), ["nobody@example.org"], "Rejected")
        try Expect.equal(delivery.rejected.first?.reply.code, 550, "Rejection code")
    }

    static func allRejected() async throws {
        let transport = ScriptedTransport(
            [MailFixtures.greeting] + MailFixtures.ehlo + [
                "250 OK",
                "550 No such user",
                "221 Bye",
            ]
        )
        do {
            _ = try await SMTPSession(transport: transport).submit(
                Data("Hi\r\n".utf8),
                from: try MailFixtures.address("levi@example.com"),
                to: [try MailFixtures.address("nobody@example.org")]
            )
            throw TestFlowAssertionFailure(label: "all-rejected", message: "submission should fail")
        } catch SMTPError.allRecipientsRejected(let rejected) {
            try Expect.equal(rejected.count, 1, "One rejection")
        }
        try Expect.false(await transport.commands().contains("DATA"), "DATA never sent")
    }

    static func authUnsupported() async throws {
        let transport = ScriptedTransport(
            [MailFixtures.greeting, "250-mx.example.com", "250 AUTH LOGIN"]
        )
        do {
            _ = try await SMTPSession(transport: transport).submit(
                Data("Hi\r\n".utf8),
                from: try MailFixtures.address("levi@example.com"),
                to: [try MailFixtures.address("jan@example.org")],
                credentials: MailCredentials(username: "levi", password: "secret")
            )
            throw TestFlowAssertionFailure(label: "auth", message: "submission should fail")
        } catch SMTPError.authenticationUnsupported(let advertised) {
            try Expect.equal(advertised, ["LOGIN"], "Advertised mechanisms")
        }
    }

    static let data = Data("Subject: x\r\nMIME-Version: 1.0\r\n\r\nHi\r\n".utf8)

    static func envelope(
        _ sender: String,
        _ recipients: [String]
    ) throws -> SMTPEnvelope {
        SMTPEnvelope(
            data: data,
            sender: try MailFixtures.address(sender),
            recipients: try recipients.map(MailFixtures.address)
        )
    }

    /// A refused message resets the session and the batch goes on.
    static func batchContinuesAfterRefusal() async throws {
        let transport = ScriptedTransport(
            [MailFixtures.greeting] + MailFixtures.ehlo + [
                "250 OK", "250 OK", "354 Go ahead", "250 OK queued as A1",
                "250 OK", "550 5.1.1 No such user", "250 Flushed",
                "250 OK", "250 OK", "354 Go ahead", "250 OK queued as A3",
                "221 Bye",
            ]
        )
        let outcomes = await SMTPSession(transport: transport, clientName: "client.example.com").submit([
            try envelope("bounce+a@example.com", ["a@example.org"]),
            try envelope("bounce+b@example.com", ["b@example.org"]),
            try envelope("bounce+c@example.com", ["c@example.org"]),
        ])

        try Expect.equal(
            await transport.commands(),
            [
                "EHLO client.example.com",
                "MAIL FROM:<bounce+a@example.com>", "RCPT TO:<a@example.org>", "DATA",
                "MAIL FROM:<bounce+b@example.com>", "RCPT TO:<b@example.org>", "RSET",
                "MAIL FROM:<bounce+c@example.com>", "RCPT TO:<c@example.org>", "DATA",
                "QUIT",
            ],
            "One login, RSET after the refusal, one QUIT"
        )
        try Expect.equal(outcomes.map(\.isDelivered), [true, false, true], "Delivered around the refusal")
        try Expect.equal(outcomes[2].delivery?.reply.lines, ["OK queued as A3"], "Third queued")
        guard case .refused(.allRecipientsRejected(let rejected)) = outcomes[1] else {
            throw TestFlowAssertionFailure(label: "refused", message: "expected the second message refused")
        }
        try Expect.equal(rejected.first?.reply.code, 550, "Refusal code")
        try Expect.false(outcomes[1].isSafeToRetry, "A 5xx refusal is final")
    }

    /// A connection lost after the data went out: that message is unknown, the rest unsent.
    static func batchStopsWhenConnectionBreaks() async throws {
        let transport = ScriptedTransport(
            [MailFixtures.greeting] + MailFixtures.ehlo + [
                "250 OK", "250 OK", "354 Go ahead", "250 OK",
                "250 OK", "250 OK", "354 Go ahead",
            ]
        )
        let outcomes = await SMTPSession(transport: transport).submit([
            try envelope("bounce@example.com", ["a@example.org"]),
            try envelope("bounce@example.com", ["b@example.org"]),
            try envelope("bounce@example.com", ["c@example.org"]),
        ])

        try Expect.true(outcomes[0].isDelivered, "First delivered")
        guard case .unknown = outcomes[1] else {
            throw TestFlowAssertionFailure(label: "unknown", message: "expected the second message unknown")
        }
        guard case .notSent = outcomes[2] else {
            throw TestFlowAssertionFailure(label: "not-sent", message: "expected the third message not sent")
        }
        try Expect.equal(outcomes.map(\.isSafeToRetry), [false, false, true], "Only the unsent one is safe to resend")
    }

    /// The client groups messages per connection and sends from each bounce address.
    static func clientGroupsPerConnection() async throws {
        let session = [MailFixtures.greeting] + MailFixtures.ehlo
        let accepted = ["250 OK", "250 OK", "354 Go ahead", "250 OK"]
        let transports = [
            ScriptedTransport(session + accepted + accepted + ["221 Bye"]),
            ScriptedTransport(session + accepted + ["221 Bye"]),
        ]
        let counter = Counter()
        let client = SMTPClient(
            configuration: SMTPConfiguration(host: "smtp.example.com"),
            renderer: MailFixtures.renderer(),
            connector: { _ in transports[counter.next() - 1] }
        )

        var messages: [MailMessage] = []
        for name in ["a", "b", "c"] {
            var message = try MailFixtures.message()
            message.to = [try NamedAddress("\(name)@example.org")]
            message.envelopeSender = try EmailAddress("bounce+\(name)@example.com")
            messages.append(message)
        }
        let outcomes = await client.send(messages, messagesPerConnection: 2)

        try Expect.equal(outcomes.map(\.isDelivered), [true, true, true], "All delivered")
        try Expect.equal(
            await transports[0].commands().filter { $0.hasPrefix("MAIL") },
            ["MAIL FROM:<bounce+a@example.com>", "MAIL FROM:<bounce+b@example.com>"],
            "First connection: two messages, bounce addresses"
        )
        try Expect.equal(
            await transports[1].commands().filter { $0.hasPrefix("MAIL") },
            ["MAIL FROM:<bounce+c@example.com>"],
            "Second connection: the rest"
        )
        try Expect.true(await transports[1].closed, "Connection closed")
    }
}
