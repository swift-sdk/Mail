import Foundation
import Primitives

/// An RFC 3463 enhanced status code such as `5.1.1`: class, subject, detail.
public struct DeliveryStatusCode: CodableInvariant, Hashable, Sendable, CustomStringConvertible {
    public enum Kind: Int, Sendable {
        case success = 2
        /// Temporary; the sender may retry.
        case persistentTransient = 4
        /// Retrying the same message will fail again.
        case permanentFailure = 5
    }

    public enum Error: Swift.Error, Sendable, Equatable {
        case malformed(String)
    }

    public let raw: String

    /// `5.1.1`, or the first word of `5.1.1 (user unknown)`.
    public init(
        _ raw: String
    ) throws(Error) {
        let candidate = raw
            .trimmingCharacters(in: .whitespaces)
            .split(separator: " ", maxSplits: 1)
            .first
            .map(String.init) ?? ""
        let pieces = candidate.split(separator: ".", omittingEmptySubsequences: false)
        guard pieces.count == 3,
              let first = pieces.first, let code = Int(first), Kind(rawValue: code) != nil,
              pieces.dropFirst().allSatisfy({ (1...3).contains($0.count) && $0.allSatisfy { $0.isASCII && $0.isNumber } })
        else {
            throw .malformed(raw)
        }
        self.raw = candidate
    }

    /// The first digit: success, temporary or permanent.
    public var kind: Kind {
        Kind(rawValue: Int(raw.prefix(1))!)!
    }

    /// `1` in `5.1.1`: addressing.
    public var subject: Int {
        Int(raw.split(separator: ".")[1])!
    }

    public var detail: Int {
        Int(raw.split(separator: ".")[2])!
    }

    public var description: String {
        raw
    }
}

/// The `Action` of one recipient in a delivery status notification (RFC 3464 §2.3.3).
public enum DeliveryAction: Hashable, Sendable {
    case failed
    case delayed
    case delivered
    case relayed
    case expanded
    case other(String)

    public init(
        _ text: String
    ) {
        let value = text.trimmingCharacters(in: .whitespaces).lowercased()
        switch value.split(separator: " ").first.map(String.init) ?? value {
        case "failed": self = .failed
        case "delayed": self = .delayed
        case "delivered": self = .delivered
        case "relayed": self = .relayed
        case "expanded": self = .expanded
        default: self = .other(value)
        }
    }
}

/// One recipient's fields in a delivery status notification.
public struct DeliveryStatusRecipient: Sendable, Equatable {
    /// `Final-Recipient` without its address type (`rfc822;`).
    public let finalRecipient: String
    /// `finalRecipient` as an address, when it is one.
    public let address: EmailAddress?
    /// `Original-Recipient`, as the sender gave it, when the MTA kept it.
    public let originalRecipient: EmailAddress?
    public let action: DeliveryAction
    public let status: DeliveryStatusCode?
    /// `Diagnostic-Code` without its type (`smtp;`), usually the remote server's reply.
    public let diagnostic: String?
    /// `Remote-MTA` without its type (`dns;`).
    public let remoteMTA: String?
    public let lastAttempt: Date?
    public let fields: MailHeaders

    public init(
        _ fields: MailHeaders
    ) {
        self.fields = fields
        self.finalRecipient = fields["Final-Recipient"].map(DeliveryStatusReport.typedValue) ?? ""
        self.address = DeliveryStatusReport.address(finalRecipient)
        self.originalRecipient = fields["Original-Recipient"]
            .map(DeliveryStatusReport.typedValue)
            .flatMap(DeliveryStatusReport.address)
        self.action = DeliveryAction(fields["Action"] ?? "")
        self.status = fields["Status"].flatMap { try? DeliveryStatusCode($0) }
        self.diagnostic = fields["Diagnostic-Code"].map(DeliveryStatusReport.typedValue)
        self.remoteMTA = fields["Remote-MTA"].map(DeliveryStatusReport.typedValue)
        self.lastAttempt = fields["Last-Attempt-Date"].flatMap(MailDate.parse)
    }

    /// Failed with a permanent (5.x.x) status, or failed without a status:
    /// the address should be suppressed. A delay or a 4.x.x failure is not.
    public var isPermanentFailure: Bool {
        guard action == .failed else {
            return false
        }
        return status.map { $0.kind == .permanentFailure } ?? true
    }
}

/// A delivery status notification (bounce), RFC 3464: a `multipart/report`
/// with `report-type=delivery-status`, its per-recipient results, and the
/// headers of the message that bounced when the report returns them.
///
/// Only standard reports: bounces written as free text by older servers yield `nil`.
public struct DeliveryStatusReport: Sendable, Equatable {
    public let reportingMTA: String?
    /// `Original-Envelope-Id`: the `ENVID` the sender gave, when it did.
    public let originalEnvelopeID: String?
    public let arrivalDate: Date?
    public let recipients: [DeliveryStatusRecipient]
    /// Headers of the returned message (`message/rfc822` or `text/rfc822-headers`).
    public let returnedHeaders: MailHeaders?

    /// Finds the report in `root` or any part below it.
    public init?(
        _ root: ParsedPart
    ) {
        guard let report = Self.report(in: root),
              let status = report.parts.first(where: { Self.statusTypes.contains($0.contentType.value) })
        else {
            return nil
        }

        let groups = Self.fieldGroups(status.text)
        let perMessage = MailHeaders(groups.filter { $0["Final-Recipient"] == nil }.flatMap(\.fields))
        self.reportingMTA = perMessage["Reporting-MTA"].map(Self.typedValue)
        self.originalEnvelopeID = perMessage["Original-Envelope-Id"]?.trimmingCharacters(in: .whitespaces)
        self.arrivalDate = perMessage["Arrival-Date"].flatMap(MailDate.parse)
        self.recipients = groups.filter { $0["Final-Recipient"] != nil }.map(DeliveryStatusRecipient.init)

        if let returned = report.parts.first(where: { Self.messageTypes.contains($0.contentType.value) }) {
            self.returnedHeaders = MailHeaders.parse(MIMEParser.splitHead(returned.body).0)
        } else if let returned = report.parts.first(where: { Self.headerTypes.contains($0.contentType.value) }) {
            self.returnedHeaders = MailHeaders.parse(returned.body)
        } else {
            self.returnedHeaders = nil
        }
    }

    /// The bounced message's `Message-ID`, without angle brackets: the link back to what was sent.
    public var originalMessageID: String? {
        returnedHeaders?["Message-ID"].flatMap { ReceivedMessage.messageIDs($0).first }
    }

    /// Recipients that should be suppressed.
    public var permanentFailures: [DeliveryStatusRecipient] {
        recipients.filter(\.isPermanentFailure)
    }

    static let statusTypes: Set<String> = ["message/delivery-status", "message/global-delivery-status"]
    static let messageTypes: Set<String> = ["message/rfc822", "message/global"]
    static let headerTypes: Set<String> = ["text/rfc822-headers", "message/global-headers"]

    private static func report(
        in part: ParsedPart
    ) -> ParsedPart? {
        if part.contentType.value == "multipart/report",
           part.parts.contains(where: { statusTypes.contains($0.contentType.value) })
        {
            return part
        }
        for child in part.parts {
            if let found = report(in: child) {
                return found
            }
        }
        return nil
    }

    /// Field blocks separated by empty lines (RFC 3464 §2.1).
    private static func fieldGroups(
        _ text: String
    ) -> [MailHeaders] {
        text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: "\n\n")
            .map { MailHeaders.parse(Data($0.utf8)) }
            .filter { !$0.fields.isEmpty }
    }

    /// `rfc822; a@example.org` → `a@example.org`; a value without a type is kept whole.
    static func typedValue(
        _ value: String
    ) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        guard let semicolon = trimmed.firstIndex(of: ";") else {
            return trimmed
        }
        return trimmed[trimmed.index(after: semicolon)...].trimmingCharacters(in: .whitespaces)
    }

    static func address(
        _ value: String
    ) -> EmailAddress? {
        var candidate = value.trimmingCharacters(in: .whitespaces)
        if candidate.hasPrefix("<"), candidate.hasSuffix(">") {
            candidate = String(candidate.dropFirst().dropLast())
        }
        return try? EmailAddress(candidate)
    }
}
