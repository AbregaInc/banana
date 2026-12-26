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
    case protected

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
        "AXTextField", "AXTextArea", "AXComboBox",
    ]

    static func classify(role: String, valueSettable: Bool) -> DeliveryTargetAssessment {
        if role == "AXSecureTextField" { return .protected }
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
    case unverified
    case consistentSizeAndSelection
}

enum PasteVerificationPolicy {
    static let maxReadableCharacters = 60_000

    static func evaluate(before: PasteVerificationSnapshot?, after: PasteVerificationSnapshot?,
                         insertion: String) -> PasteVerificationVerdict {
        guard let before, let after, before.role == after.role, !before.role.isEmpty,
              before.role != "AXSecureTextField", !insertion.isEmpty,
              let start = before.caretLocation, let length = before.caretLength,
              start >= 0, length >= 0, let count = before.value?.utf16.count ?? before.characterCount,
              start <= count, length <= count - start else { return .unverified }
        let sameSelection = start == after.caretLocation && length == after.caretLength
        if let original = before.value {
            guard let actual = after.value,
                  let range = Range(NSRange(location: start, length: length), in: original) else { return .unverified }
            let expected = original.replacingCharacters(in: range, with: insertion)
            if actual.utf16.elementsEqual(original.utf16) {
                if sameSelection { return .notLanded }
                guard length > 0, after.caretLength == 0, after.caretLocation == start + length else { return .unverified }
            }
            return expected.utf16.elementsEqual(actual.utf16) ? .confirmed : .unverified
        }
        let inserted = insertion.utf16.count
        guard let newCount = after.characterCount, inserted <= Int.max - (count - length) else { return .unverified }
        if newCount == count && sameSelection && after.value == nil { return .notLanded }
        guard newCount == count - length + inserted, newCount != count,
              after.caretLength == 0, after.caretLocation == start + inserted else { return .unverified }
        if let actual = after.value {
            guard actual.utf16.count == newCount,
                  actual.utf16.dropFirst(start).prefix(inserted).elementsEqual(insertion.utf16) else { return .unverified }
        }
        return .consistentSizeAndSelection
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
    case restored(receiptCount: Int, changeCount: Int)
    case abandonedConflict(receiptCount: Int)
    case failedChord(changeCount: Int)
    case changedTarget

    func delivered(_ verdict: PasteVerificationVerdict) -> Bool {
        switch self {
        case .restored(let receipts, _):
            return receipts > 0 && (verdict == .confirmed || verdict == .consistentSizeAndSelection)
        case .abandonedConflict(let receipts): return receipts > 0 && verdict == .confirmed
        case .failedChord, .changedTarget: return false
        }
    }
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

        func allowsDictation(secureInput: Bool) -> Bool {
            guard !secureInput else { return false }
            switch assessment {
            case .protected: return false
            case .unknown(let reason): return reason == "accessibility_not_trusted"
            case .notEditable: return true
            case .editable(let expectedRole):
                guard role == expectedRole, let before = verificationBefore, before.role == expectedRole,
                      let start = before.caretLocation, let length = before.caretLength,
                      start >= 0, length >= 0, length <= Int.max - start else { return false }
                guard let limit = before.value?.utf16.count ?? before.characterCount else { return false }
                return start + length <= limit
            }
        }

        func matches(_ current: Self) -> Bool {
            guard allowsDictation(secureInput: false), assessment == current.assessment,
                  pid > 0, pid == current.pid, let role, role == current.role, role != "AXSecureTextField",
                  let element, let active = current.element, CFEqual(element, active),
                  verificationBefore == current.verificationBefore else { return false }
            switch (snapshot?.value, current.snapshot?.value) {
            case (.none, .none): return true
            case (.some(let previous), .some(let updated)): return previous.utf16.elementsEqual(updated.utf16)
            default: return false
            }
        }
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
                if sender.setString(text, forType: .string) { state.recordTextReceipt(at: Date()) }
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
        maxWait: TimeInterval = 1.8,
        permitted: @escaping @MainActor () async -> Bool = { true }
    ) async -> PasteOutcome {
        let previous = inFlightTask
        var outcome: PasteOutcome = .changedTarget
        let task = Task { @MainActor in
            await previous?.value
            guard !Task.isCancelled else { return }
            let changeCount = self.pasteboard.changeCount
            guard let snapshot = self.captureSnapshot(), await permitted(), !Task.isCancelled,
                  changeCount == self.pasteboard.changeCount else { return }
            outcome = await self.performPaste(text, snapshot: snapshot, quietPeriod: quietPeriod, maxWait: maxWait)
        }
        inFlightTask = task
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        if inFlightTask == task { inFlightTask = nil }
        return outcome
    }

    private func performPaste(
        _ text: String,
        snapshot: PasteboardSnapshot,
        quietPeriod: TimeInterval,
        maxWait: TimeInterval
    ) async -> PasteOutcome {
        guard !Task.isCancelled else { return .changedTarget }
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
            let restored = restore(snapshot: snapshot, expectedChangeCount: ownedCount)
            withExtendedLifetime(owner) {}
            return restored ? .failedChord(changeCount: pasteboard.changeCount) : .changedTarget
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
                if Task.isCancelled {
                    await Task { try? await Task.sleep(for: .milliseconds(25)) }.value
                } else {
                    try? await Task.sleep(for: .milliseconds(25))
                }
            case .restore:
                let receipts = owner.state.receiptCount
                let didRestore = restore(snapshot: snapshot, expectedChangeCount: ownedCount)
                withExtendedLifetime(owner) {}
                return didRestore
                    ? .restored(receiptCount: receipts, changeCount: pasteboard.changeCount)
                    : .abandonedConflict(receiptCount: receipts)
            case .abandonRestore:
                withExtendedLifetime(owner) {}
                return .abandonedConflict(receiptCount: owner.state.receiptCount)
            }
        }
    }

    static func probeFocusedTargetAsync() async -> FocusedTargetProbe {
        let frontmostPID = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0
        return await Task.detached(priority: .userInitiated) {
            Self.probeFocusedTargetSync(fallbackPID: frontmostPID)
        }.value
    }

    static var secureInput: Bool { IsSecureEventInputEnabled() }

    static func remainsFocused(_ target: FocusedTargetProbe) async -> Bool {
        guard !Task.isCancelled, !secureInput, target.assessment != .protected,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == target.pid else { return false }
        let current = await probeFocusedTargetAsync()
        return !Task.isCancelled && !secureInput && target.matches(current)
            && NSWorkspace.shared.frontmostApplication?.processIdentifier == target.pid
    }

    static func verifyPasteAsync(
        element: AXUIElement,
        role: String,
        before: PasteVerificationSnapshot,
        insertion: String,
        settleDuration: Duration = .milliseconds(120)
    ) async -> PasteVerificationVerdict {
        try? await Task.sleep(for: settleDuration)
        guard !Task.isCancelled else { return .unverified }
        let box = SendableAXElement(element)
        return await Task.detached(priority: .userInitiated) {
            let after = Self.readVerificationSnapshot(from: box.element, expectedRole: role)
            return PasteVerificationPolicy.evaluate(before: before, after: after, insertion: insertion)
        }.value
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

        var pid: pid_t = 0
        guard AXUIElementGetPid(axElement, &pid) == .success, pid > 0, pid == fallbackPID else {
            return FocusedTargetProbe(assessment: .unknown(reason: "process_changed"), snapshot: nil,
                                      verificationBefore: nil, element: nil, pid: 0, role: nil)
        }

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
                assessment: .protected,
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
        let verification = PasteVerificationSnapshot(
            role: role,
            value: value,
            characterCount: charCount ?? value?.utf16.count,
            caretLocation: selectedRange?.location,
            caretLength: selectedRange?.length
        )
        var finalFocus: CFTypeRef?
        guard AXUIElementCopyAttributeValue(systemWide, kAXFocusedUIElementAttribute as CFString, &finalFocus) == .success,
              let finalFocus, CFGetTypeID(finalFocus) == AXUIElementGetTypeID(), CFEqual(finalFocus, axElement) else {
            return FocusedTargetProbe(assessment: .unknown(reason: "focus_changed"), snapshot: nil,
                                      verificationBefore: nil, element: nil, pid: 0, role: nil)
        }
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
            characterCount: charCount ?? value?.utf16.count,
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
        guard AXValueGetValue(unsafeBitCast(axRange, to: AXValue.self), .cfRange, &cfRange),
              cfRange.location >= 0, cfRange.length >= 0, cfRange.length <= Int.max - cfRange.location else {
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
        guard !IsSecureEventInputEnabled(),
              AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &roleRef) == .success,
              let role = roleRef as? String, role != "AXSecureTextField" else { return false }
        var subroleRef: CFTypeRef?
        switch AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &subroleRef) {
        case .attributeUnsupported, .noValue: return true
        case .success:
            guard let subrole = subroleRef as? String else { return false }
            return subrole != (kAXSecureTextFieldSubrole as String)
        default: return false
        }
    }

    private func captureSnapshot() -> PasteboardSnapshot? {
        guard let existingItems = pasteboard.pasteboardItems else { return nil }
        let protectedTypes = [Self.transientType, Self.concealedType, Self.autoGeneratedType]
        guard existingItems.allSatisfy({ !$0.types.isEmpty && $0.types.allSatisfy { !protectedTypes.contains($0) } }) else {
            return nil
        }
        var remaining = Self.maxSnapshotBytes
        var encodedItems: [[(NSPasteboard.PasteboardType, Data)]] = []
        for item in existingItems {
            var entries: [(NSPasteboard.PasteboardType, Data)] = []
            for type in item.types {
                guard let data = item.data(forType: type), data.count <= remaining else { return nil }
                remaining -= data.count
                entries.append((type, data))
            }
            encodedItems.append(entries)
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
