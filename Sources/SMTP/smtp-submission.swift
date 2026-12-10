import Errors
import Foundation
import Mail

/// One rendered message and its SMTP envelope, for a batch.
public struct SMTPEnvelope: Sendable {
    public let data: Data
    /// `MAIL FROM`: where bounces go.
    public let sender: EmailAddress
    public let recipients: [EmailAddress]
    /// RFC 3461 `ENVID`: comes back in bounce reports for this message.
    public let envelopeID: String?
    /// Bounce reports to ask for; sent only when the server offers `DSN`.
    public let notifications: SMTPDeliveryNotifications?

    public init(
        data: Data,
        sender: EmailAddress,
        recipients: [EmailAddress],
        envelopeID: String? = nil,
        notifications: SMTPDeliveryNotifications? = nil
    ) {
        self.data = data
        self.sender = sender
        self.recipients = recipients
        self.envelopeID = envelopeID
        self.notifications = notifications
    }
}

/// What happened to one message of a batch.
public enum SMTPSubmission: Sendable {
    /// Accepted for delivery; `rejected` lists recipients refused individually.
    case delivered(SMTPDelivery)
    /// The server refused it cleanly: not delivered, and the batch went on.
    /// Retrying helps only for a 4xx reply (`error.errorDisposition == .transient`).
    case refused(SMTPError)
    /// The connection failed after the data was sent and before the reply:
    /// it may have been delivered. Don't resend without checking.
    case unknown(any Error)
    /// Never handed to the server (connection, login, or an earlier failure
    /// broke the session). Safe to send again.
    case notSent(any Error)

    public var delivery: SMTPDelivery? {
        if case .delivered(let delivery) = self {
            return delivery
        }
        return nil
    }

    public var isDelivered: Bool {
        delivery != nil
    }

    /// Never reached the server, so sending again cannot duplicate it.
    public var isSafeToRetry: Bool {
        switch self {
        case .notSent:
            return true
        case .refused(let error):
            return error.errorDisposition == .transient
        case .delivered, .unknown:
            return false
        }
    }
}
