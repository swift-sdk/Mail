import Foundation
import Primitives

/// How a recipient leaves a list (RFC 2369 `List-Unsubscribe`), and whether a
/// single POST to the URL does it (RFC 8058 one-click). At least one method.
public struct MailUnsubscribe: CodableInvariant, Hashable, Sendable {
    public struct Raw: Codable, Hashable, Sendable {
        /// An `https:` (or, received only, `http:`) URL.
        public var url: String?
        /// `mailto:` URI or a bare address; a query (`?subject=…`) is kept.
        public var mailto: String?
        /// RFC 8058: a POST of `List-Unsubscribe=One-Click` to `url` unsubscribes
        /// without further steps. Needs an `https:` URL.
        public var oneClick: Bool

        public init(
            url: String? = nil,
            mailto: String? = nil,
            oneClick: Bool = false
        ) {
            self.url = url
            self.mailto = mailto
            self.oneClick = oneClick
        }
    }

    public enum Error: Swift.Error, Sendable, Equatable {
        case noMethod
        case invalidURL(String)
        case invalidMailto(String)
        case oneClickNeedsHTTPS
    }

    public let raw: Raw

    public init(
        _ raw: Raw
    ) throws(Error) {
        let url = raw.url?.trimmingCharacters(in: .whitespaces).nonEmpty
        let mailto = raw.mailto?.trimmingCharacters(in: .whitespaces).nonEmpty
        guard url != nil || mailto != nil else {
            throw .noMethod
        }

        var normalized = Raw(oneClick: raw.oneClick)
        if let url {
            guard let parsed = Self.webURL(url) else {
                throw .invalidURL(url)
            }
            normalized.url = parsed.absoluteString
        }
        if let mailto {
            guard let uri = Self.mailtoURI(mailto) else {
                throw .invalidMailto(mailto)
            }
            normalized.mailto = uri
        }
        if raw.oneClick, normalized.url.map({ !$0.lowercased().hasPrefix("https:") }) ?? true {
            throw .oneClickNeedsHTTPS
        }
        self.raw = normalized
    }

    public var url: URL? {
        raw.url.flatMap(URL.init(string:))
    }

    /// Always a `mailto:` URI.
    public var mailto: String? {
        raw.mailto
    }

    /// The address part of `mailto`, without its query.
    public var mailtoAddress: EmailAddress? {
        raw.mailto.flatMap(Self.mailtoAddress)
    }

    public var oneClick: Bool {
        raw.oneClick
    }

    /// The `List-Unsubscribe` value: the URL first, as RFC 8058 senders put it.
    public var headerValue: String {
        [raw.url, raw.mailto]
            .compactMap { $0.map { "<\($0)>" } }
            .joined(separator: ", ")
    }

    /// `List-Unsubscribe`, and `List-Unsubscribe-Post` when one-click.
    public var headerFields: [MailHeaderField] {
        var fields = [MailHeaderField("List-Unsubscribe", headerValue)]
        if oneClick {
            fields.append(MailHeaderField("List-Unsubscribe-Post", Self.oneClickPostBody))
        }
        return fields
    }

    /// The RFC 8058 POST body, also the `List-Unsubscribe-Post` value.
    public static let oneClickPostBody = "List-Unsubscribe=One-Click"

    /// From received headers: the first usable web URL and the first usable
    /// `mailto:`, skipping entries that don't parse; `nil` when neither does.
    /// One-click only counts with an `https:` URL.
    public static func parse(
        _ headers: MailHeaders
    ) -> MailUnsubscribe? {
        guard let header = headers["List-Unsubscribe"] else {
            return nil
        }
        let entries = bracketed(header)
        let url = entries.first { webURL($0) != nil }
        let mailto = entries.first { $0.lowercased().hasPrefix("mailto:") && mailtoURI($0) != nil }
        let post = headers["List-Unsubscribe-Post"]?
            .trimmingCharacters(in: .whitespaces)
            .caseInsensitiveCompare(oneClickPostBody) == .orderedSame
        let oneClick = post && url?.lowercased().hasPrefix("https:") == true
        return try? MailUnsubscribe(Raw(url: url, mailto: mailto, oneClick: oneClick))
    }

    /// `<a>, <b>` → `["a", "b"]`; whitespace inside brackets (folding) is dropped.
    static func bracketed(
        _ header: String
    ) -> [String] {
        header
            .split(separator: "<")
            .compactMap { piece in
                guard let close = piece.firstIndex(of: ">") else {
                    return nil
                }
                let entry = piece[..<close].filter { !$0.isWhitespace }
                return entry.isEmpty ? nil : String(entry)
            }
    }

    private static func webURL(
        _ text: String
    ) -> URL? {
        guard !text.contains(where: { $0.isWhitespace || $0 == "<" || $0 == ">" }),
              let url = URL(string: text),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              let host = url.host, !host.isEmpty
        else {
            return nil
        }
        return url
    }

    /// `mailto:a@b?subject=x` or `a@b` → `mailto:a@b…`, when the address is valid.
    private static func mailtoURI(
        _ text: String
    ) -> String? {
        guard !text.contains(where: { $0.isWhitespace || $0 == "<" || $0 == ">" }) else {
            return nil
        }
        let uri = text.lowercased().hasPrefix("mailto:") ? "mailto:" + text.dropFirst(7) : "mailto:" + text
        return mailtoAddress(uri) == nil ? nil : uri
    }

    private static func mailtoAddress(
        _ uri: String
    ) -> EmailAddress? {
        let address = uri
            .dropFirst("mailto:".count)
            .split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
            .first
            .map(String.init) ?? ""
        return try? EmailAddress(address.removingPercentEncoding ?? address)
    }
}

private extension String {
    var nonEmpty: String? {
        isEmpty ? nil : self
    }
}
