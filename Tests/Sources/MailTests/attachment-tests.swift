import Foundation
import IMAP
import Mail
import Testing

/// Which MIME leaves are body text, attachments or inline body parts.
enum AttachmentTests {
    static func message(
        _ lines: [String]
    ) -> ReceivedMessage {
        ReceivedMessage(parsing: Data(lines.map { $0 + "\r\n" }.joined().utf8))
    }

    /// Apple Mail splits the HTML body around attached files: the fragments are
    /// body, not `part.html` attachments.
    static func appleMailFragments() throws {
        let parsed = message([
            "From: Sender <sender@example.org>",
            "Subject: Two files",
            "Mime-Version: 1.0",
            "Content-Type: multipart/alternative; boundary=\"outer\"",
            "",
            "--outer",
            "Content-Type: text/plain; charset=utf-8",
            "",
            "First and second.",
            "--outer",
            "Content-Type: multipart/mixed; boundary=\"inner\"",
            "",
            "--inner",
            "Content-Type: text/html; charset=us-ascii",
            "",
            "<div>First</div>",
            "--inner",
            "Content-Disposition: attachment; filename=config.frame",
            "Content-Type: application/octet-stream; name=\"config.frame\"",
            "",
            "let a = 1;",
            "--inner",
            "Content-Type: text/html; charset=us-ascii",
            "",
            "<div>Second</div>",
            "--inner",
            "Content-Disposition: inline; filename=photo.jpg",
            "Content-Type: image/jpeg; name=\"photo.jpg\"",
            "",
            "jpg",
            "--inner",
            "Content-Type: text/html; charset=us-ascii",
            "Content-Disposition: inline",
            "",
            "<div>End</div>",
            "--inner--",
            "--outer--",
        ])
        try Expect.equal(parsed.attachments.map(\.filename), ["config.frame", "photo.jpg"], "Only the named files")
        try Expect.false(parsed.attachments.contains { $0.isInline }, "Named inline file without Content-ID is an attachment")
        try Expect.equal(parsed.text, "First and second.", "Plain body")
        try Expect.equal(parsed.html, "<div>First</div>\n<div>Second</div>\n<div>End</div>", "HTML fragments joined in order")
    }

    /// A signature image referenced by Content-ID is an inline body part; the
    /// same with `attachment` disposition, a named text file and an unnamed
    /// calendar are attachments.
    static func inlineAndNamedParts() throws {
        let parsed = message([
            "From: Sender <sender@example.org>",
            "Content-Type: multipart/mixed; boundary=\"m\"",
            "",
            "--m",
            "Content-Type: multipart/related; boundary=\"r\"",
            "",
            "--r",
            "Content-Type: text/html; charset=utf-8",
            "",
            "<p>Hello</p><img src=\"cid:logo@example.org\">",
            "--r",
            "Content-Type: image/png; name=\"logo.png\"",
            "Content-Disposition: inline; filename=\"logo.png\"",
            "Content-ID: <logo@example.org>",
            "",
            "png",
            "--r--",
            "--m",
            "Content-Type: image/png; name=\"scan.png\"",
            "Content-Disposition: attachment; filename=\"scan.png\"",
            "Content-ID: <scan@example.org>",
            "",
            "png",
            "--m",
            "Content-Type: text/plain; name=\"notes.txt\"",
            "",
            "notes",
            "--m",
            "Content-Type: text/calendar; method=REQUEST",
            "",
            "BEGIN:VCALENDAR",
            "--m--",
        ])
        try Expect.equal(parsed.attachments.map(\.filename), ["logo.png", "scan.png", "notes.txt", "part.ics"], "File parts in order")
        try Expect.equal(parsed.attachments.map(\.isInline), [true, false, false, false], "Only the referenced logo is inline")
        try Expect.equal(parsed.text, nil, "Named text file is not the body")
        try Expect.equal(parsed.html, "<p>Hello</p><img src=\"cid:logo@example.org\">", "HTML body")
    }

    /// `BODYSTRUCTURE` follows the same rule, so the index and `--attachments`
    /// agree with what `read` saves.
    static func bodyStructure() throws {
        let response = try IMAPResponse.parse(
            "* 1 FETCH (UID 7 BODYSTRUCTURE ("
                + "((\"text\" \"html\" (\"charset\" \"utf-8\") NIL NIL \"7bit\" 40 1 NIL NIL NIL NIL)"
                + "(\"image\" \"png\" (\"name\" \"logo.png\") \"<logo@example.org>\" NIL \"base64\" 900 NIL (\"inline\" (\"filename\" \"logo.png\")) NIL NIL)"
                + " \"related\")"
                + "(\"application\" \"pdf\" (\"name\" \"Invoice-2026.pdf\") NIL NIL \"base64\" 5000 NIL (\"attachment\" (\"filename\" \"Invoice-2026.pdf\")) NIL NIL)"
                + " \"mixed\"))"
        )
        guard case .data(let values) = response, let items = values.last?.list, items.count == 4 else {
            throw TestFlowAssertionFailure(label: "bodystructure", message: "expected a fetch")
        }
        let structure = try IMAPBodyStructure(items[3])
        try Expect.equal(structure.parts[1].id, "<logo@example.org>", "Content-ID kept")
        try Expect.true(structure.parts[1].isInline, "Referenced logo is inline")
        try Expect.equal(structure.attachments.map(\.filename), ["Invoice-2026.pdf"], "Inline logo is no attachment")
        try Expect.true(structure.hasAttachment(), "Has an attachment")
        try Expect.true(structure.hasAttachment(named: "invoice"), "Name ignores case")
        try Expect.false(structure.hasAttachment(named: "logo"), "Inline parts never match")

        let logoOnly = try IMAPBodyStructure(
            try IMAPResponse.parse(
                "* 2 FETCH (UID 8 BODYSTRUCTURE ((\"text\" \"html\" NIL NIL NIL \"7bit\" 40 1)"
                    + "(\"image\" \"png\" (\"name\" \"logo.png\") \"<logo@example.org>\" NIL \"base64\" 900) \"related\"))"
            ).fetchItem(3)
        )
        try Expect.false(logoOnly.hasAttachment(), "Signature logo alone is no attachment")
    }
}

private extension IMAPResponse {
    func fetchItem(
        _ index: Int
    ) throws -> IMAPValue {
        guard case .data(let values) = self, let items = values.last?.list, items.count > index else {
            throw TestFlowAssertionFailure(label: "fetch", message: "expected a fetch")
        }
        return items[index]
    }
}
