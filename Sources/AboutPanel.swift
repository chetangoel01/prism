import AppKit

/// The Mac's About Prism window: macOS's own, with the privacy policy, support and the credits for the sites whose
/// details and pictures Prism shows (About) under the version, TMDB's with its logo and notice as its terms ask.
enum AboutPanel {
    static func show() {
        NSApp.activate()
        NSApp.orderFrontStandardAboutPanel(options: [.applicationName: "Prism", .credits: credits])
    }

    private static var credits: NSAttributedString {
        let text = NSMutableAttributedString()
        let centered = NSMutableParagraphStyle()
        centered.alignment = .center
        let plain: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize), .foregroundColor: NSColor.labelColor,
            .paragraphStyle: centered,
        ]
        let quiet = plain.merging([.foregroundColor: NSColor.secondaryLabelColor]) { $1 }
        func add(_ string: String, _ attributes: [NSAttributedString.Key: Any] = quiet) {
            text.append(NSAttributedString(string: string, attributes: attributes))
        }
        func link(_ title: String, _ url: URL) { add(title, plain.merging([.link: url]) { $1 }) }

        link("Privacy Policy", About.privacyPolicy)
        add("  ·  ")
        link("Support", About.support)
        add("  ·  ")
        link("Source Code", About.sourceCode)
        add("\n" + About.promise + "\n")
        for credit in About.credits {
            add("\n")
            if credit.notice != nil, let logo = NSImage(named: "TMDB"), logo.size.height > 0 {
                let attachment = NSTextAttachment()
                attachment.image = logo
                attachment.bounds = CGRect(x: 0, y: -2, width: logo.size.width * 12 / logo.size.height, height: 12)
                let mark = NSMutableAttributedString(attachment: attachment)
                mark.addAttributes(plain.merging([.link: credit.site]) { $1 }, range: NSRange(location: 0, length: mark.length))
                text.append(mark)
            } else {
                link(credit.name, credit.site)
            }
            add("\n" + credit.what)
            if let notice = credit.notice { add("\n" + notice) }
        }
        return text
    }
}
