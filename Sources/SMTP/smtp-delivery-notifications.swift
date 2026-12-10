import Foundation
import Mail

/// What bounce reports to ask for (RFC 3461), sent only to servers that offer
/// the `DSN` extension; elsewhere the message goes without them.
public struct SMTPDeliveryNotifications: Sendable, Equatable {
    public enum Event: String, Sendable, Hashable, Comparable {
        case success = "SUCCESS"
        case failure = "FAILURE"
        case delay = "DELAY"

        public static func < (
            lhs: Event,
            rhs: Event
        ) -> Bool {
            lhs.rawValue < rhs.rawValue
        }
    }

    public enum Content: String, Sendable {
        /// Only the headers come back: enough to match the bounce, without the newsletter.
        case headers = "HDRS"
        case full = "FULL"
    }

    /// Events to report per recipient; empty asks for none (`NOTIFY=NEVER`).
    public var notify: Set<Event>
    /// What of the message a report returns; the server decides when `nil`.
    public var returning: Content?
    /// Sends `ORCPT`, so a report names the address as given even after forwarding.
    public var originalRecipient: Bool

    public init(
        notify: Set<Event> = [.failure],
        returning: Content? = .headers,
        originalRecipient: Bool = true
    ) {
        self.notify = notify
        self.returning = returning
        self.originalRecipient = originalRecipient
    }

    /// Failures only, headers only: what bulk mail wants.
    public static let failures = SMTPDeliveryNotifications()

    /// ` RET=HDRS ENVID=…` for `MAIL FROM`; an identifier that would be longer
    /// than RFC 3461's 100 characters once encoded is left out.
    func mailParameters(
        envelopeID: String?
    ) -> String {
        var parameters = ""
        if let returning {
            parameters += " RET=\(returning.rawValue)"
        }
        if let envelopeID {
            let encoded = Self.xtext(envelopeID)
            if !encoded.isEmpty, encoded.count <= 100 {
                parameters += " ENVID=\(encoded)"
            }
        }
        return parameters
    }

    /// ` NOTIFY=FAILURE ORCPT=rfc822;…` for `RCPT TO`.
    func recipientParameters(
        _ recipient: EmailAddress
    ) -> String {
        let events = notify.isEmpty ? "NEVER" : notify.sorted().map(\.rawValue).joined(separator: ",")
        var parameters = " NOTIFY=\(events)"
        if originalRecipient {
            parameters += " ORCPT=rfc822;\(Self.xtext(recipient.raw))"
        }
        return parameters
    }

    /// RFC 3461 §4: printable ASCII except `+` and `=` as is, everything else `+HH`.
    static func xtext(
        _ text: String
    ) -> String {
        var output = ""
        for byte in text.utf8 {
            if (33...126).contains(byte), byte != UInt8(ascii: "+"), byte != UInt8(ascii: "=") {
                output.append(Character(Unicode.Scalar(byte)))
            } else {
                output += "+" + String(byte, radix: 16, uppercase: true).leftPadded(2)
            }
        }
        return output
    }
}

private extension String {
    func leftPadded(
        _ width: Int
    ) -> String {
        count >= width ? self : String(repeating: "0", count: width - count) + self
    }
}
