#if !BANANA_PUBLIC
import SwiftUI

struct MailBodyFormatting: AttributedTextFormattingDefinition {
    typealias Scope = AttributeScopes.SwiftUIAttributes

    var body: some AttributedTextFormattingDefinition<Scope> {
        MailFontConstraint()
        MailLinkConstraint()
        ValueConstraint(for: \.foregroundColor, values: [], default: nil)
        ValueConstraint(for: \.backgroundColor, values: [], default: nil)
        ValueConstraint(for: \.strikethroughStyle, values: [], default: nil)
        ValueConstraint(for: \.kern, values: [], default: nil)
        ValueConstraint(for: \.tracking, values: [], default: nil)
        ValueConstraint(for: \.baselineOffset, values: [], default: nil)
        ValueConstraint(for: \.alignment, values: [], default: nil)
        ValueConstraint(for: \.lineHeight, values: [], default: nil)
        ValueConstraint(for: \.adaptiveImageGlyph, values: [], default: nil)
    }
}

struct MailFontConstraint: AttributedTextValueConstraint {
    typealias Scope = AttributeScopes.SwiftUIAttributes
    typealias AttributeKey = AttributeScopes.SwiftUIAttributes.FontAttribute

    func constrain(_ container: inout Attributes) {
        guard let font = container.font else { return }
        let traits = font.resolve(in: MailRichText.fonts)
        container.font = traits.isBold || traits.isItalic ? Font.body.bold(traits.isBold).italic(traits.isItalic) : nil
    }
}

struct MailLinkConstraint: AttributedTextValueConstraint {
    typealias Scope = AttributeScopes.SwiftUIAttributes
    typealias AttributeKey = AttributeScopes.FoundationAttributes.LinkAttribute

    func constrain(_ container: inout Attributes) {
        guard let link = container.link, MailBodyHTML.safeLink(link) == nil else { return }
        container.link = nil
    }
}

#endif
