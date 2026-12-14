import Arguments
import Foundation
import IMAP
import Mail
import MailFrame
import MailIndex

enum ProbeCommand: BoundArgumentCommand {
    typealias Options = ProbeOptions

    static let name = "probe"

    static func components() throws -> [CommandComponentLowerable] {
        [
            about("Connect and log in to each server of an account (all accounts with --all); sends nothing."),
            try params(Options.self),
        ]
    }

    static func run(
        _ options: ProbeOptions,
        invocation: ParsedInvocation
    ) async throws {
        let (accounts, access) = try EmailCLI.scope(directory: options.directory, access: options.access)
        let selected = options.all
            ? access.visibleAccounts(in: accounts)
            : [try EmailCLI.account(options.account, in: accounts, access: access)]
        var failed = false
        for account in selected {
            for (service, reason) in account.unavailable.sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
                failed = true
                print("\(account.identifier) \(service.rawValue)  UNAVAILABLE: \(reason)")
            }
            if let client = accounts.imapClient(for: account) {
                do {
                    let count = try await client.session { try await $0.list().count }
                    print("\(account.identifier) imap  ok, \(count) mailboxes")
                } catch {
                    failed = true
                    print("\(account.identifier) imap  FAILED: \(EmailCLI.describe(error))")
                }
            }
            if let client = accounts.smtpClient(for: account) {
                do {
                    try await client.verify()
                    print("\(account.identifier) smtp  ok, login accepted")
                } catch {
                    failed = true
                    print("\(account.identifier) smtp  FAILED: \(EmailCLI.describe(error))")
                }
            }
        }
        if failed {
            throw EmailCLIError.missing("Some servers failed.")
        }
    }
}

struct ProbeOptions: Sendable, ArgumentGroup {
    @Opt("account", short: "a", help: "Account name; the default account when absent.")
    var account: String?

    @Flag("all", help: "Probe every account.")
    var all: Bool

    @Opt("config", help: "One configuration directory alone; every root's .config/mail (your own, then shared roots in ~/.config/roots.frame) when absent.")
    var directory: String?

    @Opt("access", help: "Limit to a named access profile from the configuration.")
    var access: String?

    init() {}
}

enum MailboxesCommand: BoundArgumentCommand {
    typealias Options = MailboxesOptions

    static let name = "mailboxes"

    static func components() throws -> [CommandComponentLowerable] {
        [
            about("List an account's mailboxes with their roles; --counts adds total and unread."),
            try params(Options.self),
        ]
    }

    static func run(
        _ options: MailboxesOptions,
        invocation: ParsedInvocation
    ) async throws {
        let (accounts, access) = try EmailCLI.scope(directory: options.directory, access: options.access)
        let account = try EmailCLI.account(options.account, in: accounts, access: access)
        let lines = try await EmailCLI.imap(account, in: accounts).session { session in
            var lines: [String] = []
            for mailbox in try await session.list() where access.allows(mailbox: mailbox.name) {
                var line = mailbox.name
                if let role = mailbox.specialUse {
                    line += "  [\(role.rawValue)]"
                }
                if options.counts, mailbox.isSelectable, let status = try? await session.status(mailbox.name) {
                    line += "  \(status.unseen ?? 0) unread / \(status.messages ?? 0)"
                }
                lines.append(line)
            }
            return lines
        }
        lines.forEach { print($0) }
    }
}

struct MailboxesOptions: Sendable, ArgumentGroup {
    @Opt("account", short: "a", help: "Account name; the default account when absent.")
    var account: String?

    @Flag("counts", short: "c", help: "Also show total and unread counts.")
    var counts: Bool

    @Opt("config", help: "One configuration directory alone; every root's .config/mail (your own, then shared roots in ~/.config/roots.frame) when absent.")
    var directory: String?

    @Opt("access", help: "Limit to a named access profile from the configuration.")
    var access: String?

    init() {}
}

enum SearchCommand: BoundArgumentCommand {
    typealias Options = SearchOptions

    static let name = "search"

    static func components() throws -> [CommandComponentLowerable] {
        [
            about("Search a mailbox on the server; newest first. --attachments/--attachment-name keep messages with attachments, --save writes the listed messages' attachments. Never marks messages read."),
            try params(Options.self),
        ]
    }

    static func run(
        _ options: SearchOptions,
        invocation: ParsedInvocation
    ) async throws {
        let (accounts, access) = try EmailCLI.scope(directory: options.directory, access: options.access)
        let query = try options.query()
        if query.usesGmailExtensions {
            try access.checkCrossLabelSearch()
        }
        let attachmentName = options.attachmentName.flatMap { $0.isEmpty ? nil : $0 }
        let filtersAttachments = options.attachments || attachmentName != nil
        if !options.targets.isEmpty {
            guard !filtersAttachments, options.save == nil else {
                throw EmailCLIError.missing("--attachments, --attachment-name and --save work on one mailbox: use --account and --mailbox instead of --in.")
            }
            try await searchAcross(options, query: query, accounts: accounts, access: access)
            return
        }
        let account = try EmailCLI.account(options.account, in: accounts, access: access)
        try access.check(mailbox: options.mailbox)
        let limit = max(options.limit, 1)

        var index: MailIndex?
        if filtersAttachments {
            let url = EmailCLI.indexURL(options.index, account: account)
            if MailIndex.exists(at: url) {
                index = try MailIndex(url: url)
            } else {
                EmailCLI.note("No index for \(account.identifier); checking each message on the server. `email index -a \(account.identifier) -m \(options.mailbox)` makes this faster.")
            }
        }

        let (total, summaries, scan, saved) = try await EmailCLI.imap(account, in: accounts).session { session in
            let selection = try await session.select(options.mailbox)
            let uids = try await session.search(query)
            var summaries: [IMAPMessageSummary]
            var scan: (checked: Int, candidates: Int)?
            if filtersAttachments {
                let candidates = try await index?.attachmentCandidates(
                    mailbox: options.mailbox,
                    uidValidity: selection.uidValidity,
                    uids: uids,
                    named: attachmentName
                ) ?? uids
                // Newest first, confirmed by BODYSTRUCTURE until the limit is reached.
                var kept: [IMAPMessageSummary] = []
                var checked = 0
                var newest = candidates[...]
                while kept.count < limit, !newest.isEmpty {
                    let batch = Array(newest.suffix(50))
                    newest = newest.dropLast(batch.count)
                    checked += batch.count
                    let fetched = try await session.summaries(batch, structure: true)
                    kept += fetched.reversed().filter { $0.structure?.hasAttachment(named: attachmentName) == true }
                }
                summaries = Array(kept.prefix(limit).reversed())
                scan = (checked, candidates.count)
            } else {
                summaries = try await session.summaries(Array(uids.suffix(limit)))
            }

            var saved: [(IMAPUID, [URL])] = []
            if let save = options.save {
                let directory = EmailCLI.directory(save)
                let raws = try await session.raws(summaries.map(\.uid))
                for summary in summaries.reversed() {
                    guard let source = raws[summary.uid] else {
                        continue
                    }
                    let files = try EmailCLI.saveAttachments(
                        of: ReceivedMessage(parsing: source),
                        in: directory,
                        inline: options.inline,
                        named: attachmentName
                    )
                    saved.append((summary.uid, files))
                }
            }
            return (uids.count, summaries, scan, saved)
        }

        for summary in summaries.reversed() {
            let marker = summary.isUnread ? "●" : " "
            let from = summary.envelope?.from.first.map(EmailCLI.display) ?? ""
            let date = EmailCLI.shortDate(summary.envelope?.date ?? summary.internalDate)
            print("\(marker) \(String(summary.uid.rawValue).padding(toLength: 7, withPad: " ", startingAt: 0)) \(date)  \(from)\n            \(summary.envelope?.subject ?? "(no subject)")")
            if let gmail = summary.gmail {
                let labels = gmail.labels.isEmpty ? "" : "  labels: \(gmail.labels.joined(separator: ", "))"
                print("            thread \(gmail.threadID ?? "?")\(labels)")
            }
            if let structure = summary.structure, filtersAttachments {
                let names = structure.attachments.map { $0.filename ?? $0.mediaType }
                print("            attachments: \(names.joined(separator: ", "))")
            }
        }
        if let scan {
            EmailCLI.note("\(summaries.count) with attachments in \(options.mailbox); checked \(scan.checked) of \(scan.candidates) candidates among \(total) matches")
        } else {
            EmailCLI.note("\(summaries.count) of \(total) in \(options.mailbox)")
        }
        for (uid, files) in saved {
            if files.isEmpty {
                EmailCLI.note("\(uid.rawValue): no attachments to save")
            }
            for file in files {
                EmailCLI.note("\(uid.rawValue): saved \(file.path)")
            }
        }
    }

    /// `--in` selectors: every mailbox they pick, across accounts, newest first.
    static func searchAcross(
        _ options: SearchOptions,
        query: IMAPSearch,
        accounts: MailAccounts,
        access: MailAccess
    ) async throws {
        let selectors = try options.targets.map(MailSelector.init(parsing:))
        let result = try await accounts.search(query, in: selectors, limit: max(options.limit, 1)) { account, mailbox, _ in
            try access.check(account: account.identifier)
            try access.check(mailbox: mailbox)
        }
        for hit in result.hits {
            let marker = hit.summary.isUnread ? "●" : " "
            let from = hit.summary.envelope?.from.first.map(EmailCLI.display) ?? ""
            print("\(marker) \(hit.account):\(hit.mailbox) \(hit.summary.uid.rawValue)  \(EmailCLI.shortDate(hit.date))  \(from)\n            \(hit.summary.envelope?.subject ?? "(no subject)")")
        }
        FileHandle.standardError.write(Data("\(result.hits.count) of \(result.total) in \(result.searched.joined(separator: ", "))\n".utf8))
        for (account, reason) in result.skipped.sorted(by: { $0.key < $1.key }) {
            FileHandle.standardError.write(Data("skipped \(account): \(reason)\n".utf8))
        }
    }
}

struct SearchOptions: Sendable, ArgumentGroup {
    @Opt("account", short: "a", help: "Account name; the default account when absent.")
    var account: String?

    @Opts("in", help: "Selector, repeatable: account, group or *, with :mailbox, :prefix/* or :@role (hondenmeesters:@junk). Replaces --account and --mailbox.")
    var targets: [String]

    @Opt("mailbox", short: "m", default: "INBOX", help: "Mailbox, such as INBOX/Clients.")
    var mailbox: String

    @Flag("unread", short: "u", help: "Only unread messages.")
    var unread: Bool

    @Flag("flagged", help: "Only flagged messages.")
    var flagged: Bool

    @Opt("from", short: "f", help: "Sender contains.")
    var from: String?

    @Opt("to", help: "To header contains.")
    var to: String?

    @Opt("cc", help: "Cc header contains.")
    var cc: String?

    @Opt("addressed", help: "To or Cc header contains: mail addressed to someone, either way.")
    var addressed: String?

    @Opt("subject", short: "s", help: "Subject contains.")
    var subject: String?

    @Opt("text", short: "t", help: "Headers or body contain.")
    var text: String?

    @Opt("since", help: "Received on or after, yyyy-MM-dd.")
    var since: String?

    @Opt("before", help: "Received before, yyyy-MM-dd.")
    var before: String?

    @Opt("gmail", short: "g", help: "Gmail search syntax, such as 'has:attachment older_than:7d' (Gmail only).")
    var gmail: String?

    @Opt("thread", help: "Every message of a Gmail conversation, by thread ID (Gmail only).")
    var thread: String?

    @Flag("attachments", help: "Only messages with attachments (not inline body images); narrowed by the account's index when there is one, confirmed on the server.")
    var attachments: Bool

    @Opt("attachment-name", help: "Only messages with an attachment whose filename contains this, ignoring case; implies --attachments.")
    var attachmentName: String?

    @Opt("save", help: "Save the attachments of the listed messages into this directory (with --attachment-name only the matching files); existing files are kept, nothing is marked read.")
    var save: String?

    @Flag("inline", help: "With --save, also save inline body parts such as signature images.")
    var inline: Bool

    @Opt("index", help: "Index file for --attachments; ~/.local/share/mail/index/<account>.sqlite when absent.")
    var index: String?

    @Opt("limit", short: "n", default: 20, help: "Most recent matches to show.")
    var limit: Int

    @Opt("config", help: "One configuration directory alone; every root's .config/mail (your own, then shared roots in ~/.config/roots.frame) when absent.")
    var directory: String?

    @Opt("access", help: "Limit to a named access profile from the configuration.")
    var access: String?

    init() {}

    func query() throws -> IMAPSearch {
        var criteria: [IMAPSearch] = []
        if unread { criteria.append(.unseen) }
        if flagged { criteria.append(.flagged) }
        if let from { criteria.append(.from(from)) }
        if let to { criteria.append(.to(to)) }
        if let cc { criteria.append(.cc(cc)) }
        if let addressed { criteria.append(.or(.to(addressed), .cc(addressed))) }
        if let subject { criteria.append(.subject(subject)) }
        if let text { criteria.append(.text(text)) }
        if let since { criteria.append(.since(try EmailCLI.day(since))) }
        if let before { criteria.append(.before(try EmailCLI.day(before))) }
        if let gmail { criteria.append(.gmail(gmail)) }
        if let thread { criteria.append(.gmailThread(thread)) }
        return .and(criteria)
    }
}

enum ReadCommand: BoundArgumentCommand {
    typealias Options = ReadOptions

    static let name = "read"

    static func components() throws -> [CommandComponentLowerable] {
        [
            about("Print one message by UID (from email search), or its source with --raw; --save writes its attachments. Does not mark it read."),
            try params(Options.self),
        ]
    }

    static func run(
        _ options: ReadOptions,
        invocation: ParsedInvocation
    ) async throws {
        guard options.uid > 0 else {
            throw EmailCLIError.missing("Give the message's UID: email read <uid>.")
        }
        let (accounts, access) = try EmailCLI.scope(directory: options.directory, access: options.access)
        let account = try EmailCLI.account(options.account, in: accounts, access: access)
        try access.check(mailbox: options.mailbox)
        let source = try await EmailCLI.imap(account, in: accounts).session { session in
            try await session.select(options.mailbox)
            return try await session.raw(IMAPUID(UInt32(clamping: options.uid)))
        }
        guard let source else {
            throw EmailCLIError.notFound(uid: options.uid, mailbox: options.mailbox)
        }
        if options.raw {
            FileHandle.standardOutput.write(source)
            return
        }
        let message = ReceivedMessage(parsing: source)

        print("From:    \(message.from.map(EmailCLI.display).joined(separator: ", "))")
        print("To:      \(message.to.map(EmailCLI.display).joined(separator: ", "))")
        if !message.cc.isEmpty {
            print("Cc:      \(message.cc.map(EmailCLI.display).joined(separator: ", "))")
        }
        print("Date:    \(EmailCLI.shortDate(message.date))")
        print("Subject: \(message.subject ?? "")")
        for attachment in message.attachments {
            let label = attachment.isInline ? "Inline:  " : "Attach:  "
            print(label + "\(attachment.filename) (\(attachment.contentType), \(attachment.data.count) bytes)")
        }
        print("")
        print(message.readableText ?? "")

        if let save = options.save {
            let files = try EmailCLI.saveAttachments(of: message, in: EmailCLI.directory(save), inline: options.inline)
            if files.isEmpty {
                EmailCLI.note("No attachments to save.")
            }
            for file in files {
                EmailCLI.note("Saved \(file.path)")
            }
        }
    }
}

struct ReadOptions: Sendable, ArgumentGroup {
    @Arg("uid", help: "The message's UID.", default: 0)
    var uid: Int

    @Opt("account", short: "a", help: "Account name; the default account when absent.")
    var account: String?

    @Opt("mailbox", short: "m", default: "INBOX", help: "Mailbox holding the message.")
    var mailbox: String

    @Opt("save", help: "Save its attachments into this directory; existing files are kept. Inline body parts (signature images) only with --inline.")
    var save: String?

    @Flag("inline", help: "With --save, also save inline body parts such as signature images.")
    var inline: Bool

    @Flag("raw", help: "Print the message source as received.")
    var raw: Bool

    @Opt("config", help: "One configuration directory alone; every root's .config/mail (your own, then shared roots in ~/.config/roots.frame) when absent.")
    var directory: String?

    @Opt("access", help: "Limit to a named access profile from the configuration.")
    var access: String?

    init() {}
}

extension EmailCLI {
    /// A line on standard error, beside the listing on standard output.
    static func note(
        _ line: String
    ) {
        FileHandle.standardError.write(Data((line + "\n").utf8))
    }

    static func directory(
        _ path: String
    ) -> URL {
        URL(fileURLWithPath: expandingTilde(path), isDirectory: true)
    }

    /// Writes `message`'s attachments into `directory`, never overwriting:
    /// inline body parts only when `inline`, and only files whose name
    /// contains `name` (ignoring case) when given.
    static func saveAttachments(
        of message: ReceivedMessage,
        in directory: URL,
        inline: Bool,
        named name: String? = nil
    ) throws -> [URL] {
        var saved: [URL] = []
        for (index, attachment) in message.attachments.enumerated() {
            guard inline || !attachment.isInline else {
                continue
            }
            if let name, !name.isEmpty, !attachment.filename.localizedCaseInsensitiveContains(name) {
                continue
            }
            saved.append(try attachment.save(in: directory, index: index))
        }
        return saved
    }
}
