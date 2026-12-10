import Arguments
import Foundation
import Mail
import MailFrame
import MailIndex
import SMTP

enum UnsubscribeCommand: BoundArgumentCommand {
    typealias Options = UnsubscribeOptions

    static let name = "unsubscribe"

    static func components() throws -> [CommandComponentLowerable] {
        [
            about("Leave senders or lists picked from the index (--list, --sender, --domain): one-click where offered (RFC 8058), a message to the list's address with --mailto, else the link to open. Asks first unless --yes; each attempt is recorded. Messages already received stay; move them with `email plan`."),
            try params(Options.self),
        ]
    }

    static func run(
        _ options: UnsubscribeOptions,
        invocation: ParsedInvocation
    ) async throws {
        let (accounts, access) = try EmailCLI.scope(directory: options.directory, access: options.access)
        let account = try EmailCLI.account(options.account, in: accounts, access: access)
        if let mailbox = options.mailbox {
            try access.check(mailbox: mailbox)
        }
        let index = try EmailCLI.existingIndex(options.index, account: account)

        if options.history {
            for record in try await index.unsubscriptions() {
                print("\(EmailCLI.dayText(record.at))  \(record.method.rawValue.padding(toLength: 9, withPad: " ", startingAt: 0))  \(record.key)  \(record.outcome == .done ? "done" : "\(record.outcome)")")
            }
            return
        }

        guard options.list != nil || options.sender != nil || options.domain != nil else {
            throw EmailCLIError.missing("Pick what to leave with --list, --sender or --domain (`email clutter --by list` shows candidates; --history lists earlier attempts).")
        }
        let filter = MailIndexFilter(mailbox: options.mailbox, sender: options.sender, domain: options.domain, listID: options.list)
        let candidates = try await index.unsubscribeCandidates(filter, limit: options.limit)
            .filter { options.again || $0.previous?.isDone != true }
        guard !candidates.isEmpty else {
            print("Nothing to leave: no matching sender or list offers an unsubscribe method, or it was already done (--again to repeat).")
            return
        }

        var send: MailUnsubscriber.Send?
        if options.mailto {
            try access.checkSending()
            guard let smtp = accounts.smtpClient(for: account) else {
                throw EmailCLIError.cannotSend(account.identifier, reason: account.unavailable[.smtp])
            }
            send = { message in _ = try await smtp.send(message) }
        }
        let unsubscriber = MailUnsubscriber(
            index: index,
            send: send,
            identities: account.identities.map(\.address)
        )

        for candidate in candidates {
            let method = candidate.method(allowingMailto: options.mailto)
            let target: String
            switch method {
            case .oneClick, .link:
                target = candidate.unsubscribe.url?.absoluteString ?? ""
            case .mailto:
                target = candidate.unsubscribe.mailto ?? ""
            }
            let name = candidate.name.map { " (\($0))" } ?? ""
            print("\(String(candidate.count).padding(toLength: 6, withPad: " ", startingAt: 0)) \(candidate.key)\(name)")
            print("       \(method.rawValue): \(target)")
        }
        let automatic = candidates.filter { candidate in
            switch candidate.method(allowingMailto: options.mailto) {
            case .oneClick: return true
            case .mailto: return options.mailto
            case .link: return false
            }
        }
        if automatic.isEmpty {
            print("None of these can be left automatically; open the links above\(options.mailto ? "" : " or allow --mailto").")
        } else {
            guard options.yes || EmailCLI.confirm("Unsubscribe from \(automatic.count) automatically?") else {
                throw EmailCLIError.declined
            }
        }

        var done = 0
        for candidate in candidates {
            let result = try await unsubscriber.unsubscribe(candidate)
            switch result.outcome {
            case .done:
                done += 1
                print("left \(candidate.key) (\(result.method.rawValue))")
            case .manual(let note):
                print("manual \(candidate.key): \(note)")
            case .failed(let reason):
                print("failed \(candidate.key): \(reason)")
            }
        }
        if done > 0 {
            print("Messages already received stay; to move them: email plan -a \(account.identifier) --list <id> --move-to <mailbox>")
        }
    }
}

struct UnsubscribeOptions: Sendable, ArgumentGroup {
    @Opt("account", short: "a", help: "Account name; the default account when absent.")
    var account: String?

    @Opt("list", help: "A mailing list (List-Id), as `email clutter --by list` shows it.")
    var list: String?

    @Opt("sender", help: "Messages from this address.")
    var sender: String?

    @Opt("domain", help: "Messages from this domain or its subdomains.")
    var domain: String?

    @Opt("mailbox", short: "m", help: "Only messages in this mailbox.")
    var mailbox: String?

    @Flag("mailto", help: "Where there is no one-click link, send the list's unsubscribe message from this account.")
    var mailto: Bool

    @Flag("again", help: "Include senders and lists already left.")
    var again: Bool

    @Flag("history", help: "List earlier attempts and stop.")
    var history: Bool

    @Opt("limit", short: "n", default: 20, help: "Senders or lists to take.")
    var limit: Int

    @Flag("yes", short: "y", help: "Do not ask first.")
    var yes: Bool

    @Opt("index", help: "Index file; ~/.local/share/mail/index/<account>.sqlite when absent.")
    var index: String?

    @Opt("config", help: "One configuration directory alone; every root's .config/mail (your own, then shared roots in ~/.config/roots.frame) when absent.")
    var directory: String?

    @Opt("access", help: "Limit to a named access profile from the configuration.")
    var access: String?

    init() {}
}
