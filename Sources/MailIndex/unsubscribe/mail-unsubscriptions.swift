import Foundation
import Mail
import SQLite

/// One sender or list that can be left, from the newest message that offers a method.
public struct MailUnsubscribeCandidate: Sendable, Equatable {
    /// The list identifier, else the sender's address.
    public let key: String
    public let isList: Bool
    public let name: String?
    public let count: Int
    public let last: Date?
    public let unsubscribe: MailUnsubscribe
    /// Recipients of that newest message: which of your addresses is subscribed.
    public let recipients: [String]
    /// What was done for this key before, if anything.
    public let previous: MailUnsubscription?

    /// The method `MailUnsubscriber` uses, given whether mailto is allowed.
    public func method(
        allowingMailto: Bool
    ) -> MailUnsubscription.Method {
        if unsubscribe.oneClick {
            return .oneClick
        }
        if allowingMailto, unsubscribe.mailto != nil {
            return .mailto
        }
        return unsubscribe.url != nil ? .link : .mailto
    }
}

/// What was done to leave one sender or list. Durable: syncing never touches it.
public struct MailUnsubscription: Sendable, Equatable {
    public enum Method: String, Sendable, Equatable {
        /// RFC 8058 POST; done when the server answered 2xx.
        case oneClick = "one-click"
        /// A message sent to the list's unsubscribe address.
        case mailto
        /// A web page the person has to open; never done on its own.
        case link
    }

    public enum Outcome: Sendable, Equatable {
        case done
        /// Needs a person: open the link, or allow mailto.
        case manual(String)
        case failed(String)

        var text: String {
            switch self {
            case .done: return "done"
            case .manual(let note): return "manual: \(note)"
            case .failed(let reason): return "failed: \(reason)"
            }
        }

        init(
            _ text: String
        ) {
            if text == "done" {
                self = .done
            } else if text.hasPrefix("manual: ") {
                self = .manual(String(text.dropFirst(8)))
            } else {
                self = .failed(text.hasPrefix("failed: ") ? String(text.dropFirst(8)) : text)
            }
        }
    }

    public let key: String
    public let method: Method
    /// The URL or `mailto:` URI used.
    public let target: String
    public let at: Date
    public let outcome: Outcome

    public init(
        key: String,
        method: Method,
        target: String,
        at: Date = Date(),
        outcome: Outcome
    ) {
        self.key = key
        self.method = method
        self.target = target
        self.at = at
        self.outcome = outcome
    }

    public var isDone: Bool {
        outcome == .done
    }
}

extension MailIndex {
    /// Senders and lists under `filter` that offer a way out, largest first:
    /// grouped by list identifier, else by sender, each with the method of
    /// its newest message.
    public func unsubscribeCandidates(
        _ filter: MailIndexFilter = MailIndexFilter(),
        limit: Int = 50
    ) throws -> [MailUnsubscribeCandidate] {
        let (condition, bindings) = filter.clause()
        let rows = try database.query(
            """
            SELECT key, is_list, from_name, n, last, unsubscribe_url, unsubscribe_mailto, unsubscribe_one_click, mailbox, uid
            FROM (
                SELECT COALESCE(m.list_id, m.from_address) AS key,
                       m.list_id IS NOT NULL AS is_list,
                       m.from_name, m.unsubscribe_url, m.unsubscribe_mailto, m.unsubscribe_one_click,
                       m.mailbox, m.uid,
                       COUNT(*) OVER (PARTITION BY COALESCE(m.list_id, m.from_address)) AS n,
                       MAX(m.received_at) OVER (PARTITION BY COALESCE(m.list_id, m.from_address)) AS last,
                       ROW_NUMBER() OVER (
                           PARTITION BY COALESCE(m.list_id, m.from_address)
                           ORDER BY m.received_at DESC, m.uid DESC
                       ) AS position
                FROM messages m
                WHERE \(condition) AND m.unsubscribable = 1
                  AND (m.unsubscribe_url IS NOT NULL OR m.unsubscribe_mailto IS NOT NULL)
                  AND COALESCE(m.list_id, m.from_address) IS NOT NULL
            )
            WHERE position = 1
            ORDER BY n DESC, key
            LIMIT ?
            """,
            bindings + [.integer(Int64(max(1, limit)))]
        )
        let previous = Dictionary(
            try unsubscriptions().map { ($0.key, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        return try rows.compactMap { row in
            guard let key = row[0].string,
                  let unsubscribe = try? MailUnsubscribe(.init(
                      url: row[5].string,
                      mailto: row[6].string,
                      oneClick: row[7].int == 1
                  ))
            else {
                return nil
            }
            let recipients = try database.query(
                "SELECT address FROM recipients WHERE mailbox = ? AND uid = ? ORDER BY address",
                [row[8], row[9]]
            ).compactMap { $0[0].string }
            return MailUnsubscribeCandidate(
                key: key,
                isList: row[1].int == 1,
                name: row[2].string,
                count: row[3].int ?? 0,
                last: row[4].double.map(Date.init(timeIntervalSince1970:)),
                unsubscribe: unsubscribe,
                recipients: recipients,
                previous: previous[key]
            )
        }
    }

    /// Keeps the latest attempt per key.
    public func record(
        _ unsubscription: MailUnsubscription
    ) throws {
        try database.run(
            "INSERT OR REPLACE INTO unsubscriptions (key, method, target, at, outcome) VALUES (?, ?, ?, ?, ?)",
            .text(unsubscription.key), .text(unsubscription.method.rawValue), .text(unsubscription.target),
            SQLiteValue(unsubscription.at), .text(unsubscription.outcome.text)
        )
    }

    /// Newest first.
    public func unsubscriptions() throws -> [MailUnsubscription] {
        try database.query("SELECT key, method, target, at, outcome FROM unsubscriptions ORDER BY at DESC").compactMap { row in
            guard let key = row[0].string, let method = row[1].string.flatMap(MailUnsubscription.Method.init(rawValue:)) else {
                return nil
            }
            return MailUnsubscription(
                key: key,
                method: method,
                target: row[2].string ?? "",
                at: Date(timeIntervalSince1970: row[3].double ?? 0),
                outcome: .init(row[4].string ?? "")
            )
        }
    }
}
