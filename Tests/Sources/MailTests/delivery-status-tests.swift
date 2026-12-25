import Foundation
import Mail
import TestFlows

enum DeliveryStatusTests {
    /// A bounce as Postfix writes it: notice, status, returned headers.
    static let bounce: String = [
        "From: MAILER-DAEMON@mx.example.net (Mail Delivery System)\r\n",
        "To: bounce+jan=example.org@mail.example.com\r\n",
        "Subject: Undelivered Mail Returned to Sender\r\n",
        "MIME-Version: 1.0\r\n",
        "Content-Type: multipart/report; report-type=delivery-status;\r\n",
        "\tboundary=\"R1\"\r\n",
        "\r\n",
        "--R1\r\n",
        "Content-Type: text/plain; charset=us-ascii\r\n",
        "\r\n",
        "I'm sorry to have to inform you that your message could not be delivered.\r\n",
        "--R1\r\n",
        "Content-Type: message/delivery-status\r\n",
        "\r\n",
        "Reporting-MTA: dns; mx.example.net\r\n",
        "Original-Envelope-Id: nl-2026-12-jan\r\n",
        "Arrival-Date: Mon, 30 Nov 2026 10:00:00 +0100 (CET)\r\n",
        "\r\n",
        "Final-Recipient: rfc822; jan@example.org\r\n",
        "Original-Recipient: rfc822;<Jan@example.org>\r\n",
        "Action: failed\r\n",
        "Status: 5.1.1\r\n",
        "Remote-MTA: dns; in.example.org\r\n",
        "Diagnostic-Code: smtp; 550 5.1.1 <jan@example.org>: Recipient address\r\n",
        "    rejected: User unknown\r\n",
        "\r\n",
        "Final-Recipient: rfc822; piet@example.org\r\n",
        "Action: delayed\r\n",
        "Status: 4.4.1 (connection timed out)\r\n",
        "\r\n",
        "--R1\r\n",
        "Content-Type: text/rfc822-headers\r\n",
        "\r\n",
        "From: Nieuws <nieuws@example.com>\r\n",
        "Message-ID: <nl-2026-12.jan@example.com>\r\n",
        "Subject: December\r\n",
        "--R1--\r\n",
    ].joined()

    static func parseBounce() throws {
        let message = ReceivedMessage(parsing: Data(bounce.utf8))
        let report = try Expect.notNil(message.deliveryStatus, "Report")

        try Expect.equal(report.reportingMTA, "mx.example.net", "Reporting MTA without type")
        try Expect.equal(report.originalEnvelopeID, "nl-2026-12-jan", "Envelope id")
        try Expect.equal(report.arrivalDate, Date(timeIntervalSince1970: 1_796_029_200), "Arrival date")
        try Expect.equal(report.originalMessageID, "nl-2026-12.jan@example.com", "Returned Message-ID")
        try Expect.equal(report.recipients.count, 2, "Two recipients")

        let failed = report.recipients[0]
        try Expect.equal(failed.address?.raw, "jan@example.org", "Final recipient")
        try Expect.equal(failed.originalRecipient?.raw, "Jan@example.org", "Original recipient, brackets removed")
        try Expect.equal(failed.action, .failed, "Action")
        try Expect.equal(failed.status?.kind, .permanentFailure, "Permanent class")
        try Expect.equal(failed.status?.subject, 1, "Addressing")
        try Expect.equal(failed.remoteMTA, "in.example.org", "Remote MTA")
        try Expect.contains(failed.diagnostic ?? "", "550 5.1.1 <jan@example.org>: Recipient address", "Diagnostic unfolded")
        try Expect.true(failed.isPermanentFailure, "Suppress")

        let delayed = report.recipients[1]
        try Expect.equal(delayed.status?.raw, "4.4.1", "Comment dropped from status")
        try Expect.false(delayed.isPermanentFailure, "A delay is not a failure")
        try Expect.equal(report.permanentFailures.map(\.address?.raw), ["jan@example.org"], "Only the hard bounce")
    }

    static func statusCodes() throws {
        try Expect.equal(try DeliveryStatusCode("5.7.26").detail, 26, "Three-digit detail")
        try Expect.equal(try DeliveryStatusCode("2.0.0").kind, .success, "Success")
        try Expect.throwsError("Class 3") { _ = try DeliveryStatusCode("3.1.1") }
        try Expect.throwsError("Two parts") { _ = try DeliveryStatusCode("5.1") }
        try Expect.throwsError("Four digits") { _ = try DeliveryStatusCode("5.1.1000") }
        try Expect.throwsError("Sign") { _ = try DeliveryStatusCode("5.+1.1") }
    }

    static func notABounce() throws {
        try Expect.isNil(ReceivedMessage(parsing: Data("Subject: hi\r\n\r\nHello\r\n".utf8)).deliveryStatus, "Plain message")

        // A forwarded bounce: the report sits below the top level.
        let forwarded: String = [
            "Subject: Fwd: bounce\r\n",
            "Content-Type: multipart/mixed; boundary=\"F1\"\r\n",
            "\r\n",
            "--F1\r\n",
            "Content-Type: text/plain\r\n",
            "\r\n",
            "See below.\r\n",
            "--F1\r\n",
            bounce,
            "--F1--\r\n",
        ].joined()
        let report = ReceivedMessage(parsing: Data(forwarded.utf8)).deliveryStatus
        try Expect.equal(report?.recipients.count, 2, "Found below the top level")
    }
}
