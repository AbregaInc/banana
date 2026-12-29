#if !BANANA_PUBLIC
import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

#if os(iOS)
typealias MailLayoutView = UIView
private typealias MailListEditorView = UITextView
private typealias MailIndentPath = UIBezierPath
#else
typealias MailLayoutView = NSView
private typealias MailListEditorView = NSTextView
private typealias MailIndentPath = NSBezierPath
#endif

@MainActor
struct MailListLayout {
    let text: AttributedString

    final class Anchor: MailLayoutView {
        private weak var editor: MailListEditorView?
        private var applied: [CGRect] = []
        private var pending: Task<Void, Never>?
        private var source: AttributedString?
        private var width: CGFloat = 0
        private var typeSize: DynamicTypeSize?
        private var direction: LayoutDirection?

        func update(_ value: AttributedString, environment: EnvironmentValues) {
            let changed = typeSize != environment.dynamicTypeSize || direction != environment.layoutDirection
            typeSize = environment.dynamicTypeSize
            direction = environment.layoutDirection
            schedule(value, force: changed)
        }

        private func schedule(_ value: AttributedString, force: Bool) {
            guard force || source != value else { return }
            source = value
            pending?.cancel()
            guard !applied.isEmpty || value.characters.split(whereSeparator: \.isNewline).contains(where: {
                MailRichText.mark(of: String($0.prefix(16)))?.listDepth != nil
            }) else { return }
            pending = Task { @MainActor [weak self] in
                await Task.yield()
                guard let self, !Task.isCancelled, self.bounds.width > 0 else { return }
                self.refresh(value)
            }
        }

        #if os(iOS)
        override func layoutSubviews() {
            super.layoutSubviews()
            resized()
        }
        #else
        override func layout() {
            super.layout()
            resized()
        }
        #endif

        private func resized() {
            guard width != bounds.width, let source else { return }
            width = bounds.width
            schedule(source, force: true)
        }

        private func locate(in view: MailLayoutView, at center: CGPoint) -> MailListEditorView? {
            guard view !== self, !view.isHidden else { return nil }
            if let field = view as? MailListEditorView, field.isEditable,
               field.bounds.contains(field.convert(center, from: self)) { return field }
            for child in view.subviews {
                if let match = locate(in: child, at: center) { return match }
            }
            return nil
        }

        private func refresh(_ value: AttributedString) {
            let center = CGPoint(x: bounds.midX, y: bounds.midY)
            let field: MailListEditorView?
            if let editor, editor.superview != nil, editor.window === window,
               editor.bounds.contains(editor.convert(center, from: self)) {
                field = editor
            } else {
                var parent = superview
                var found: MailListEditorView?
                while let node = parent, node.bounds.width <= bounds.width + 2 * DS.Space.xl {
                    found = locate(in: node, at: center)
                    if found != nil { break }
                    parent = node.superview
                }
                field = found
            }
            guard let field, let layout = field.textLayoutManager, let container = layout.textContainer,
                  let storage = layout.textContentManager as? NSTextContentStorage,
                  let original = storage.textStorage?.string, original == String(value.characters) else { return }
            if field !== editor { applied = []; editor = field }
            guard container.exclusionPaths.isEmpty || container.exclusionPaths.map(\.bounds) == applied else { return }
            var current = container.exclusionPaths.map(\.bounds)
            let initial = current
            let maximumReflows = 5
            for pass in 0...maximumReflows {
                let next = indents(in: layout, width: container.size.width, storage: storage)
                if next == current { break }
                current = pass == maximumReflows ? [] : next
                container.exclusionPaths = current.map { MailIndentPath(rect: $0) }
            }
            applied = current
            if initial != current {
                layout.textViewportLayoutController.layoutViewport()
            }
        }

        private func indents(in layout: NSTextLayoutManager, width: CGFloat, storage: NSTextContentStorage) -> [CGRect] {
            var paths: [CGRect] = []
            layout.enumerateTextLayoutFragments(from: storage.documentRange.location, options: [.ensuresLayout]) { fragment in
                let lines = fragment.textLineFragments
                guard lines.count > 1, let first = lines.first, let last = lines.last,
                      let paragraph = fragment.textElement as? NSTextParagraph,
                      let marker = MailRichText.mark(of: String(paragraph.attributedString.string.prefix(16))),
                      marker.listDepth != nil, marker.length < first.characterRange.length else { return true }
                let start = first.locationForCharacter(at: 0).x
                let label = first.locationForCharacter(at: marker.length).x
                let indent = abs(label - start)
                let top = first.typographicBounds.maxY + 1
                let height = last.typographicBounds.maxY - top - 1
                guard indent > 0, indent < width / 2, height > 0 else { return true }
                paths.append(CGRect(x: label < start ? width - indent : 0,
                                    y: fragment.layoutFragmentFrame.minY + top, width: indent, height: height))
                return true
            }
            return paths
        }
    }
}

#if os(iOS)
extension MailListLayout: UIViewRepresentable {
    func makeUIView(context: Context) -> Anchor { Anchor() }
    func updateUIView(_ view: Anchor, context: Context) { view.update(text, environment: context.environment) }
}
#else
extension MailListLayout: NSViewRepresentable {
    func makeNSView(context: Context) -> Anchor { Anchor() }
    func updateNSView(_ view: Anchor, context: Context) { view.update(text, environment: context.environment) }
}
#endif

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
        container.font = traits.isBold || traits.isItalic ? MailRichText.editorFont.bold(traits.isBold).italic(traits.isItalic) : nil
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
