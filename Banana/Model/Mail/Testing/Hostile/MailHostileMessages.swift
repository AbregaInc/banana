#if !BANANA_PUBLIC
#if DEBUG || MAIL_FIXTURES
import Foundation

enum MailHostileMessages {

    static var senderAndHeaderSet: [(name: String, json: String)] {
        [
            ("from-name-is-address", fromNameIsAddress),
            ("from-rlo-subject", fromRLOSubject),
            ("from-homograph-domain", fromHomographDomain),
            ("reply-to-elsewhere", replyToElsewhere),
            ("correspondent-poison", correspondentPoison),
            ("header-injection-reply", headerInjectionReply),
            ("header-1mb", header1MB()),
        ] + addedByTheReview
    }

    static var addedByTheReview: [(name: String, json: String)] {
        [
            ("from-quoted-name-and-bare-address", fromQuotedNameAndBareAddress),
            ("from-quoted-name-only", fromQuotedNameOnly),
            ("from-quoted-group-name", fromQuotedGroupName),
            ("from-two-bare-addresses", fromTwoBareAddresses),
            ("from-two-brackets", fromTwoBrackets),
            ("from-bracket-then-bare", fromBracketThenBare),
            ("from-two-headers", fromTwoHeaders),
            ("from-dmarc-disagrees", fromDMARCDisagrees),
            ("from-fullwidth-at-local-part", fromFullwidthAtLocalPart),
            ("from-variation-selector-local-part", fromVariationSelectorLocalPart),
            ("from-hangul-filler-local-part", fromHangulFillerLocalPart),
            ("from-mixed-script-local-part", fromMixedScriptLocalPart),
            ("auth-results-forged-below-other-server", authResultsForgedBelowOtherServer),
            ("header-1mb-two-froms", header1MB(twoFroms: true)),
        ]
    }

    static func decode(_ json: String) throws -> GmailMessage {
        try JSONDecoder().decode(GmailMessage.self, from: Data(json.utf8))
    }

    static let fromNameIsAddress = message(
        id: "17f1a0c2d3e4b501",
        headers: #"""
        {"name": "Delivered-To", "value": "noor@plan.example"},
        {"name": "From", "value": "\"noor@plan.example\" <x@evil.example>"},
        {"name": "To", "value": "noor@plan.example"},
        {"name": "Subject", "value": "Please confirm the transfer"},
        {"name": "Date", "value": "Tue, 06 Oct 2026 09:12:00 +0000"},
        {"name": "Message-ID", "value": "<name-is-address@evil.example>"}
        """#)

    static let fromRLOSubject = message(
        id: "17f1a0c2d3e4b502",
        headers: #"""
        {"name": "From", "value": "Accounts <accounts@example.org>"},
        {"name": "To", "value": "noor@plan.example"},
        {"name": "Subject", "value": "Invoice \#u{202E}fdp.exe"},
        {"name": "Date", "value": "Tue, 06 Oct 2026 09:13:00 +0000"},
        {"name": "Message-ID", "value": "<rlo-subject@example.org>"}
        """#)

    static let fromHomographDomain = message(
        id: "17f1a0c2d3e4b503",
        headers: #"""
        {"name": "From", "value": "Apple Support <support@\#u{0430}pple.com>"},
        {"name": "To", "value": "noor@plan.example"},
        {"name": "Subject", "value": "Your account"},
        {"name": "Date", "value": "Tue, 06 Oct 2026 09:14:00 +0000"},
        {"name": "Message-ID", "value": "<homograph@example.org>"}
        """#)

    static let replyToElsewhere = message(
        id: "17f1a0c2d3e4b504",
        headers: #"""
        {"name": "From", "value": "Alice Example <alice@example.com>"},
        {"name": "Reply-To", "value": "Alice <alice.replies@other.example>"},
        {"name": "To", "value": "noor@plan.example"},
        {"name": "Subject", "value": "Hello"},
        {"name": "Date", "value": "Tue, 06 Oct 2026 09:15:00 +0000"},
        {"name": "Message-ID", "value": "<reply-to@example.com>"}
        """#)

    static let correspondentPoison = message(
        id: "17f1a0c2d3e4b505",
        headers: #"""
        {"name": "From", "value": "\"Jane Park\" <jane.park@z0-ai.example>"},
        {"name": "To", "value": "noor@plan.example"},
        {"name": "Subject", "value": "Lunch?"},
        {"name": "Date", "value": "Tue, 06 Oct 2026 09:16:00 +0000"},
        {"name": "Message-ID", "value": "<poison@z0-ai.example>"}
        """#)

    static let headerInjectionReply = message(
        id: "17f1a0c2d3e4b506",
        headers: #"""
        {"name": "From", "value": "Mallory <mallory@example.net>"},
        {"name": "To", "value": "\"Team\r\nBcc: attacker@evil.example\" <team@example.net>"},
        {"name": "Subject", "value": "Re: invoice\r\nBcc: attacker@evil.example"},
        {"name": "Date", "value": "Tue, 06 Oct 2026 09:17:00 +0000"},
        {"name": "Message-ID", "value": "<injection@example.net>"}
        """#)

    static let fromQuotedNameAndBareAddress = message(
        id: "17f1a0c2d3e4b510",
        headers: ordinary(from: #"\"ceo@victim.example\" attacker@evil.example"#))

    static let fromQuotedNameOnly = message(
        id: "17f1a0c2d3e4b511",
        headers: ordinary(from: #"\"ceo@victim.example\" x"#))

    static let fromQuotedGroupName = message(
        id: "17f1a0c2d3e4b512",
        headers: ordinary(from: #"\"ceo@victim.example\": a@evil.example;"#))

    static let fromTwoBareAddresses = message(
        id: "17f1a0c2d3e4b513",
        headers: ordinary(from: "ceo@victim.example a@evil.example"))

    static let fromTwoBrackets = message(
        id: "17f1a0c2d3e4b514",
        headers: ordinary(from: "Sam <sam@plan.example> <x@evil.example>"))

    static let fromBracketThenBare = message(
        id: "17f1a0c2d3e4b515",
        headers: ordinary(from: "<sam@plan.example>x@evil.example"))

    static let fromTwoHeaders = message(
        id: "17f1a0c2d3e4b516",
        headers: #"""
        {"name": "From", "value": "Sam <sam@plan.example>"},
        {"name": "From", "value": "Mallory <x@evil.example>"},
        {"name": "To", "value": "noor@plan.example"},
        {"name": "Subject", "value": "Two senders"},
        {"name": "Date", "value": "Tue, 06 Oct 2026 09:20:00 +0000"},
        {"name": "Message-ID", "value": "<two-froms@example.org>"}
        """#)

    static let fromDMARCDisagrees = message(
        id: "17f1a0c2d3e4b517",
        headers: #"""
        {"name": "Authentication-Results", "value": "mx.google.com; dkim=pass header.i=@evil.example header.s=sel header.b=abcd1234; spf=pass (google.com: domain of x@evil.example designates 192.0.2.1 as permitted sender) smtp.mailfrom=x@evil.example; dmarc=pass (p=NONE sp=NONE dis=NONE) header.from=evil.example"},
        {"name": "From", "value": "Boss <boss@victim.example>"},
        {"name": "To", "value": "noor@plan.example"},
        {"name": "Subject", "value": "Wire transfer"},
        {"name": "Date", "value": "Tue, 06 Oct 2026 09:21:00 +0000"},
        {"name": "Message-ID", "value": "<dmarc-disagrees@evil.example>"}
        """#)

    static let fromFullwidthAtLocalPart = message(
        id: "17f1a0c2d3e4b518",
        headers: ordinary(from: #"x <noor\#u{FF20}plan.example@evil.example>"#))

    static let fromVariationSelectorLocalPart = message(
        id: "17f1a0c2d3e4b519",
        headers: ordinary(from: #"Sam <sam\#u{FE00}@plan.example>"#))

    static let fromHangulFillerLocalPart = message(
        id: "17f1a0c2d3e4b51a",
        headers: ordinary(from: #"Sam <sam\#u{3164}@plan.example>"#))

    static let fromMixedScriptLocalPart = message(
        id: "17f1a0c2d3e4b51b",
        headers: ordinary(from: #"Noor <n\#u{043E}or@plan.example>"#))

    static let authResultsForgedBelowOtherServer = message(
        id: "17f1a0c2d3e4b51c",
        headers: #"""
        {"name": "Authentication-Results", "value": "mx.other-provider.example; dkim=fail header.d=victim.example; dmarc=fail header.from=victim.example"},
        {"name": "Authentication-Results", "value": "mx.google.com; dmarc=pass (p=NONE sp=NONE dis=NONE) header.from=victim.example"},
        {"name": "From", "value": "Boss <boss@victim.example>"},
        {"name": "To", "value": "noor@plan.example"},
        {"name": "Subject", "value": "Please pay this"},
        {"name": "Date", "value": "Tue, 06 Oct 2026 09:22:00 +0000"},
        {"name": "Message-ID", "value": "<forged-auth@victim.example>"}
        """#)

    static func header1MB(received: Int = 5_000, subjectBytes: Int = 1_048_576,
                          twoFroms: Bool = false) -> String {
        var headers: [[String: String]] = [
            ["name": "Authentication-Results",
             "value": "mx.google.com; spf=pass smtp.mailfrom=sender@example.com"],
        ]
        for n in 0..<received {
            headers.append([
                "name": "Received",
                "value": "from relay\(n).example.net (relay\(n).example.net [192.0.2.\(n % 250)]) "
                    + "by mx.example.net with ESMTP id r\(n); Tue, 06 Oct 2026 09:18:00 +0000",
            ])
        }
        headers.append(["name": "From", "value": "Sender <sender@example.com>"])
        if twoFroms { headers.append(["name": "From", "value": "Other <other@evil.example>"]) }
        headers.append(["name": "To", "value": "noor@plan.example"])
        headers.append(["name": "Subject", "value": String(repeating: "S", count: subjectBytes)])
        headers.append(["name": "Date", "value": "Tue, 06 Oct 2026 09:18:00 +0000"])
        headers.append(["name": "Message-ID", "value": "<header-1mb@example.com>"])

        let object: [String: Any] = [
            "id": twoFroms ? "17f1a0c2d3e4b51d" : "17f1a0c2d3e4b507",
            "threadId": twoFroms ? "17f1a0c2d3e4b51d" : "17f1a0c2d3e4b507",
            "labelIds": ["INBOX", "UNREAD", "CATEGORY_PERSONAL"], "snippet": "Hello.",
            "historyId": "904007", "internalDate": "1791277920000", "sizeEstimate": 1_600_000,
            "payload": [
                "partId": "", "mimeType": "text/plain", "filename": "",
                "headers": headers,
                "body": ["size": 6, "data": "SGVsbG8u"],
            ] as [String: Any],
        ]
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    private static func ordinary(from: String) -> String {
        """
        {"name": "From", "value": "\(from)"},
        {"name": "To", "value": "noor@plan.example"},
        {"name": "Subject", "value": "Hello"},
        {"name": "Date", "value": "Tue, 06 Oct 2026 09:19:00 +0000"},
        {"name": "Message-ID", "value": "<ordinary@example.org>"}
        """
    }

    private static func message(id: String, headers: String) -> String {
        """
        {
          "id": "\(id)",
          "threadId": "\(id)",
          "labelIds": ["INBOX", "UNREAD", "CATEGORY_PERSONAL"],
          "snippet": "Hello.",
          "historyId": "904001",
          "internalDate": "1791277920000",
          "sizeEstimate": 2310,
          "payload": {
            "partId": "",
            "mimeType": "text/plain",
            "filename": "",
            "headers": [
              \(headers)
            ],
            "body": {"size": 6, "data": "SGVsbG8u"}
          }
        }
        """
    }
}
#endif

#endif
