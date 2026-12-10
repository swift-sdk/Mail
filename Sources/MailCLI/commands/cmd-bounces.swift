import Arguments
import Foundation
import IMAP
import Mail
import MailFrame

enum BouncesCommand: BoundArgumentCommand {
    typealias Options = BouncesOptions

    static let name = "bounces"

    static func components() throws -> [CommandComponentLowerable] {
        [
            about("Delivery status reports (bounces, RFC 3464) in a mailbox: per recipient whether it failed for good, the status code, the remote server's reply and the Message-ID that bounced. Read-only; never marks read."),
            try params(Options.self),
        ]
    }

    static func run(
        _ options: BouncesOptions,
        invocation: ParsedInvocation
    ) async throws {
        let (accounts, access) = try EmailCLI.scope(directory: options.directory, access: options.access)
        let account = try EmailCLI.account(options.account, in: accounts, access: access)
        try access.check(mailbox: options.mailbox)

        var query: IMAPSearch = .all
        if let days = options.days {
            query = .since(Date().addingTimeInterval(-Double(days) * 86_400))
        }
        let reports = try await EmailCLI.imap(account, in: accounts).session { session in
            try await session.select(options.mailbox)
            return try await session.deliveryReports(query, limit: options.limit)
        }

        var shown = 0
        var permanent: Set<String> = []
        for found in reports {
            let recipients = options.permanent ? found.report.permanentFailures : found.report.recipients
            for recipient in recipients {
                shown += 1
                if recipient.isPermanentFailure {
                    permanent.insert(recipient.address?.raw.lowercased() ?? recipient.finalRecipient)
                }
                let kind = recipient.isPermanentFailure ? "PERMANENT" : action(recipient.action)
                print("\(EmailCLI.dayText(found.date))  \(found.uid)  \(kind.padding(toLength: 9, withPad: " ", startingAt: 0))  \(recipient.status?.raw ?? "-")  \(recipient.address?.raw ?? recipient.finalRecipient)")
                if let diagnostic = recipient.diagnostic {
                    print("    \(diagnostic.prefix(160))")
                }
                if let messageID = found.report.originalMessageID {
                    print("    bounced: <\(messageID)>")
                }
            }
        }
        print("\(reports.count) report\(reports.count == 1 ? "" : "s"), \(shown) recipient result\(shown == 1 ? "" : "s"), \(permanent.count) address\(permanent.count == 1 ? "" : "es") failing for good")
        if options.addresses, !permanent.isEmpty {
            print("")
            permanent.sorted().forEach { print($0) }
        }
    }

    private static func action(
        _ action: DeliveryAction
    ) -> String {
        switch action {
        case .failed: return "failed"
        case .delayed: return "delayed"
        case .delivered: return "delivered"
        case .relayed: return "relayed"
        case .expanded: return "expanded"
        case .other(let text): return text
        }
    }
}

struct BouncesOptions: Sendable, ArgumentGroup {
    @Opt("account", short: "a", help: "Account name; the default account when absent.")
    var account: String?

    @Opt("mailbox", short: "m", default: "INBOX", help: "The mailbox bounces arrive in.")
    var mailbox: String

    @Opt("days", help: "Only reports received in the last this many days.")
    var days: Int?

    @Opt("limit", short: "n", default: 200, help: "The newest this many candidate messages.")
    var limit: Int

    @Flag("permanent", help: "Only recipients that failed for good (the addresses to stop sending to).")
    var permanent: Bool

    @Flag("addresses", help: "End with the permanently failing addresses, one per line.")
    var addresses: Bool

    @Opt("config", help: "One configuration directory alone; every root's .config/mail (your own, then shared roots in ~/.config/roots.frame) when absent.")
    var directory: String?

    @Opt("access", help: "Limit to a named access profile from the configuration.")
    var access: String?

    init() {}
}
