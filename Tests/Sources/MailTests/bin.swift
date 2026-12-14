import Foundation
import Testing

private enum MailTestingFailure: Error {
    case failed
}

@main
struct MailTestingMain {
    static func main() async throws {
        let reporter = PlainTextTestReporter(
            output: ClosureTestTextOutput { text in
                FileHandle.standardOutput.write(Data(text.utf8))
            }
        )
        let result = await TestRunner.run(
            MailTestSuite.suite,
            sink: reporter
        )
        if result.isFailure {
            throw MailTestingFailure.failed
        }
    }
}

enum MailTestSuite {
    static let suite = TestSuite(
        "mail",
        title: "Mail"
    ) {
        Test("imap-errors-name-the-failure") {
            try ErrorTests.imapNamesTheFailure()
        }
        Test("smtp-and-connection-errors") {
            try ErrorTests.smtpAndConnection()
        }
        Test("address-and-access-errors") {
            try ErrorTests.addressesAndAccess()
        }
        Test("address-accepts-valid") {
            try AddressTests.valid()
        }
        Test("address-rejects-invalid") {
            try AddressTests.invalid()
        }
        Test("quoted-printable-escapes-and-wraps") {
            try EncodingTests.quotedPrintable()
        }
        Test("encoded-word-only-when-needed") {
            try EncodingTests.encodedWord()
        }
        Test("display-name-quoting") {
            try EncodingTests.displayName()
        }
        Test("render-text-only") {
            try RenderTests.textOnly()
        }
        Test("render-alternative-with-attachments") {
            try RenderTests.alternativeWithAttachments()
        }
        Test("render-omits-bcc-keeps-envelope") {
            try RenderTests.bcc()
        }
        Test("render-html-body-and-signature") {
            try RenderTests.htmlBody()
        }
        Test("parse-headers-addresses-dates") {
            try ParseTests.headers()
        }
        Test("parse-round-trips-rendered-message") {
            try ParseTests.roundTrip()
        }
        Test("parse-rfc2231-parameters") {
            try ParseTests.parameters()
        }
        Test("parse-legacy-charset") {
            try ParseTests.charset()
        }
        Test("attachments-save-safely") {
            try ParseTests.savesAttachments()
        }
        Test("attachments-skip-apple-mail-html-fragments") {
            try AttachmentTests.appleMailFragments()
        }
        Test("attachments-inline-and-named-parts") {
            try AttachmentTests.inlineAndNamedParts()
        }
        Test("attachments-bodystructure-skips-inline") {
            try AttachmentTests.bodyStructure()
        }
        Test("imap-values-and-literals") {
            try await IMAPTests.values()
        }
        Test("imap-mailbox-names-utf7") {
            try IMAPTests.mailboxNames()
        }
        Test("imap-search-dsl") {
            try IMAPTests.searchQueries()
        }
        Test("imap-session-flow") {
            try await IMAPTests.session()
        }
        Test("imap-synchronizing-literal") {
            try await IMAPTests.synchronizingLiteral()
        }
        Test("imap-append-draft") {
            try await IMAPWriteTests.append()
        }
        Test("readable-text-from-html") {
            try IMAPWriteTests.readableText()
        }
        Test("gmail-search-syntax-and-threads") {
            try GmailTests.queries()
        }
        Test("gmail-syntax-refused-on-other-servers") {
            try await GmailTests.refusedElsewhere()
        }
        Test("gmail-thread-ids-and-labels") {
            try await GmailTests.threadsAndLabels()
        }
        Test("imap-uid-sets-and-copyuid") {
            try IMAPChangeTests.uidSets()
        }
        Test("imap-bodystructure-attachments") {
            try IMAPChangeTests.bodyStructure()
        }
        Test("imap-move-flag-and-header-fields") {
            try await IMAPChangeTests.moveAndFlag()
        }
        Test("imap-move-fallback-uid-expunge") {
            try await IMAPChangeTests.moveFallback()
        }
        Test("gmail-label-and-archive") {
            try await IMAPChangeTests.gmailLabels()
        }
        Test("index-sync-incremental-and-clutter") {
            try await IndexTests.syncAndCount()
        }
        Test("index-header-fields") {
            try IndexTests.indexedFields()
        }
        Test("review-scores-fake-invoice-and-phish") {
            try await ReviewTests.scoring()
        }
        Test("review-decisions-trust-block-dismiss") {
            try await ReviewTests.decisions()
        }
        Test("review-freemail-invoice-campaign") {
            try await ReviewTests.freemailCampaign()
        }
        Test("plan-apply-verifies-journals-undoes") {
            try await PlanTests.applyAndUndo()
        }
        Test("plan-mailbox-paths-in-server-form") {
            try await PlanTests.dovecotNames()
        }
        Test("plan-refuses-renumbered-mailbox") {
            try await PlanTests.renumbered()
        }
        Test("review-domain-lookalikes") {
            try ReviewTests.domains()
        }
        Test("imap-command-failure") {
            try await IMAPTests.failure()
        }
        Test("frame-example-accounts") {
            try await FrameTests.example()
        }
        Test("frame-identity-signature") {
            try FrameTests.signature()
        }
        Test("frame-settings-from-environment") {
            try await FrameTests.environmentSettings()
        }
        Test("frame-split-server-logins") {
            try await FrameTests.splitServers()
        }
        Test("selector-parsing") {
            try SelectorTests.parsing()
        }
        Test("selector-matching-roles-and-groups") {
            try SelectorTests.matching()
        }
        Test("access-profile-matching") {
            try AccessTests.matching()
        }
        Test("access-profile-names") {
            try AccessTests.names()
        }
        Test("frame-rejects-invalid") {
            try FrameTests.invalid()
        }
        Test("starttls-smtp-upgrades-before-auth") {
            try await StartTLSTests.smtp()
        }
        Test("starttls-smtp-refuses-when-unoffered") {
            try await StartTLSTests.smtpRefused()
        }
        Test("starttls-imap-upgrades-and-refreshes") {
            try await StartTLSTests.imap()
        }
        Test("starttls-frame-icloud-defaults") {
            try StartTLSTests.frameDefaults()
        }
        Test("configuration-directory-merges-and-reloads") {
            try ConfigurationTests.directory()
        }
        Test("configuration-private-and-shared-roots") {
            try ConfigurationTests.roots()
        }
        Test("configuration-references-across-files") {
            try ConfigurationTests.crossFile()
        }
        Test("smtp-verify-logs-in-without-sending") {
            try await ConfigurationTests.smtpVerify()
        }
        Test("sasl-plain-response") {
            try ConnectionTests.saslPlain()
        }
        Test("transport-reads-literal-bytes") {
            try await ConnectionTests.scriptedLiteral()
        }
        Test("credentials-refuse-plaintext-and-missing-provider") {
            try await ConnectionTests.credentialResolution()
        }
        Test("reply-multi-line") {
            try await SessionTests.multiLineReply()
        }
        Test("dot-stuffing") {
            try SessionTests.dotStuffing()
        }
        Test("session-submits-with-auth") {
            try await SessionTests.submitWithAuth()
        }
        Test("session-reports-rejected-recipient") {
            try await SessionTests.partialRejection()
        }
        Test("session-fails-when-all-rejected") {
            try await SessionTests.allRejected()
        }
        Test("session-requires-auth-plain") {
            try await SessionTests.authUnsupported()
        }
        Test("session-batch-continues-after-refusal") {
            try await SessionTests.batchContinuesAfterRefusal()
        }
        Test("session-batch-stops-when-connection-breaks") {
            try await SessionTests.batchStopsWhenConnectionBreaks()
        }
        Test("smtp-client-groups-per-connection") {
            try await SessionTests.clientGroupsPerConnection()
        }
        Test("list-identifiers") {
            try ListTests.identifiers()
        }
        Test("list-unsubscribe-methods") {
            try ListTests.unsubscribeMethods()
        }
        Test("list-headers-render-and-parse") {
            try ListTests.renderAndParse()
        }
        Test("list-headers-parse-received") {
            try ListTests.parseReceived()
        }
        Test("envelope-sender-not-rendered") {
            try ListTests.envelopeSender()
        }
        Test("delivery-status-parses-bounce") {
            try DeliveryStatusTests.parseBounce()
        }
        Test("delivery-status-codes") {
            try DeliveryStatusTests.statusCodes()
        }
        Test("delivery-status-only-for-reports") {
            try DeliveryStatusTests.notABounce()
        }
        Test("unsubscribe-candidates-and-methods") {
            try await UnsubscribeTests.candidatesAndMethods()
        }
        Test("unsubscribe-records-each-attempt") {
            try await UnsubscribeTests.unsubscribeRecordsEachAttempt()
        }
        Test("index-migrates-old-schema") {
            try await UnsubscribeTests.migratesOldIndex()
        }
        Test("smtp-delivery-notifications-when-offered") {
            try await SMTPExtensionTests.deliveryNotifications()
        }
        Test("smtp-envelope-id-is-message-id") {
            try await SMTPExtensionTests.envelopeIDIsMessageID()
        }
        Test("smtp-pacing") {
            try await SMTPExtensionTests.pacing()
        }
        Test("imap-delivery-reports-in-mailbox") {
            try await SMTPExtensionTests.deliveryReportsInMailbox()
        }
    }
}
