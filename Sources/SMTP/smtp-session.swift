import Foundation
import Mail
import MailConnection

public struct SMTPDelivery: Sendable, Equatable {
    public let accepted: [EmailAddress]
    public let rejected: [SMTPRecipientRejection]
    /// The server's reply to the end of `DATA`, usually carrying a queue id.
    public let reply: SMTPReply
}

/// Submission over an open transport: greeting, `EHLO`, `AUTH PLAIN`, then one
/// envelope and `DATA` per message, `QUIT`.
public struct SMTPSession: Sendable {
    public let transport: any MailTransport
    public let clientName: String
    /// Upgrade with `STARTTLS` after the first `EHLO`, refusing a server that does not offer it.
    public let startTLS: Bool

    public init(
        transport: any MailTransport,
        clientName: String = "localhost",
        startTLS: Bool = false
    ) {
        self.transport = transport
        self.clientName = clientName
        self.startTLS = startTLS
    }

    /// One message. `notifications` asks for bounce reports (RFC 3461) when
    /// the server offers `DSN`, with `envelopeID` echoed back in them.
    public func submit(
        _ message: Data,
        from sender: EmailAddress,
        to recipients: [EmailAddress],
        credentials: MailCredentials? = nil,
        envelopeID: String? = nil,
        notifications: SMTPDeliveryNotifications? = nil
    ) async throws -> SMTPDelivery {
        guard !recipients.isEmpty else {
            throw SMTPError.noRecipients
        }

        let hello = try await open(credentials: credentials)
        let envelope = SMTPEnvelope(
            data: message,
            sender: sender,
            recipients: recipients,
            envelopeID: envelopeID,
            notifications: notifications
        )

        let delivery: SMTPDelivery
        do {
            delivery = try await transaction(envelope, offersDSN: Self.extensions(hello).contains("DSN"))
        } catch SMTPError.allRecipientsRejected(let rejected) {
            _ = try? await command("QUIT", expecting: 221)
            throw SMTPError.allRecipientsRejected(rejected)
        } catch let interrupted as InterruptedAfterData {
            throw interrupted.underlying
        }

        _ = try? await command("QUIT", expecting: 221)
        return delivery
    }

    /// Submits each envelope in turn over this one connection: one login, then
    /// a transaction per message, `RSET` after a refused one, one `QUIT`.
    /// With a `pacer`, each transaction waits for its slot first.
    ///
    /// Never throws: a refusal is that message's outcome and the batch goes
    /// on; a broken connection ends it, and the messages not yet handed over
    /// are `notSent` so they can be retried without sending anything twice.
    public func submit(
        _ envelopes: [SMTPEnvelope],
        credentials: MailCredentials? = nil,
        pacer: SMTPPacer? = nil
    ) async -> [SMTPSubmission] {
        let offersDSN: Bool
        do {
            offersDSN = Self.extensions(try await open(credentials: credentials)).contains("DSN")
        } catch {
            return envelopes.map { _ in .notSent(error) }
        }

        var outcomes: [SMTPSubmission] = []
        outcomes.reserveCapacity(envelopes.count)
        for envelope in envelopes {
            guard !envelope.recipients.isEmpty else {
                outcomes.append(.refused(.noRecipients))
                continue
            }
            await pacer?.wait()
            do {
                outcomes.append(.delivered(try await transaction(envelope, offersDSN: offersDSN)))
                continue
            } catch let error as SMTPError where error.leavesSessionUsable {
                outcomes.append(.refused(error))
            } catch let interrupted as InterruptedAfterData {
                outcomes.append(.unknown(interrupted.underlying))
                return Self.finish(outcomes, count: envelopes.count, error: interrupted.underlying)
            } catch {
                outcomes.append(.notSent(error))
                return Self.finish(outcomes, count: envelopes.count, error: error)
            }

            // RFC 5321 §4.1.1.5: abandon the refused transaction before the next.
            do {
                try await command("RSET", expecting: 250)
            } catch {
                return Self.finish(outcomes, count: envelopes.count, error: error)
            }
        }

        _ = try? await command("QUIT", expecting: 221)
        return outcomes
    }

    /// Fills the rest of a broken batch with `notSent`.
    private static func finish(
        _ outcomes: [SMTPSubmission],
        count: Int,
        error: any Error
    ) -> [SMTPSubmission] {
        outcomes + Array(repeating: .notSent(error), count: count - outcomes.count)
    }

    /// `MAIL FROM`, `RCPT TO` per recipient, `DATA`, on an open session; with
    /// DSN parameters when asked for and offered. A failure after the data
    /// went out is `InterruptedAfterData`: the server may have accepted it.
    private func transaction(
        _ envelope: SMTPEnvelope,
        offersDSN: Bool
    ) async throws -> SMTPDelivery {
        let notifications = offersDSN ? envelope.notifications : nil
        let mailParameters = notifications?.mailParameters(envelopeID: envelope.envelopeID) ?? ""
        try await command("MAIL FROM:<\(envelope.sender.raw)>\(mailParameters)", expecting: 250, label: "MAIL FROM")

        var accepted: [EmailAddress] = []
        var rejected: [SMTPRecipientRejection] = []
        for recipient in envelope.recipients {
            let parameters = notifications?.recipientParameters(recipient) ?? ""
            try await transport.writeLine("RCPT TO:<\(recipient.raw)>\(parameters)")
            let reply = try await SMTPReply.read(from: transport)
            if reply.code == 250 || reply.code == 251 {
                accepted.append(recipient)
            } else {
                rejected.append(SMTPRecipientRejection(recipient: recipient, reply: reply))
            }
        }
        guard !accepted.isEmpty else {
            throw SMTPError.allRecipientsRejected(rejected)
        }

        try await command("DATA", expecting: 354)
        try await transport.write(Self.dotStuffed(envelope.data) + Data(".\r\n".utf8))
        let delivered: SMTPReply
        do {
            delivered = try await SMTPReply.read(from: transport)
        } catch {
            throw InterruptedAfterData(underlying: error)
        }
        try expect(delivered, 250, after: "message data")
        return SMTPDelivery(accepted: accepted, rejected: rejected, reply: delivered)
    }

    /// Greeting, `EHLO`, `STARTTLS` and login, then `QUIT`, without sending:
    /// checks that an account can submit. Returns the server's extensions.
    @discardableResult
    public func verify(
        credentials: MailCredentials? = nil
    ) async throws -> Set<String> {
        let hello = try await open(credentials: credentials)
        _ = try? await command("QUIT", expecting: 221)
        return Self.extensions(hello)
    }

    /// Greeting, `EHLO`, the optional `STARTTLS` upgrade and login; the last `EHLO` reply.
    @discardableResult
    private func open(
        credentials: MailCredentials?
    ) async throws -> SMTPReply {
        try expect(try await SMTPReply.read(from: transport), 220, after: "greeting")
        var hello = try await command("EHLO \(clientName)", expecting: 250)

        if startTLS {
            guard Self.extensions(hello).contains("STARTTLS") else {
                throw MailConnectionError.startTLSUnavailable
            }
            try await command("STARTTLS", expecting: 220)
            try await transport.startTLS()
            // RFC 3207 §4.2: forget what was learned before the handshake.
            hello = try await command("EHLO \(clientName)", expecting: 250)
        }

        if let credentials {
            let mechanisms = hello.lines
                .first { $0.uppercased().hasPrefix("AUTH ") }?
                .uppercased()
                .split(separator: " ")
                .dropFirst()
                .map(String.init) ?? []
            guard mechanisms.contains(MailSASL.plainMechanism) else {
                throw SMTPError.authenticationUnsupported(advertised: mechanisms)
            }
            try await command(
                "AUTH \(MailSASL.plainMechanism) \(MailSASL.plain(credentials))",
                expecting: 235,
                label: "AUTH PLAIN"
            )
        }

        return hello
    }

    /// Extension keywords from an `EHLO` reply, uppercased; the first line is the greeting.
    static func extensions(
        _ hello: SMTPReply
    ) -> Set<String> {
        Set(hello.lines.dropFirst().compactMap { $0.split(separator: " ").first.map { $0.uppercased() } })
    }

    /// Doubles leading dots (RFC 5321 §4.5.2) and ensures a final CRLF.
    public static func dotStuffed(
        _ message: Data
    ) -> Data {
        var output = Data(capacity: message.count + 64)
        var atLineStart = true
        for byte in message {
            if atLineStart && byte == UInt8(ascii: ".") {
                output.append(byte)
            }
            output.append(byte)
            atLineStart = byte == UInt8(ascii: "\n")
        }
        if !output.isEmpty && !output.ends(with: Data("\r\n".utf8)) {
            output.append(contentsOf: Array("\r\n".utf8))
        }
        return output
    }

    @discardableResult
    private func command(
        _ line: String,
        expecting code: Int,
        label: String? = nil
    ) async throws -> SMTPReply {
        try await transport.writeLine(line)
        let reply = try await SMTPReply.read(from: transport)
        try expect(reply, code, after: label ?? line)
        return reply
    }

    private func expect(
        _ reply: SMTPReply,
        _ code: Int,
        after command: String
    ) throws {
        guard reply.code == code else {
            throw SMTPError.unexpectedReply(command: command, reply: reply)
        }
    }
}

/// The connection failed after the message data was written, before the
/// server's reply: the message may have been accepted.
private struct InterruptedAfterData: Error {
    let underlying: any Error
}

private extension SMTPError {
    /// A refusal the server answered cleanly, after which `RSET` continues the
    /// session; `421` means the server is closing it.
    var leavesSessionUsable: Bool {
        switch self {
        case .unexpectedReply(_, let reply):
            return reply.code != 421
        case .allRecipientsRejected, .noRecipients:
            return true
        case .malformedReply, .authenticationUnsupported:
            return false
        }
    }
}

private extension Data {
    func ends(
        with suffix: Data
    ) -> Bool {
        count >= suffix.count && self[(endIndex - suffix.count)...].elementsEqual(suffix)
    }
}
