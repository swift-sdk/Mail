import Foundation
import Mail

/// A delivery status report found in a mailbox.
public struct IMAPDeliveryReport: Sendable, Equatable {
    public let uid: IMAPUID
    /// When the report arrived (the message's `Date`).
    public let date: Date?
    public let report: DeliveryStatusReport
}

extension IMAPSession {
    /// Standard bounce reports (RFC 3464) among the messages of the selected
    /// mailbox matching `query`, oldest first. The server narrows to
    /// `Content-Type` headers containing `report`; each candidate is fetched
    /// without setting `\Seen` and parsed, and messages that are no report are
    /// left out. `limit` keeps the newest candidates.
    public func deliveryReports(
        _ query: IMAPSearch = .all,
        limit: Int? = nil
    ) async throws -> [IMAPDeliveryReport] {
        var uids = try await search(.and([query, .header("Content-Type", "report")]))
        if let limit {
            uids = Array(uids.suffix(max(0, limit)))
        }
        let messages = try await raws(uids)
        return uids.compactMap { uid in
            guard let data = messages[uid] else {
                return nil
            }
            let message = ReceivedMessage(parsing: data)
            return message.deliveryStatus.map { IMAPDeliveryReport(uid: uid, date: message.date, report: $0) }
        }
    }
}
