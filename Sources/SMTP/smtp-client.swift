import Foundation
import Mail
import MailConnection
import Milieu

public struct SMTPClient: Sendable {
    public let configuration: SMTPConfiguration
    public let credentials: (any CredentialProvider)?
    public let connector: MailConnector
    public let renderer: MailRenderer

    public init(
        configuration: SMTPConfiguration,
        credentials: (any CredentialProvider)? = nil,
        renderer: MailRenderer = MailRenderer(),
        connector: @escaping MailConnector = MailServerConfiguration.networkConnector
    ) {
        self.configuration = configuration
        self.credentials = credentials
        self.renderer = renderer
        self.connector = connector
    }

    /// Renders and submits `message`; the envelope sender is `message.bounceAddress`.
    /// With `notifications`, bounce reports are asked for where the server
    /// offers `DSN`, carrying the Message-ID as `ENVID`.
    @discardableResult
    public func send(
        _ message: MailMessage,
        notifications: SMTPDeliveryNotifications? = nil
    ) async throws -> SMTPDelivery {
        let resolved = try await configuration.server.resolveCredentials(using: credentials)
        let message = Self.identified(message)
        let transport = try await connector(configuration.server)

        do {
            let delivery = try await session(transport).submit(
                renderer.data(message),
                from: message.bounceAddress,
                to: message.recipients,
                credentials: resolved,
                envelopeID: message.messageID,
                notifications: notifications
            )
            await transport.close()
            return delivery
        } catch {
            await transport.close()
            throw error
        }
    }

    /// Renders and submits many messages, such as one newsletter per
    /// recipient, reusing each connection for up to `messagesPerConnection`
    /// (servers limit messages per session). One outcome per message, in order.
    ///
    /// `maximumRate` (messages per second, across connections) keeps under a
    /// provider's sending limit; a server that throttles anyway refuses with a
    /// 4xx reply, which `isSafeToRetry`. `notifications` as for one message.
    ///
    /// Never throws. When a connection cannot be opened, that message and all
    /// after it are `notSent`; a connection that breaks mid-batch leaves the
    /// rest of its group `notSent` and the next group opens a new one.
    public func send(
        _ messages: [MailMessage],
        messagesPerConnection: Int = 50,
        maximumRate: Double? = nil,
        notifications: SMTPDeliveryNotifications? = nil
    ) async -> [SMTPSubmission] {
        let resolved: MailCredentials?
        do {
            resolved = try await configuration.server.resolveCredentials(using: credentials)
        } catch {
            return messages.map { _ in .notSent(error) }
        }

        let pacer = maximumRate.map { SMTPPacer(messagesPerSecond: $0) }
        let groupSize = max(1, messagesPerConnection)
        var outcomes: [SMTPSubmission] = []
        outcomes.reserveCapacity(messages.count)
        var start = messages.startIndex
        while start < messages.endIndex {
            let group = messages[start..<min(start + groupSize, messages.endIndex)]
            let transport: any MailTransport
            do {
                transport = try await connector(configuration.server)
            } catch {
                return outcomes + messages[start...].map { _ in .notSent(error) }
            }
            let envelopes = group.map { message in
                let message = Self.identified(message)
                return SMTPEnvelope(
                    data: renderer.data(message),
                    sender: message.bounceAddress,
                    recipients: message.recipients,
                    envelopeID: message.messageID,
                    notifications: notifications
                )
            }
            outcomes += await session(transport).submit(envelopes, credentials: resolved, pacer: pacer)
            await transport.close()
            start = group.endIndex
        }
        return outcomes
    }

    /// Gives the message its Message-ID before rendering, so the `ENVID` and
    /// the header a bounce returns are the same identifier.
    static func identified(
        _ message: MailMessage
    ) -> MailMessage {
        guard message.messageID == nil else {
            return message
        }
        var message = message
        message.messageID = "\(UUID().uuidString)@\(message.from.address.domain)"
        return message
    }

    private func session(
        _ transport: any MailTransport
    ) -> SMTPSession {
        SMTPSession(
            transport: transport,
            clientName: configuration.clientName,
            startTLS: configuration.server.security == .startTLS
        )
    }

    /// Connects, upgrades and logs in, then quits without sending.
    @discardableResult
    public func verify() async throws -> Set<String> {
        let resolved = try await configuration.server.resolveCredentials(using: credentials)
        let transport = try await connector(configuration.server)
        do {
            let extensions = try await session(transport).verify(credentials: resolved)
            await transport.close()
            return extensions
        } catch {
            await transport.close()
            throw error
        }
    }
}
