import Foundation

/// A message read from a server or file: decoded headers, bodies and attachments.
public struct ReceivedMessage: Sendable, Equatable {
    public let root: ParsedPart
    public let from: [NamedAddress]
    public let to: [NamedAddress]
    public let cc: [NamedAddress]
    public let replyTo: [NamedAddress]
    public let subject: String?
    public let date: Date?
    /// Without angle brackets.
    public let messageID: String?
    public let inReplyTo: String?
    public let references: [String]
    public let text: String?
    public let html: String?
    public let attachments: [MailAttachment]

    public var headers: MailHeaders {
        root.headers
    }

    /// `List-Id` and the unsubscribe methods, when the message came from a list.
    public var list: MailList? {
        MailList.parse(headers)
    }

    /// The delivery status report, when this message is a standard bounce (RFC 3464).
    public var deliveryStatus: DeliveryStatusReport? {
        DeliveryStatusReport(root)
    }

    public init(
        parsing data: Data
    ) {
        let root = MIMEParser.parse(data)
        let headers = root.headers
        self.root = root
        self.from = headers["From"].map(NamedAddress.parseList) ?? []
        self.to = headers["To"].map(NamedAddress.parseList) ?? []
        self.cc = headers["Cc"].map(NamedAddress.parseList) ?? []
        self.replyTo = headers["Reply-To"].map(NamedAddress.parseList) ?? []
        self.subject = headers.text("Subject")
        self.date = headers["Date"].flatMap(MailDate.parse)
        self.messageID = headers["Message-ID"].flatMap { Self.messageIDs($0).first }
        self.inReplyTo = headers["In-Reply-To"].flatMap { Self.messageIDs($0).first }
        self.references = headers["References"].map(Self.messageIDs) ?? []

        var texts: [String] = []
        var htmls: [String] = []
        var attachments: [MailAttachment] = []
        for leaf in root.leaves {
            switch Self.role(leaf) {
            case .text: texts.append(leaf.text)
            case .html: htmls.append(leaf.text)
            case .file: attachments.append(Self.attachment(leaf))
            }
        }
        self.text = texts.isEmpty ? nil : texts.joined(separator: "\n")
        self.html = htmls.isEmpty ? nil : htmls.joined(separator: "\n")
        self.attachments = attachments
    }

    /// `<a@b> <c@d>` → `["a@b", "c@d"]`.
    static func messageIDs(
        _ header: String
    ) -> [String] {
        header
            .split(separator: "<")
            .compactMap { piece in
                piece.split(separator: ">", maxSplits: 1).first.map(String.init)
            }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    enum LeafRole: Equatable {
        case text
        case html
        case file
    }

    /// A leaf is body text when it is `text/plain` or `text/html` without a
    /// filename and not marked `attachment`. Apple Mail splits an HTML body
    /// around attached files into several such fragments; they join into one
    /// body instead of becoming `part.html` attachments. Everything else (named
    /// or `attachment` parts, unnamed calendars, forwarded messages, images)
    /// is a file.
    static func role(
        _ leaf: ParsedPart
    ) -> LeafRole {
        guard leaf.disposition?.value != "attachment", leaf.filename == nil else {
            return .file
        }
        switch leaf.contentType.value {
        case "text/plain": return .text
        case "text/html": return .html
        default: return .file
        }
    }

    /// A file part; `inline` when it carries a `Content-ID` for an HTML body to
    /// reference (`cid:`) and is not marked `attachment`, such as a signature logo.
    private static func attachment(
        _ part: ParsedPart
    ) -> MailAttachment {
        let contentID = part.headers["Content-ID"].flatMap { messageIDs($0).first }
        let disposition: MailAttachment.Disposition
        if part.disposition?.value != "attachment", let contentID {
            disposition = .inline(contentID: contentID)
        } else {
            disposition = .attachment
        }
        return MailAttachment(
            filename: part.filename ?? "part" + (Self.fileExtensions[part.contentType.value].map { ".\($0)" } ?? ""),
            contentType: part.contentType.value,
            data: part.body,
            disposition: disposition
        )
    }

    /// Extensions for unnamed parts, so a saved part opens with the right application.
    static let fileExtensions: [String: String] = [
        "message/rfc822": "eml",
        "message/delivery-status": "txt",
        "message/disposition-notification": "txt",
        "text/plain": "txt",
        "text/html": "html",
        "text/calendar": "ics",
        "application/pdf": "pdf",
        "image/png": "png",
        "image/jpeg": "jpg",
        "image/gif": "gif",
        "application/zip": "zip",
    ]
}
