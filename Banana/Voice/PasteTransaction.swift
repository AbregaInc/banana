#if BANANA_FEATURE_VOICE
import Foundation

enum DictationBoundarySpacing {
    static func format(
        insertion: String,
        precedingCharacter left: Character?,
        followingCharacter right: Character?
    ) -> String? {
        let trimmed = insertion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let prefix = space(between: left, and: trimmed.first)
        let suffix = space(between: trimmed.last, and: right)
        return prefix + trimmed + suffix
    }

    static func space(between left: Character?, and right: Character?) -> String {
        guard let left, let right, !left.isWhitespace, !right.isWhitespace,
              !"([{«“‘/@".contains(left), !".,!?;:)]}»”’/".contains(right),
              !isIdeographic(left), !isIdeographic(right) else {
            return ""
        }
        return " "
    }

    private static func isIdeographic(_ character: Character) -> Bool {
        character.unicodeScalars.contains {
            $0.properties.isIdeographic
                || (0x3040...0x30FF).contains($0.value)
                || (0x3000...0x303F).contains($0.value)
                || (0xFF01...0xFF60).contains($0.value)
        }
    }
}

enum PasteWaitDecision: Equatable, Sendable {
    case wait
    case restore
    case abandonRestore
}

struct PasteTransactionState: Equatable, Sendable {
    let ownedChangeCount: Int
    let stagedAt: Date
    private(set) var chordSentAt: Date?
    private(set) var firstReceiptAt: Date?
    private(set) var lastReceiptAt: Date?
    private(set) var receiptCount = 0

    init(ownedChangeCount: Int, stagedAt: Date) {
        self.ownedChangeCount = ownedChangeCount
        self.stagedAt = stagedAt
    }

    mutating func markChordSent(at now: Date) {
        chordSentAt = now
    }

    mutating func recordTextReceipt(at now: Date) {
        guard chordSentAt != nil else { return }
        if firstReceiptAt == nil {
            firstReceiptAt = now
        }
        lastReceiptAt = now
        receiptCount += 1
    }

    func evaluate(
        now: Date,
        currentChangeCount: Int,
        quietPeriod: TimeInterval = 0.25,
        maxWait: TimeInterval = 1.8
    ) -> PasteWaitDecision {
        guard currentChangeCount == ownedChangeCount else {
            return .abandonRestore
        }
        if let sent = chordSentAt, now.timeIntervalSince(sent) >= maxWait {
            return .restore
        }
        if let last = lastReceiptAt, now.timeIntervalSince(last) >= quietPeriod {
            return .restore
        }
        return .wait
    }
}

enum DeliveryTargetAssessment: Equatable, Sendable {
    case editable(role: String)
    case notEditable(role: String)
    case unknown(reason: String)

    var isCertainlyNotEditable: Bool {
        if case .notEditable = self { return true }
        return false
    }

    private static let nonEditableRoles: Set<String> = [
        "AXButton", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXMenuButton",
        "AXMenuItem", "AXMenu", "AXMenuBar", "AXMenuBarItem",
        "AXStaticText", "AXImage", "AXLink", "AXDisclosureTriangle",
        "AXScrollBar", "AXSlider", "AXIncrementor", "AXTabGroup", "AXToolbar",
        "AXSplitter", "AXDockItem",
    ]

    private static let editableRoles: Set<String> = [
        "AXTextField", "AXTextArea", "AXComboBox", "AXSecureTextField",
    ]

    static func classify(role: String, valueSettable: Bool) -> DeliveryTargetAssessment {
        if editableRoles.contains(role) || valueSettable {
            return .editable(role: role)
        }
        guard nonEditableRoles.contains(role) else {
            return .unknown(reason: "role_\(role)")
        }
        return .notEditable(role: role)
    }
}

struct PasteVerificationSnapshot: Equatable, Sendable {
    let role: String
    let value: String?
    let characterCount: Int?
    let caretLocation: Int?
    let caretLength: Int?
}

enum PasteVerificationVerdict: Equatable, Sendable {
    case confirmed
    case notLanded
    case unknown
}

enum PasteVerificationPolicy {
    static let maxReadableCharacters = 60_000
    private static let verifiableTextRoles: Set<String> = [
        "AXTextField", "AXTextArea", "AXComboBox",
    ]

    static func isVerifiableTextRole(_ role: String) -> Bool {
        verifiableTextRoles.contains(role)
    }

    static func evaluate(before: PasteVerificationSnapshot?, after: PasteVerificationSnapshot?) -> PasteVerificationVerdict {
        guard let before, let after,
              before.role == after.role,
              isVerifiableTextRole(before.role) else {
            return .unknown
        }
        if let prev = before.value, let cur = after.value, prev != cur {
            return .confirmed
        }
        if let prevCount = before.characterCount, let curCount = after.characterCount, prevCount != curCount {
            return .confirmed
        }
        if let prevLoc = before.caretLocation, let curLoc = after.caretLocation,
           prevLoc != curLoc || before.caretLength != after.caretLength {
            return .confirmed
        }
        let caretUnchanged = before.caretLocation != nil
            && before.caretLocation == after.caretLocation
            && before.caretLength == after.caretLength
        guard caretUnchanged else {
            return .unknown
        }
        let valueUnchanged = before.value != nil && before.value == after.value
        let countUnchanged = before.characterCount != nil && before.characterCount == after.characterCount
        return (valueUnchanged || countUnchanged) ? .notLanded : .unknown
    }
}

#if os(macOS)
import AppKit
import ApplicationServices
import Carbon.HIToolbox

enum AccessibilityMessagingTimeout {
    static let defaultSeconds: Float = 2.0
    static let probeSeconds: Float = 0.05

    static func configure(seconds: Float = defaultSeconds) {
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), seconds)
    }
}

enum PasteKeyCodeResolver {
    static let fallbackVirtualKeyCode: CGKeyCode = CGKeyCode(kVK_ANSI_V)

    @MainActor
    static func current() -> CGKeyCode {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else {
            return fallbackVirtualKeyCode
        }
        let data = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue() as Data
        return resolve(layoutData: data, keyboardType: UInt32(LMGetKbdType()))
    }

    static func resolve(layoutData: Data?, keyboardType: UInt32) -> CGKeyCode {
        guard let layoutData, !layoutData.isEmpty else {
            return fallbackVirtualKeyCode
        }
        return layoutData.withUnsafeBytes { bytes -> CGKeyCode in
            guard let layout = bytes.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else {
                return fallbackVirtualKeyCode
            }
            var characters = [UniChar](repeating: 0, count: 4)
            for key: UInt16 in 0..<128 {
                var dead: UInt32 = 0
                var length = 0
                let status = UCKeyTranslate(
                    layout,
                    key,
                    UInt16(kUCKeyActionDisplay),
                    UInt32(cmdKey >> 8),
                    keyboardType,
                    UInt32(kUCKeyTranslateNoDeadKeysMask),
                    &dead,
                    characters.count,
                    &length,
                    &characters
                )
                if status == noErr, length == 1, characters[0] == 118 {
                    return key
                }
            }
            return fallbackVirtualKeyCode
        }
    }
}

enum PasteOutcome: Equatable, Sendable {
    case restored(receiptCount: Int)
    case abandonedConflict
    case failedChord
}

@MainActor
final class MacPasteTransactionController {
    static let shared = MacPasteTransactionController()
    static let maxSnapshotBytes = 20 * 1024 * 1024

    private nonisolated static let transientType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
    private nonisolated static let concealedType = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
    private nonisolated static let autoGeneratedType = NSPasteboard.PasteboardType("org.nspasteboard.AutoGeneratedType")

    struct FocusedTargetSnapshot {
        let pid: pid_t
        let element: AXUIElement
        let value: String
        let precedingCharacter: Character?
        let followingCharacter: Character?
    }

    struct FocusedTargetProbe: @unchecked Sendable {
        let assessment: DeliveryTargetAssessment
        let snapshot: FocusedTargetSnapshot?
        let verificationBefore: PasteVerificationSnapshot?
        let element: AXUIElement?
        let pid: pid_t
        let role: String?
    }

    private final class SendableAXElement: @unchecked Sendable {
        let element: AXUIElement
        init(_ element: AXUIElement) { self.element = element }
    }

    private struct PasteboardSnapshot {
        let items: [[(NSPasteboard.PasteboardType, Data)]]
    }

    private final class LazyPromiseOwner: NSObject, NSPasteboardTypeOwner {
        let text: String
        var state: PasteTransactionState

        init(text: String, ownedChangeCount: Int, stagedAt: Date) {
            self.text = text
            self.state = PasteTransactionState(ownedChangeCount: ownedChangeCount, stagedAt: stagedAt)
        }

        func pasteboard(_ sender: NSPasteboard, provideDataForType type: NSPasteboard.PasteboardType) {
            if type == .string {
                sender.setString(text, forType: .string)
                state.recordTextReceipt(at: Date())
            } else if type == MacPasteTransactionController.transientType
                || type == MacPasteTransactionController.concealedType
                || type == MacPasteTransactionController.autoGeneratedType {
                sender.setData(Data(), forType: type)
            }
        }
    }

    private let pasteboard: NSPasteboard
    private let injectChord: @MainActor () -> Bool
    private var inFlightTask: Task<Void, Never>?

    init(
        pasteboard: NSPasteboard = .general,
        injectChord: @escaping @MainActor () -> Bool = MacPasteTransactionController.sendDefaultCommandV
    ) {
        self.pasteboard = pasteboard
        self.injectChord = injectChord
    }

    @discardableResult
    func paste(
        _ text: String,
        quietPeriod: TimeInterval = 0.25,
        maxWait: TimeInterval = 1.8
    ) async -> PasteOutcome {
        while let previous = inFlightTask {
            await previous.value
        }

        var outcome: PasteOutcome = .failedChord
        let task = Task { @MainActor in
            outcome = await self.performPaste(text, quietPeriod: quietPeriod, maxWait: maxWait)
        }
        inFlightTask = task
        await task.value
        inFlightTask = nil
        return outcome
    }

    private func performPaste(
        _ text: String,
        quietPeriod: TimeInterval,
        maxWait: TimeInterval
    ) async -> PasteOutcome {
        let snapshot = captureSnapshot()
        let initialStateDate = Date()

        let owner = LazyPromiseOwner(text: text, ownedChangeCount: 0, stagedAt: initialStateDate)
        let types: [NSPasteboard.PasteboardType] = [
            .string,
            Self.transientType,
            Self.concealedType,
            Self.autoGeneratedType,
        ]
        let ownedCount = pasteboard.declareTypes(types, owner: owner)
        owner.state = PasteTransactionState(ownedChangeCount: ownedCount, stagedAt: initialStateDate)
        owner.state.markChordSent(at: Date())

        let chordSent = injectChord()
        guard chordSent else {
            restore(snapshot: snapshot, expectedChangeCount: ownedCount)
            withExtendedLifetime(owner) {}
            return .failedChord
        }

        while true {
            let decision = owner.state.evaluate(
                now: Date(),
                currentChangeCount: pasteboard.changeCount,
                quietPeriod: quietPeriod,
                maxWait: maxWait
            )
            switch decision {
            case .wait:
                try? await Task.sleep(for: .milliseconds(25))
            case .restore:
                let receipts = owner.state.receiptCount
                let didRestore = restore(snapshot: snapshot, expectedChangeCount: ownedCount)
                withExtendedLifetime(owner) {}
                return didRestore ? .restored(receiptCount: receipts) : .abandonedConflict
            case .abandonRestore:
                withExtendedLifetime(owner) {}
                return .abandonedConflict
            }
        }
    }

    static func probeFocusedTargetAsync() async -> FocusedTargetProbe {
        let frontmostPID = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0
        return await Task.detached(priority: .userInitiated) {
            Self.probeFocusedTargetSync(fallbackPID: frontmostPID)
        }.value
    }

    static func verifyPasteAsync(
        element: AXUIElement,
        role: String,
        before: PasteVerificationSnapshot,
        settleNanoseconds: UInt64 = 120_000_000
    ) async -> PasteVerificationVerdict {
        guard PasteVerificationPolicy.isVerifiableTextRole(role) else {
            return .unknown
        }
        try? await Task.sleep(nanoseconds: settleNanoseconds)
        guard !Task.isCancelled else { return .unknown }
        let box = SendableAXElement(element)
        return await Task.detached(priority: .userInitiated) {
            let after = Self.readVerificationSnapshot(from: box.element, expectedRole: role)
            return PasteVerificationPolicy.evaluate(before: before, after: after)
        }.value
    }

    static func focusedTargetSnapshot() -> FocusedTargetSnapshot? {
        guard AXIsProcessTrusted(),
              let frontmost = NSWorkspace.shared.frontmostApplication else {
            return nil
        }
        return probeFocusedTargetSync(fallbackPID: frontmost.processIdentifier).snapshot
    }

    nonisolated private static func probeFocusedTargetSync(fallbackPID: pid_t) -> FocusedTargetProbe {
        guard AXIsProcessTrusted() else {
            return FocusedTargetProbe(
                assessment: .unknown(reason: "accessibility_not_trusted"),
                snapshot: nil,
                verificationBefore: nil,
                element: nil,
                pid: 0,
                role: nil
            )
        }
        let systemWide = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWide, AccessibilityMessagingTimeout.probeSeconds)
        var focusedRef: CFTypeRef?
        let focusedResult = AXUIElementCopyAttributeValue(
            systemWide,
            kAXFocusedUIElementAttribute as CFString,
            &focusedRef
        )
        guard focusedResult == .success,
              let focusedRef,
              CFGetTypeID(focusedRef) == AXUIElementGetTypeID() else {
            return FocusedTargetProbe(
                assessment: .unknown(reason: "focused_element_\(focusedResult.rawValue)"),
                snapshot: nil,
                verificationBefore: nil,
                element: nil,
                pid: 0,
                role: nil
            )
        }
        let axElement = unsafeBitCast(focusedRef, to: AXUIElement.self)
        AXUIElementSetMessagingTimeout(axElement, AccessibilityMessagingTimeout.probeSeconds)

        var pid: pid_t = fallbackPID
        AXUIElementGetPid(axElement, &pid)

        var roleRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axElement, kAXRoleAttribute as CFString, &roleRef) == .success,
              let role = roleRef as? String else {
            return FocusedTargetProbe(
                assessment: .unknown(reason: "role_unreadable"),
                snapshot: nil,
                verificationBefore: nil,
                element: axElement,
                pid: pid,
                role: nil
            )
        }

        var valueSettable = DarwinBoolean(false)
        let settableStatus = AXUIElementIsAttributeSettable(axElement, kAXValueAttribute as CFString, &valueSettable)
        let assessment = DeliveryTargetAssessment.classify(
            role: role,
            valueSettable: settableStatus == .success && valueSettable.boolValue
        )

        guard isNonSecureElement(axElement) else {
            return FocusedTargetProbe(
                assessment: assessment,
                snapshot: nil,
                verificationBefore: nil,
                element: axElement,
                pid: pid,
                role: role
            )
        }

        let charCount = readCharacterCount(from: axElement)
        let canReadValue = charCount == nil || charCount! <= PasteVerificationPolicy.maxReadableCharacters
        let value = canReadValue ? readTextValue(from: axElement) : nil
        let selectedRange = readSelectedTextRange(from: axElement)

        var preceding: Character?
        var following: Character?
        if let value, let range = selectedRange, range.location >= 0 {
            let nsValue = value as NSString
            if range.location > 0 && range.location <= nsValue.length {
                let prevStart = nsValue.rangeOfComposedCharacterSequence(at: range.location - 1)
                if let swiftRange = Range(prevStart, in: value) {
                    preceding = value[swiftRange].first
                }
            }
            let nextOffset = range.location + max(0, range.length)
            if nextOffset < nsValue.length {
                let nextStart = nsValue.rangeOfComposedCharacterSequence(at: nextOffset)
                if let swiftRange = Range(nextStart, in: value) {
                    following = value[swiftRange].first
                }
            }
        }

        let snapshot = value.map {
            FocusedTargetSnapshot(
                pid: pid,
                element: axElement,
                value: $0,
                precedingCharacter: preceding,
                followingCharacter: following
            )
        }
        let verification = PasteVerificationPolicy.isVerifiableTextRole(role)
            ? PasteVerificationSnapshot(
                role: role,
                value: value,
                characterCount: charCount ?? value?.count,
                caretLocation: selectedRange?.location,
                caretLength: selectedRange?.length
            )
            : nil
        return FocusedTargetProbe(
            assessment: assessment,
            snapshot: snapshot,
            verificationBefore: verification,
            element: axElement,
            pid: pid,
            role: role
        )
    }

    nonisolated private static func readVerificationSnapshot(from element: AXUIElement, expectedRole: String) -> PasteVerificationSnapshot? {
        AXUIElementSetMessagingTimeout(element, AccessibilityMessagingTimeout.probeSeconds)
        var roleRef: CFTypeRef?
        let role = (AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &roleRef) == .success ? roleRef as? String : nil) ?? expectedRole
        guard isNonSecureElement(element) else { return nil }
        let charCount = readCharacterCount(from: element)
        let canReadValue = charCount == nil || charCount! <= PasteVerificationPolicy.maxReadableCharacters
        let value = canReadValue ? readTextValue(from: element) : nil
        let range = readSelectedTextRange(from: element)
        return PasteVerificationSnapshot(
            role: role,
            value: value,
            characterCount: charCount ?? value?.count,
            caretLocation: range?.location,
            caretLength: range?.length
        )
    }

    nonisolated private static func readCharacterCount(from element: AXUIElement) -> Int? {
        var countRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXNumberOfCharactersAttribute as CFString, &countRef) == .success,
              let number = countRef as? NSNumber else {
            return nil
        }
        return number.intValue
    }

    nonisolated private static func readSelectedTextRange(from element: AXUIElement) -> CFRange? {
        var rangeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &rangeRef) == .success,
              let axRange = rangeRef,
              CFGetTypeID(axRange) == AXValueGetTypeID() else {
            return nil
        }
        var cfRange = CFRange(location: 0, length: 0)
        guard AXValueGetValue(unsafeBitCast(axRange, to: AXValue.self), .cfRange, &cfRange) else {
            return nil
        }
        return cfRange
    }

    static func sendDefaultCommandV() -> Bool {
        let keyCode = PasteKeyCodeResolver.current()
        guard let source = CGEventSource(stateID: .hidSystemState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) else {
            return false
        }
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.post(tap: .cgAnnotatedSessionEventTap)
        up.post(tap: .cgAnnotatedSessionEventTap)
        return true
    }

    nonisolated static func readTextValue(from element: AXUIElement) -> String? {
        AXUIElementSetMessagingTimeout(element, AccessibilityMessagingTimeout.probeSeconds)
        guard isNonSecureElement(element) else { return nil }
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &ref) == .success,
              let value = ref as? String else {
            return nil
        }
        return value
    }

    nonisolated static func isNonSecureElement(_ element: AXUIElement) -> Bool {
        AXUIElementSetMessagingTimeout(element, AccessibilityMessagingTimeout.probeSeconds)
        var roleRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &roleRef) == .success,
           let role = roleRef as? String,
           role == "AXSecureTextField" {
            return false
        }
        var subroleRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &subroleRef) == .success,
           let subrole = subroleRef as? String,
           subrole == (kAXSecureTextFieldSubrole as String) {
            return false
        }
        return true
    }

    private func captureSnapshot() -> PasteboardSnapshot {
        guard let existingItems = pasteboard.pasteboardItems, !existingItems.isEmpty else {
            return PasteboardSnapshot(items: [])
        }
        let encodedItems: [[(NSPasteboard.PasteboardType, Data)]] = existingItems.compactMap { item in
            let entries: [(NSPasteboard.PasteboardType, Data)] = item.types.compactMap { type in
                guard type != Self.transientType,
                      type != Self.concealedType,
                      type != Self.autoGeneratedType,
                      let data = item.data(forType: type),
                      data.count <= Self.maxSnapshotBytes else {
                    return nil
                }
                return (type, data)
            }
            return entries.isEmpty ? nil : entries
        }
        return PasteboardSnapshot(items: encodedItems)
    }

    @discardableResult
    private func restore(snapshot: PasteboardSnapshot, expectedChangeCount: Int) -> Bool {
        guard pasteboard.changeCount == expectedChangeCount else {
            return false
        }
        pasteboard.clearContents()
        guard !snapshot.items.isEmpty else {
            return true
        }
        let objects: [NSPasteboardItem] = snapshot.items.map { pairs in
            let item = NSPasteboardItem()
            for (type, data) in pairs {
                item.setData(data, forType: type)
            }
            return item
        }
        return pasteboard.writeObjects(objects)
    }
}
#endif
#endif
