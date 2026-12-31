#if !BANANA_PUBLIC
#if os(iOS)
import SwiftUI
import UIKit

struct MailConversationPager: View {
    let session: MailSession
    let reader: MailReaderModel
    let feed: MailListFeed
    let inlineComposer: Bool

    @State private var pages: [MailReaderModel]
    @State private var scroll: ScrollPosition
    @State private var phase: ScrollPhase = .idle
    @State private var swiped = false
    @State private var stale = false
    @State private var sides = EdgeInsets()
    @State private var pageWidth: CGFloat = 0

    init(session: MailSession, reader: MailReaderModel, feed: MailListFeed, inlineComposer: Bool) {
        self.session = session
        self.reader = reader
        self.feed = feed
        self.inlineComposer = inlineComposer
        _pages = State(initialValue: Self.pages(around: reader, in: session))
        _scroll = State(initialValue: ScrollPosition(id: reader.id))
    }

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 0) {
                ForEach(pages, id: \.id) { page in
                    MailConversationContent(session: session, reader: page, inlineComposer: inlineComposer,
                                            isShown: page.id == reader.id)
                        .padding(.leading, sides.leading)
                        .padding(.trailing, sides.trailing)
                        .containerRelativeFrame(.horizontal)
                        .id(page.id)
                        .accessibilityHidden(page.id != reader.id)
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .ignoresSafeArea(.container, edges: .horizontal)
        .onGeometryChange(for: EdgeInsets.self) { $0.safeAreaInsets } action: { sides = $0 }
        .onGeometryChange(for: CGFloat.self) { $0.size.width.rounded() } action: { width in
            guard width > 0, width != pageWidth else { return }
            pageWidth = width
            show(reader.id)
        }
        .scrollPosition($scroll)
        .scrollIndicators(.hidden)
        .accessibilityIdentifier(MailID.pager)
        .onAppear { show(reader.id) }
        .onScrollPhaseChange { _, new in
            phase = new
            if new == .interacting { swiped = true }
            if new == .idle { cameToRest() }
        }
        .onChange(of: reader.id) { _, _ in refresh(fromFeed: false) }
        .onReceive(feed.$shown.dropFirst()) { _ in
            guard reader.id == session.navigation.open, reader.id == session.model.open?.id else { return }
            if phase == .idle { refresh(fromFeed: true) } else { stale = true }
        }
    }

    private func cameToRest() {
        guard reader.id == session.navigation.open, reader.id == session.model.open?.id else { return }
        let landed = scroll.viewID(type: MailConversationID.self)
        let byHand = swiped
        swiped = false
        if let landed, landed != reader.id {
            if byHand, session.settle(on: landed) { return }
            show(reader.id)
        }
        if stale {
            stale = false
            refresh(fromFeed: true)
        }
    }

    private func refresh(fromFeed: Bool = false) {
        guard reader.id == session.navigation.open, reader.id == session.model.open?.id else { return }
        let next = Self.pages(around: reader, in: session)
        let oldIndex = pages.firstIndex { $0.id == reader.id }
        let newIndex = next.firstIndex { $0.id == reader.id }
        if fromFeed, oldIndex != newIndex {
            session.reanchorPager()
            session.keepPreparedNeighbours()
            return
        }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            if next.map(\.id) != pages.map(\.id) { pages = next }
            scroll.scrollTo(id: reader.id)
        }
        session.keepPreparedNeighbours()
    }

    private func show(_ id: MailConversationID) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { scroll.scrollTo(id: id) }
    }

    private static func pages(around reader: MailReaderModel, in session: MailSession) -> [MailReaderModel] {
        var pages = [reader]
        let model = session.model
        if let newer = model.neighbourID(of: reader.id, .newer), !newer.isWhatsApp {
            pages.insert(session.reader(for: newer), at: 0)
        }
        if let older = model.neighbourID(of: reader.id, .older), !older.isWhatsApp {
            pages.append(session.reader(for: older))
        }
        return pages
    }
}

struct MailEdgeBack: ViewModifier {
    let session: MailSession
    @State private var pull: CGFloat = 0
    @State private var width: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .offset(x: pull)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .gesture(MailEdgePan(changed: { pull = max(0, $0) }, ended: ended))
    }

    private func ended(_ translation: CGFloat, _ velocity: CGFloat) {
        let closes = width > 0 && (translation > width / 3 || velocity > 600) && velocity > -200
        if closes {
            withAnimation(.snappy(duration: 0.22)) { pull = width } completion: { session.close() }
        } else {
            withAnimation(.snappy(duration: 0.25)) { pull = 0 }
        }
    }
}

private struct MailEdgePan: UIGestureRecognizerRepresentable {
    let changed: (CGFloat) -> Void
    let ended: (_ translation: CGFloat, _ velocity: CGFloat) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIScreenEdgePanGestureRecognizer {
        let recognizer = UIScreenEdgePanGestureRecognizer()
        recognizer.edges = .left
        recognizer.delegate = context.coordinator
        return recognizer
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIScreenEdgePanGestureRecognizer, context: Context) {
        let translation = recognizer.translation(in: nil).x
        switch recognizer.state {
        case .began, .changed: changed(translation)
        case .ended: ended(translation, recognizer.velocity(in: nil).x)
        case .cancelled, .failed: ended(0, 0)
        default: break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            other.view is UIScrollView
        }
    }
}
#endif
#endif
