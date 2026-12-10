import Foundation

/// The list a message belongs to, for bulk mail such as a newsletter:
/// `List-Id` (RFC 2919) and how to leave it (RFC 2369, RFC 8058).
///
/// Gmail and Yahoo require one-click unsubscribe of bulk senders, and RFC 8058
/// requires the DKIM signature to cover `List-Unsubscribe` and
/// `List-Unsubscribe-Post`; signing is the sending server's job.
public struct MailList: Codable, Hashable, Sendable {
    public var id: MailListID?
    /// The human name before the identifier: `Nieuws <news.example.org>`.
    public var name: String?
    public var unsubscribe: MailUnsubscribe?

    public init(
        id: MailListID? = nil,
        name: String? = nil,
        unsubscribe: MailUnsubscribe? = nil
    ) {
        self.id = id
        self.name = name
        self.unsubscribe = unsubscribe
    }

    /// `List-Id`, `List-Unsubscribe` and `List-Unsubscribe-Post`, for what is set.
    public var headerFields: [MailHeaderField] {
        var fields: [MailHeaderField] = []
        if let id {
            let name = name?.trimmingCharacters(in: .whitespaces)
            let value = name.map { $0.isEmpty ? "<\(id.raw)>" : "\(MIMEEncoding.displayName($0)) <\(id.raw)>" } ?? "<\(id.raw)>"
            fields.append(MailHeaderField("List-Id", value))
        }
        if let unsubscribe {
            fields += unsubscribe.headerFields
        }
        return fields
    }

    /// From received headers; `nil` when neither `List-Id` nor a usable
    /// `List-Unsubscribe` is present.
    public static func parse(
        _ headers: MailHeaders
    ) -> MailList? {
        var list = MailList(unsubscribe: MailUnsubscribe.parse(headers))
        if let header = headers["List-Id"] {
            let (name, id) = splitListID(header)
            list.id = try? MailListID(id)
            list.name = list.id == nil ? nil : name
        }
        return list.id == nil && list.unsubscribe == nil ? nil : list
    }

    /// `Nieuws <news.example.org>` → (`Nieuws`, `news.example.org`); a bare
    /// identifier has no name.
    private static func splitListID(
        _ header: String
    ) -> (String?, String) {
        guard let open = header.lastIndex(of: "<"),
              let close = header[open...].firstIndex(of: ">")
        else {
            return (nil, header.trimmingCharacters(in: .whitespaces))
        }
        let id = String(header[header.index(after: open)..<close])
        var name = MIMEEncoding.decodeEncodedWords(String(header[..<open]))
            .trimmingCharacters(in: .whitespaces)
        if name.count >= 2, name.first == "\"", name.last == "\"" {
            name = String(name.dropFirst().dropLast()).replacingOccurrences(of: "\\\"", with: "\"")
        }
        return (name.isEmpty ? nil : name, id)
    }
}
