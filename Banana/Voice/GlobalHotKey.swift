#if BANANA_FEATURE_VOICE
import Foundation

enum DictationShortcutPreset: String, CaseIterable, Identifiable, Codable, Sendable {
    case rightOption
    case rightCommand
    case optionSpace
    case controlSpace

    static let defaultsKey = "systemDictationShortcut"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .rightOption: "Right Option (⌥)"
        case .rightCommand: "Right Command (⌘)"
        case .optionSpace: "Option + Space (⌥Space)"
        case .controlSpace: "Control + Space (⌃Space)"
        }
    }

    var isModifierOnly: Bool {
        switch self {
        case .rightOption, .rightCommand: true
        case .optionSpace, .controlSpace: false
        }
    }
}

struct DictationHotKeyMachine: Equatable, Sendable {
    enum Event: Equatable, Sendable {
        case keyDown(Date)
        case keyUp(Date)
        case tick(Date)
        case escapePressed
        case otherKeyPressed
    }

    enum Action: Equatable, Sendable {
        case none
        case startRecording(handsFree: Bool)
        case lockHandsFree
        case stopAndCommit
        case cancel
    }

    enum State: Equatable, Sendable {
        case idle
        case pressedInitially(downAt: Date)
        case awaitingDoubleTapOrCommit(releasedAt: Date)
        case keyedActive(downAt: Date)
        case handsFreeLocked
    }

    let isModifierOnly: Bool
    let holdThresholdSeconds: TimeInterval
    let doubleTapWindowSeconds: TimeInterval
    private(set) var state: State = .idle

    init(
        isModifierOnly: Bool,
        holdThresholdSeconds: TimeInterval = 0.35,
        doubleTapWindowSeconds: TimeInterval = 0.35
    ) {
        self.isModifierOnly = isModifierOnly
        self.holdThresholdSeconds = holdThresholdSeconds
        self.doubleTapWindowSeconds = doubleTapWindowSeconds
    }

    var isActive: Bool {
        state != .idle
    }

    mutating func handle(_ event: Event) -> Action {
        switch event {
        case .escapePressed:
            guard state != .idle else { return .none }
            state = .idle
            return .cancel

        case .otherKeyPressed:
            if case .pressedInitially = state {
                state = .idle
                return .cancel
            }
            return .none

        case .tick(let now):
            if case .awaitingDoubleTapOrCommit(let releasedAt) = state,
               now.timeIntervalSince(releasedAt) >= doubleTapWindowSeconds {
                state = .idle
                return .stopAndCommit
            }
            return .none

        case .keyDown(let now):
            if isModifierOnly {
                switch state {
                case .idle:
                    state = .pressedInitially(downAt: now)
                    return .startRecording(handsFree: false)
                case .awaitingDoubleTapOrCommit(let releasedAt):
                    if now.timeIntervalSince(releasedAt) <= doubleTapWindowSeconds {
                        state = .handsFreeLocked
                        return .lockHandsFree
                    } else {
                        state = .pressedInitially(downAt: now)
                        return .startRecording(handsFree: false)
                    }
                case .handsFreeLocked:
                    state = .idle
                    return .stopAndCommit
                case .pressedInitially, .keyedActive:
                    return .none
                }
            } else {
                switch state {
                case .idle:
                    state = .keyedActive(downAt: now)
                    return .startRecording(handsFree: true)
                case .handsFreeLocked:
                    state = .idle
                    return .stopAndCommit
                case .keyedActive, .pressedInitially, .awaitingDoubleTapOrCommit:
                    return .none
                }
            }

        case .keyUp(let now):
            if isModifierOnly {
                switch state {
                case .pressedInitially(let downAt):
                    if now.timeIntervalSince(downAt) >= holdThresholdSeconds {
                        state = .idle
                        return .stopAndCommit
                    } else {
                        state = .awaitingDoubleTapOrCommit(releasedAt: now)
                        return .none
                    }
                case .idle, .awaitingDoubleTapOrCommit, .keyedActive, .handsFreeLocked:
                    return .none
                }
            } else {
                switch state {
                case .keyedActive(let downAt):
                    if now.timeIntervalSince(downAt) >= holdThresholdSeconds {
                        state = .idle
                        return .stopAndCommit
                    } else {
                        state = .handsFreeLocked
                        return .none
                    }
                case .idle, .pressedInitially, .awaitingDoubleTapOrCommit, .handsFreeLocked:
                    return .none
                }
            }
        }
    }

    mutating func reset() {
        state = .idle
    }
}

#if os(macOS)
import AppKit
import Carbon.HIToolbox

@MainActor
final class MacCarbonHotKeyRegistry {
    static let shared = MacCarbonHotKeyRegistry()

    private struct KeyID: Hashable {
        let signature: UInt32
        let id: UInt32
    }

    private struct Registration {
        let ref: EventHotKeyRef
        let handler: @MainActor () -> Void
    }

    private var registrations: [KeyID: Registration] = [:]
    private var eventHandlerRef: EventHandlerRef?

    private init() {}

    func register(
        signature: UInt32,
        id: UInt32,
        keyCode: UInt32,
        modifiers: UInt32,
        handler: @escaping @MainActor () -> Void
    ) {
        installEventHandlerIfNeeded()
        unregister(signature: signature, id: id)

        var hotKeyRef: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: OSType(signature), id: id)
        let status = RegisterEventHotKey(
            keyCode,
            modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )
        if status == noErr, let hotKeyRef {
            registrations[KeyID(signature: signature, id: id)] = Registration(ref: hotKeyRef, handler: handler)
        }
    }

    func unregister(signature: UInt32, id: UInt32) {
        let key = KeyID(signature: signature, id: id)
        guard let existing = registrations.removeValue(forKey: key) else { return }
        UnregisterEventHotKey(existing.ref)
    }

    private func installEventHandlerIfNeeded() {
        guard eventHandlerRef == nil else { return }
        var spec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, _ -> OSStatus in
                guard let event else { return noErr }
                var hotKeyID = EventHotKeyID()
                let status = GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )
                guard status == noErr else { return noErr }
                let sig = UInt32(hotKeyID.signature)
                let keyId = hotKeyID.id
                Task { @MainActor in
                    MacCarbonHotKeyRegistry.shared.dispatch(signature: sig, id: keyId)
                }
                return noErr
            },
            1,
            &spec,
            nil,
            &eventHandlerRef
        )
    }

    private func dispatch(signature: UInt32, id: UInt32) {
        registrations[KeyID(signature: signature, id: id)]?.handler()
    }
}

@MainActor
final class MacGlobalHotKeyController {
    private static let dictationCarbonSignature: UInt32 = 0x424E_4443
    private static let shortcutCarbonID: UInt32 = 1
    private static let escapeCarbonID: UInt32 = 2

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var machine: DictationHotKeyMachine
    private var modifierIsDown = false
    private var keyedIsDown = false
    private var tickTask: Task<Void, Never>?
    private var secureInputTask: Task<Void, Never>?
    private var secureInputActive = false
    private var shadowShortcutRegistered = false
    private var shadowEscapeRegistered = false
    private var preset: DictationShortcutPreset
    private let onAction: @MainActor (DictationHotKeyMachine.Action) -> Void

    init(
        preset: DictationShortcutPreset = .rightOption,
        onAction: @escaping @MainActor (DictationHotKeyMachine.Action) -> Void
    ) {
        self.preset = preset
        self.machine = DictationHotKeyMachine(isModifierOnly: preset.isModifierOnly)
        self.onAction = onAction
    }

    var isTapActive: Bool {
        eventTap != nil
    }

    var isSecureInputActive: Bool {
        secureInputActive
    }

    func updatePreset(_ newPreset: DictationShortcutPreset) {
        guard preset != newPreset else { return }
        preset = newPreset
        machine = DictationHotKeyMachine(isModifierOnly: newPreset.isModifierOnly)
        modifierIsDown = false
        keyedIsDown = false
        tickTask?.cancel()
        tickTask = nil
        unregisterCarbonShadows()
        syncCarbonShadows()
    }

    func resetSessionState() {
        machine.reset()
        modifierIsDown = false
        keyedIsDown = false
        tickTask?.cancel()
        tickTask = nil
        syncCarbonEscapeShadow()
    }

    func start() -> Bool {
        stop()
        let mask: CGEventMask = (1 << CGEventType.flagsChanged.rawValue)
            | (1 << CGEventType.keyDown.rawValue)
            | (1 << CGEventType.keyUp.rawValue)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: mask,
            callback: { _, type, event, userInfo -> Unmanaged<CGEvent>? in
                guard let userInfo else { return Unmanaged.passUnretained(event) }
                let controller = Unmanaged<MacGlobalHotKeyController>.fromOpaque(userInfo).takeUnretainedValue()
                controller.handleTapCallback(type: type, event: event)
                return Unmanaged.passUnretained(event)
            },
            userInfo: refcon
        ) else {
            return false
        }
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        eventTap = tap
        runLoopSource = source
        startSecureInputMonitor()
        return true
    }

    func stop() {
        tickTask?.cancel()
        tickTask = nil
        secureInputTask?.cancel()
        secureInputTask = nil
        unregisterCarbonShadows()
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
            eventTap = nil
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            runLoopSource = nil
        }
        modifierIsDown = false
        keyedIsDown = false
        machine.reset()
    }

    private nonisolated func handleTapCallback(type: CGEventType, event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            Task { @MainActor [weak self] in
                if let tap = self?.eventTap {
                    CGEvent.tapEnable(tap: tap, enable: true)
                }
            }
            return
        }
        let keyCode = Int(event.getIntegerValueField(.keyboardEventKeycode))
        let flags = event.flags
        let isAutoRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        Task { @MainActor [weak self] in
            self?.processCGEvent(type: type, keyCode: keyCode, flags: flags, isAutoRepeat: isAutoRepeat)
        }
    }

    private func processCGEvent(type: CGEventType, keyCode: Int, flags: CGEventFlags, isAutoRepeat: Bool) {
        let now = Date()
        if type == .keyDown && !isAutoRepeat && keyCode == kVK_Escape {
            if machine.isActive {
                dispatchMachineEvent(.escapePressed)
                return
            }
        }

        switch preset {
        case .rightOption:
            guard type == .flagsChanged || type == .keyDown else { return }
            if type == .keyDown {
                if machine.isActive && !isAutoRepeat {
                    dispatchMachineEvent(.otherKeyPressed)
                }
                return
            }
            guard keyCode == kVK_RightOption else { return }
            let optionDown = flags.contains(.maskAlternate)
                && !flags.contains(.maskCommand)
                && !flags.contains(.maskControl)
            if optionDown && !modifierIsDown {
                modifierIsDown = true
                dispatchMachineEvent(.keyDown(now))
            } else if !optionDown && modifierIsDown {
                modifierIsDown = false
                dispatchMachineEvent(.keyUp(now))
            }

        case .rightCommand:
            guard type == .flagsChanged || type == .keyDown else { return }
            if type == .keyDown {
                if machine.isActive && !isAutoRepeat {
                    dispatchMachineEvent(.otherKeyPressed)
                }
                return
            }
            guard keyCode == kVK_RightCommand else { return }
            let cmdDown = flags.contains(.maskCommand)
                && !flags.contains(.maskAlternate)
                && !flags.contains(.maskControl)
            if cmdDown && !modifierIsDown {
                modifierIsDown = true
                dispatchMachineEvent(.keyDown(now))
            } else if !cmdDown && modifierIsDown {
                modifierIsDown = false
                dispatchMachineEvent(.keyUp(now))
            }

        case .optionSpace, .controlSpace:
            guard type == .keyDown || type == .keyUp else { return }
            guard !isAutoRepeat, keyCode == kVK_Space else { return }
            let requiredFlag: CGEventFlags = preset == .optionSpace ? .maskAlternate : .maskControl
            let forbiddenFlags: CGEventFlags = preset == .optionSpace
                ? [.maskCommand, .maskControl]
                : [.maskCommand, .maskAlternate]
            if type == .keyDown {
                let matches = flags.contains(requiredFlag) && flags.isDisjoint(with: forbiddenFlags)
                guard matches, !keyedIsDown else { return }
                keyedIsDown = true
                dispatchMachineEvent(.keyDown(now))
            } else if type == .keyUp && keyedIsDown {
                keyedIsDown = false
                dispatchMachineEvent(.keyUp(now))
            }
        }
    }

    private func dispatchMachineEvent(_ event: DictationHotKeyMachine.Event) {
        let action = machine.handle(event)
        if case .awaitingDoubleTapOrCommit(let releasedAt) = machine.state {
            scheduleDoubleTapTick(from: releasedAt)
        } else {
            tickTask?.cancel()
            tickTask = nil
        }
        syncCarbonEscapeShadow()
        if action != .none {
            onAction(action)
        }
    }

    private func scheduleDoubleTapTick(from releasedAt: Date) {
        tickTask?.cancel()
        let window = machine.doubleTapWindowSeconds
        tickTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(Int(window * 1_000) + 15))
            guard !Task.isCancelled, let self else { return }
            self.dispatchMachineEvent(.tick(Date()))
        }
    }

    private func startSecureInputMonitor() {
        secureInputTask?.cancel()
        secureInputTask = Task { @MainActor [weak self] in
            var consecutiveEnabled = 0
            while !Task.isCancelled {
                guard let self else { return }
                let nowEnabled = IsSecureEventInputEnabled()
                if nowEnabled {
                    consecutiveEnabled += 1
                    if !self.secureInputActive && consecutiveEnabled >= 2 {
                        self.secureInputActive = true
                        self.syncCarbonShadows()
                    }
                } else {
                    consecutiveEnabled = 0
                    if self.secureInputActive {
                        self.secureInputActive = false
                        self.unregisterCarbonShadows()
                    }
                }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private func syncCarbonShadows() {
        guard secureInputActive, !preset.isModifierOnly else {
            if shadowShortcutRegistered {
                MacCarbonHotKeyRegistry.shared.unregister(
                    signature: Self.dictationCarbonSignature,
                    id: Self.shortcutCarbonID
                )
                shadowShortcutRegistered = false
            }
            syncCarbonEscapeShadow()
            return
        }
        if !shadowShortcutRegistered {
            let mods: UInt32 = preset == .optionSpace ? UInt32(optionKey) : UInt32(controlKey)
            MacCarbonHotKeyRegistry.shared.register(
                signature: Self.dictationCarbonSignature,
                id: Self.shortcutCarbonID,
                keyCode: UInt32(kVK_Space),
                modifiers: mods
            ) { [weak self] in
                guard let self else { return }
                self.dispatchMachineEvent(.keyDown(Date()))
                self.dispatchMachineEvent(.keyUp(Date()))
            }
            shadowShortcutRegistered = true
        }
        syncCarbonEscapeShadow()
    }

    private func syncCarbonEscapeShadow() {
        let shouldRegister = secureInputActive && machine.isActive
        if shouldRegister && !shadowEscapeRegistered {
            MacCarbonHotKeyRegistry.shared.register(
                signature: Self.dictationCarbonSignature,
                id: Self.escapeCarbonID,
                keyCode: UInt32(kVK_Escape),
                modifiers: 0
            ) { [weak self] in
                self?.dispatchMachineEvent(.escapePressed)
            }
            shadowEscapeRegistered = true
        } else if !shouldRegister && shadowEscapeRegistered {
            MacCarbonHotKeyRegistry.shared.unregister(
                signature: Self.dictationCarbonSignature,
                id: Self.escapeCarbonID
            )
            shadowEscapeRegistered = false
        }
    }

    private func unregisterCarbonShadows() {
        if shadowShortcutRegistered {
            MacCarbonHotKeyRegistry.shared.unregister(
                signature: Self.dictationCarbonSignature,
                id: Self.shortcutCarbonID
            )
            shadowShortcutRegistered = false
        }
        if shadowEscapeRegistered {
            MacCarbonHotKeyRegistry.shared.unregister(
                signature: Self.dictationCarbonSignature,
                id: Self.escapeCarbonID
            )
            shadowEscapeRegistered = false
        }
    }
}
#endif
#endif
