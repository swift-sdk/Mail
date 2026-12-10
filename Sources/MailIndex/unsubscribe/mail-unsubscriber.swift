import Foundation
import Mail

/// Leaves senders and lists and records each attempt in the index:
///
/// - one-click (RFC 8058): a POST of `List-Unsubscribe=One-Click` to the URL;
/// - mailto, when allowed and a sender is given: a short message to the
///   list's address, with the subject and body its URI asks for;
/// - otherwise a link a person has to open, recorded as manual.
///
/// The index is a read model of the server, so messages already received stay
/// where they are; move them with a plan.
public struct MailUnsubscriber: Sendable {
    /// Posts `body` to `url` as `application/x-www-form-urlencoded`; the HTTP status.
    public typealias Post = @Sendable (_ url: URL, _ body: Data) async throws -> Int
    /// Sends one message, such as through `SMTPClient.send`.
    public typealias Send = @Sendable (MailMessage) async throws -> Void

    public let index: MailIndex
    public let post: Post
    /// Sends mailto unsubscribes; `nil` leaves them manual.
    public let send: Send?
    /// The addresses this account sends as; the one a list was sent to is used for mailto.
    public let identities: [NamedAddress]

    public init(
        index: MailIndex,
        post: @escaping Post = MailUnsubscriber.urlSessionPost,
        send: Send? = nil,
        identities: [NamedAddress] = []
    ) {
        self.index = index
        self.post = post
        self.send = send
        self.identities = identities
    }

    @discardableResult
    public func unsubscribe(
        _ candidate: MailUnsubscribeCandidate
    ) async throws -> MailUnsubscription {
        let unsubscribe = candidate.unsubscribe
        let result: MailUnsubscription
        switch candidate.method(allowingMailto: send != nil) {
        case .oneClick:
            let url = unsubscribe.url!
            result = await oneClick(candidate.key, url: url)
        case .mailto:
            let uri = unsubscribe.mailto!
            if let send, let from = sender(for: candidate) {
                result = await mailto(candidate.key, uri: uri, from: from, send: send)
            } else {
                result = MailUnsubscription(
                    key: candidate.key, method: .mailto, target: uri,
                    outcome: .manual(send == nil ? "send a message to \(uri)" : "no identity of this account received it")
                )
            }
        case .link:
            let url = unsubscribe.url!.absoluteString
            result = MailUnsubscription(key: candidate.key, method: .link, target: url, outcome: .manual("open \(url)"))
        }
        try await index.record(result)
        return result
    }

    private func oneClick(
        _ key: String,
        url: URL
    ) async -> MailUnsubscription {
        let outcome: MailUnsubscription.Outcome
        do {
            let status = try await post(url, Data(MailUnsubscribe.oneClickPostBody.utf8))
            outcome = (200..<300).contains(status) ? .done : .failed("HTTP \(status)")
        } catch {
            outcome = .failed(String(describing: error))
        }
        return MailUnsubscription(key: key, method: .oneClick, target: url.absoluteString, outcome: outcome)
    }

    private func mailto(
        _ key: String,
        uri: String,
        from: NamedAddress,
        send: Send
    ) async -> MailUnsubscription {
        let outcome: MailUnsubscription.Outcome
        do {
            try await send(try Self.message(uri, from: from))
            outcome = .done
        } catch {
            outcome = .failed(String(describing: error))
        }
        return MailUnsubscription(key: key, method: .mailto, target: uri, outcome: outcome)
    }

    /// The identity the list wrote to, else the first identity.
    func sender(
        for candidate: MailUnsubscribeCandidate
    ) -> NamedAddress? {
        let recipients = Set(candidate.recipients.map { $0.lowercased() })
        return identities.first { recipients.contains($0.address.raw.lowercased()) } ?? identities.first
    }

    /// The message a `mailto:` URI describes (RFC 6068): its address, and
    /// `subject` and `body` when given; "unsubscribe" otherwise.
    public static func message(
        _ uri: String,
        from: NamedAddress
    ) throws -> MailMessage {
        let components = URLComponents(string: uri)
        let address = (components?.path ?? String(uri.dropFirst("mailto:".count)))
            .removingPercentEncoding ?? ""
        let query = Dictionary(
            (components?.queryItems ?? []).map { ($0.name.lowercased(), $0.value ?? "") },
            uniquingKeysWith: { first, _ in first }
        )
        let subject = query["subject"].flatMap { $0.isEmpty ? nil : $0 } ?? "unsubscribe"
        return MailMessage(
            from: from,
            to: [try NamedAddress(address)],
            subject: subject,
            body: .text(query["body"].flatMap { $0.isEmpty ? nil : $0 } ?? "unsubscribe")
        )
    }

    /// An ephemeral `URLSession` (no cookies, no cache), 20 seconds.
    public static let urlSessionPost: Post = { url, body in
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        configuration.httpCookieStorage = nil
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let (_, response) = try await session.data(for: request)
        return (response as? HTTPURLResponse)?.statusCode ?? 0
    }
}
