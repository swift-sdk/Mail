import Foundation
import Mail
import TestFlows

enum ListTests {
    static func identifiers() throws {
        try Expect.equal(try MailListID(" News.Example.org ").raw, "news.example.org", "Trimmed and lowercased")
        try Expect.throwsError("Single label") { _ = try MailListID("news") }
        try Expect.throwsError("Empty label") { _ = try MailListID("news..example.org") }
        try Expect.throwsError("Space") { _ = try MailListID("news letter.example.org") }
        try Expect.throwsError("Brackets") { _ = try MailListID("<news.example.org>") }
    }

    static func unsubscribeMethods() throws {
        let both = try MailUnsubscribe(.init(
            url: "https://example.org/u/abc123",
            mailto: "unsubscribe@example.org?subject=abc123",
            oneClick: true
        ))
        try Expect.equal(both.mailto, "mailto:unsubscribe@example.org?subject=abc123", "Bare address gets mailto:")
        try Expect.equal(both.mailtoAddress?.raw, "unsubscribe@example.org", "Address without query")
        try Expect.equal(
            both.headerValue,
            "<https://example.org/u/abc123>, <mailto:unsubscribe@example.org?subject=abc123>",
            "URL first"
        )

        try Expect.throwsError("No method") { _ = try MailUnsubscribe(.init()) }
        try Expect.throwsError("One-click needs a URL") {
            _ = try MailUnsubscribe(.init(mailto: "u@example.org", oneClick: true))
        }
        try Expect.throwsError("One-click needs HTTPS") {
            _ = try MailUnsubscribe(.init(url: "http://example.org/u", oneClick: true))
        }
        try Expect.throwsError("Not a web URL") { _ = try MailUnsubscribe(.init(url: "ftp://example.org/u")) }
        try Expect.throwsError("Bad address") { _ = try MailUnsubscribe(.init(mailto: "mailto:nobody")) }
        try Expect.equal(
            try MailUnsubscribe(.init(url: "http://example.org/u")).oneClick,
            false,
            "Plain HTTP allowed without one-click"
        )
    }

    /// The renderer writes the list headers; parsing reads the same list back.
    static func renderAndParse() throws {
        var message = try MailFixtures.message()
        message.list = MailList(
            id: try MailListID("nieuws.example.org"),
            name: "Nieuws, maandelijks",
            unsubscribe: try MailUnsubscribe(.init(
                url: "https://example.org/u/abc123",
                mailto: "mailto:unsubscribe@example.org",
                oneClick: true
            ))
        )
        message.headers = [MailHeaderField("X-Campaign", "2026-12")]
        let output = MailFixtures.renderer().rendered(message)

        try Expect.contains(output, "List-Id: \"Nieuws, maandelijks\" <nieuws.example.org>\r\n", "Quoted list name")
        try Expect.contains(
            output,
            "List-Unsubscribe: <https://example.org/u/abc123>, <mailto:unsubscribe@example.org>\r\n",
            "Unsubscribe methods"
        )
        try Expect.contains(output, "List-Unsubscribe-Post: List-Unsubscribe=One-Click\r\n", "One-click")
        let listAt = try Expect.notNil(output.range(of: "List-Id:"), "List-Id present").lowerBound
        let customAt = try Expect.notNil(output.range(of: "X-Campaign:"), "Custom header present").lowerBound
        try Expect.true(listAt < customAt, "List headers before custom ones")

        let parsed = ReceivedMessage(parsing: Data(output.utf8))
        try Expect.equal(parsed.list, message.list, "Round trip")
    }

    static func parseReceived() throws {
        let lines: [String] = [
            "From: news@shop.example\r\n",
            "List-Id: =?UTF-8?Q?Aanbiedingen_=C3=A9n_meer?= <Deals.Shop.Example>\r\n",
            "List-Unsubscribe: <javascript:alert(1)>,\r\n",
            " <https://shop.example/unsub?u=1&t=x>, <mailto:leave@shop.example?subject=leave>\r\n",
            "List-Unsubscribe-Post: list-unsubscribe=one-click\r\n",
            "\r\n",
            "Body\r\n",
        ]
        let raw = Data(lines.joined().utf8)
        let list = try Expect.notNil(ReceivedMessage(parsing: raw).list, "List")
        try Expect.equal(list.id?.raw, "deals.shop.example", "Identifier lowercased")
        try Expect.equal(list.name, "Aanbiedingen én meer", "Encoded name decoded")
        try Expect.equal(list.unsubscribe?.url?.absoluteString, "https://shop.example/unsub?u=1&t=x", "Unusable entry skipped")
        try Expect.equal(list.unsubscribe?.mailto, "mailto:leave@shop.example?subject=leave", "Mailto kept")
        try Expect.equal(list.unsubscribe?.oneClick, true, "One-click, case-insensitive")

        let httpOnly = MailHeaders([
            MailHeaderField("List-Unsubscribe", "<http://shop.example/unsub>"),
            MailHeaderField("List-Unsubscribe-Post", "List-Unsubscribe=One-Click"),
        ])
        try Expect.equal(MailUnsubscribe.parse(httpOnly)?.oneClick, false, "No one-click over plain HTTP")

        let unusable = MailHeaders([MailHeaderField("List-Unsubscribe", "please reply STOP")])
        try Expect.isNil(MailList.parse(unusable), "Nothing usable is no list")
    }

    static func envelopeSender() throws {
        var message = try MailFixtures.message()
        try Expect.equal(message.bounceAddress.raw, "levi@example.com", "From by default")
        message.envelopeSender = try EmailAddress("bounce+jan=example.org@mail.example.com")
        try Expect.equal(message.bounceAddress.raw, "bounce+jan=example.org@mail.example.com", "Bounce address")
        let output = MailFixtures.renderer().rendered(message)
        try Expect.false(output.contains("bounce+"), "Never rendered")
    }
}
