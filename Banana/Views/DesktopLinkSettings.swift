#if BANANA_AI && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
import Accessibility
import SwiftUI
#if os(macOS)
import AppKit
import ServiceManagement
#else
import PhotosUI
import UIKit
import Vision
#endif

struct DesktopLinkSettings: View {
    @ObservedObject private var link = DesktopAssistantLink.shared
    @State private var errors = DesktopLinkErrorState()
    #if os(iOS)
    @Environment(\.openURL) private var openURL
    @State private var code = ""
    @State private var address = ""
    @State private var waiting = false
    @State private var showingManualPairing = false
    @State private var showingAdvanced = false
    @State private var showingCheckConfirmation = false
    #if DEBUG
    @State private var checkResult: DesktopAssistantLink.ConnectionCheckResult? =
        ProcessInfo.processInfo.arguments.contains("--settings-desktop-link")
        ? .init(route: .local, model: nil, modelIssue: nil)
        : nil
    #else
    @State private var checkResult: DesktopAssistantLink.ConnectionCheckResult?
    #endif
    @State private var qrPhoto: PhotosPickerItem?
    @State private var showingScanner = false
    @State private var requestingCamera = false
    #else
    @State private var copied = false
    @State private var showingManualPairing = false
    @State private var qrImage: CGImage?
    @State private var detectedAddress: String?
    @State private var launchAtLogin = (SMAppService.mainApp.status == .enabled)
    #endif

    var body: some View {
        Form {
            #if os(macOS)
            Section("This Mac") {
                Toggle("Share this Mac", isOn: Binding(
                    get: { link.hostingEnabled },
                    set: { link.setHostingEnabled($0) }
                ))
                if link.hostingEnabled {
                    LabeledContent("Status") {
                        HStack(spacing: DS.Space.xs + 2) {
                            if macStatusConnecting {
                                ProgressView().controlSize(.mini)
                            } else {
                                StatusDot(status: macStatusDot)
                            }
                            Text(macStatusText)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Toggle("Allow remote access", isOn: Binding(
                        get: { link.cloudEnabled },
                        set: { link.setCloudRelayEnabled($0) }
                    ))
                    LabeledContent("Manual pairing") {
                        Button("Show QR Code…") {
                            showingManualPairing = true
                        }
                    }
                }
                if let sectionError = errors[.thisMac] {
                    inlineErrorBanner(sectionError)
                }
            }
            .sheet(isPresented: $showingManualPairing) {
                macManualPairingSheet
            }
            if link.hostingEnabled {
                if !link.connectedDevices.isEmpty {
                    Section("Linked Devices") {
                        ForEach(link.connectedDevices) { device in
                            macDeviceRow(device)
                        }
                    }
                }
                if !link.disconnectedDevices.isEmpty {
                    Section("Disconnected") {
                        ForEach(link.disconnectedDevices) { device in
                            macDeviceRow(device)
                        }
                    }
                }
            }
            #else
            Section("Connected Mac") {
                if let host = link.targetHost {
                    LabeledContent(host.name, value: hostStatusValue)
                    Button("Check Connection") {
                        run(in: .connectedMac, recovery: .retryConnectionCheck, confirmOnSuccess: true) {
                            try await link.checkConnection()
                        }
                    }
                    .disabled(waiting)
                    #if !BANANA_PUBLIC
                    Toggle("Allow email with Mac model", isOn: Binding(
                        get: { link.allowPeerMail },
                        set: { enabled in link.setPeerMailAllowed(enabled) }
                    ))
                    .disabled(waiting)
                    #endif
                    if waiting {
                        ProgressView("Checking connection…")
                    } else if let checkResult {
                        if let issue = checkResult.modelIssue {
                            HStack(alignment: .top, spacing: 8) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(.orange)
                                    .accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(connectionMessage(checkResult))
                                        .foregroundStyle(.primary)
                                    Text(issue)
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        } else if showingCheckConfirmation {
                            Label {
                                Text(connectionMessage(checkResult)).foregroundStyle(.primary)
                            } icon: {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(DS.Palette.success)
                            }
                        }
                    }
                    if let sectionError = errors[.connectedMac] {
                        inlineErrorBanner(sectionError)
                    }
                    Button("Disconnect", role: .destructive) {
                        link.disconnectFromMac()
                        checkResult = nil
                        showingCheckConfirmation = false
                        errors.clear(.connectedMac)
                    }
                    .disabled(waiting)
                } else {
                    if let disconnectedName = link.disconnectedByHostName {
                        LabeledContent(disconnectedName, value: "Disconnected on Mac")
                    } else if !link.availableHosts.isEmpty {
                        ForEach(link.availableHosts) { host in
                            Button("Connect to \(host.name)") {
                                link.connectToHost(id: host.id)
                                checkResult = nil
                                showingCheckConfirmation = false
                                errors.clear(.connectedMac)
                            }
                        }
                    } else {
                        Text("Sign in to Banana on your Mac to link automatically.")
                            .foregroundStyle(.secondary)
                    }
                    if waiting {
                        ProgressView("Connecting…")
                    }
                    if let sectionError = errors[.connectedMac] {
                        inlineErrorBanner(sectionError)
                    }
                }
            }
            if link.targetHost != nil {
                Section {
                    DisclosureGroup("Advanced", isExpanded: $showingAdvanced) {
                        awayFromHomeControls
                        manualPairingDisclosure
                        if let sectionError = errors[.manualPairing] {
                            inlineErrorBanner(sectionError)
                        }
                    }
                }
            } else {
                Section("Manual Pairing") {
                    manualPairingDisclosure
                    if let sectionError = errors[.manualPairing] {
                        inlineErrorBanner(sectionError)
                    }
                }
                Section {
                    DisclosureGroup("Away from Home", isExpanded: $showingAdvanced) {
                        awayFromHomeControls
                    }
                }
            }
            #endif
        }
        .settingsFormStyle()
        .navigationTitle(SettingsPage.desktopLink.title)
        .onAppear {
            link.start()
            #if os(iOS)
            address = link.tailscaleAddress
            if let route = link.lastConnectedRoute, link.isPaired {
                checkResult = .init(route: route, model: link.lastConnectedModel, modelIssue: link.lastModelError)
            }
            #else
            launchAtLogin = (SMAppService.mainApp.status == .enabled)
            #endif
        }
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: link.tailscaleAddress) { _, newAddress in
            if address.isEmpty { address = newAddress }
        }
        .sheet(isPresented: $showingScanner) { scanner }
        #endif
    }

    #if os(iOS)
    @ViewBuilder
    private var awayFromHomeControls: some View {
        TextField("Mac’s Tailscale IPv4 address", text: $address)
            .keyboardType(.numbersAndPunctuation)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .disabled(waiting)
            .onChange(of: address) { _, _ in
                errors.clear(.awayFromHome)
            }
        if link.isPaired && address != link.tailscaleAddress {
            Button("Save Address") {
                saveTailscaleAddress()
            }
            .disabled(waiting)
        }
        if !link.tailscaleAddress.isEmpty {
            Toggle("Use Tailscale", isOn: Binding(
                get: { link.allowTailscale },
                set: { enabled in
                    update(in: .awayFromHome) {
                        link.setTailscaleAllowed(enabled)
                    }
                }
            ))
            .disabled(waiting)
        }
        if let sectionError = errors[.awayFromHome] {
            inlineErrorBanner(sectionError)
        }
    }

    @ViewBuilder
    private var manualPairingDisclosure: some View {
        DisclosureGroup("Pair with QR code", isExpanded: $showingManualPairing) {
            if BarcodeScannerView.isSupported {
                Button("Scan Mac QR Code", systemImage: "qrcode.viewfinder") { openScanner() }
                    .disabled(waiting || requestingCamera)
            }
            PhotosPicker(selection: $qrPhoto, matching: .images) {
                Label("Choose Mac QR Screenshot", systemImage: "photo")
            }
            .disabled(waiting)
            .task(id: qrPhoto) {
                guard let qrPhoto else { return }
                defer { self.qrPhoto = nil }
                errors.clear(.manualPairing)
                do {
                    guard let data = try await qrPhoto.loadTransferable(type: Data.self) else { throw DesktopPeerLink.Failure.invalidMessage }
                    let payload = try await Task.detached(priority: .utility) {
                        let request = VNDetectBarcodesRequest()
                        request.symbologies = [.qr]
                        try VNImageRequestHandler(data: data).perform([request])
                        return request.results?.compactMap(\.payloadStringValue).first { DesktopPeerLink.PairingQR(payload: $0) != nil }
                    }.value
                    guard let payload, let pair = DesktopPeerLink.PairingQR(payload: payload) else {
                        reportError("No Banana Mac pairing code found in this photo.", in: .manualPairing)
                        return
                    }
                    pairMac(pair)
                } catch {
                    reportError(error.localizedDescription, in: .manualPairing)
                }
            }
            SecureField("Pairing code", text: $code)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .disabled(waiting)
            Button("Connect to Mac") {
                connect(code)
            }
            .disabled(code.isEmpty || waiting || requestingCamera)
        }
    }
    #endif

    @ViewBuilder
    private func inlineErrorBanner(_ sectionError: DesktopLinkSectionError) -> some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            HStack(alignment: .top, spacing: DS.Space.s) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(DS.Palette.danger)
                    .accessibilityHidden(true)
                Text(sectionError.message)
                    .font(.footnote)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: DS.Space.s) {
                recoveryButton(for: sectionError)
                Button("Dismiss", role: .cancel) {
                    errors.clear(sectionError.section)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityIdentifier("desktopLink.error.dismiss.\(sectionError.section.rawValue)")
            }
        }
        .padding(.vertical, DS.Space.xs)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("desktopLink.error.\(sectionError.section.rawValue)")
    }

    @ViewBuilder
    private func recoveryButton(for sectionError: DesktopLinkSectionError) -> some View {
        #if os(macOS)
        switch sectionError.recovery {
        case .retryLaunchAtLogin(let enabled):
            Button("Try Again") {
                setLaunchAtLogin(enabled)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        default:
            EmptyView()
        }
        #else
        switch sectionError.recovery {
        case .retryConnectionCheck:
            Button("Retry") {
                run(in: .connectedMac, recovery: .retryConnectionCheck, confirmOnSuccess: true) {
                    try await link.checkConnection()
                }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .disabled(waiting)
        case .retryTailscaleSave:
            Button("Retry") {
                saveTailscaleAddress()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .disabled(waiting)
        case .retryManualPairing:
            if !code.isEmpty {
                Button("Retry") {
                    connect(code)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(waiting || requestingCamera)
            }
        case .retryScanner:
            if BarcodeScannerView.isSupported {
                Button("Try Again") {
                    openScanner()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(waiting || requestingCamera)
            }
        case .openSettings:
            Button("Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    openURL(url)
                }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        case .retryLaunchAtLogin, .dismissOnly:
            EmptyView()
        }
        #endif
    }

    private func reportError(
        _ message: String,
        in section: DesktopLinkErrorSection,
        recovery: DesktopLinkErrorRecovery = .dismissOnly
    ) {
        errors.set(message, in: section, recovery: recovery)
        AccessibilityNotification.Announcement(message).post()
    }

    #if os(macOS)
    private var macStatusConnecting: Bool {
        !link.status.isEmpty && link.cloudEnabled && !link.cloudConnected
    }

    private var macStatusDot: ConnectionStatus {
        link.status.isEmpty ? .off : .ok
    }

    private var macStatusText: String {
        if link.status.isEmpty { return "Starting…" }
        if link.cloudEnabled {
            return link.cloudConnected ? "Online" : "Connecting remote access…"
        }
        return "Local network only"
    }

    private var macManualPairingSheet: some View {
        VStack(spacing: DS.Space.m) {
            Text("Manual Pairing")
                .font(.headline)
            if let qrImage {
                Image(qrImage, scale: 1, label: Text("Desktop link QR code"))
                    .interpolation(.none)
                    .resizable()
                    .frame(width: 176, height: 176)
                    .padding(16)
                    .background(.white, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                    )
            } else {
                ProgressView("Preparing QR code…")
                    .frame(width: 208, height: 208)
            }
            if let detectedAddress {
                Text(detectedAddress)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            HStack(spacing: DS.Space.s) {
                Button(copied ? "Copied" : "Copy Pairing Code") {
                    NSPasteboard.general.clearContents()
                    if NSPasteboard.general.setString(link.manualPairingCode, forType: .string) {
                        copied = true
                        Task {
                            try? await Task.sleep(for: .seconds(2))
                            copied = false
                        }
                    }
                }
                .buttonStyle(.bordered)
                Button("Done") {
                    showingManualPairing = false
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 320)
        .task(id: link.manualPairingCode) {
            qrImage = nil
            detectedAddress = nil
            let address = await DesktopTailscaleAddress.detect()
            guard !Task.isCancelled else { return }
            detectedAddress = address
            qrImage = DesktopPairingQRCode.image(for: link.qrPayload)
        }
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        errors.clear(.thisMac)
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            launchAtLogin = (SMAppService.mainApp.status == .enabled)
        } catch {
            launchAtLogin = (SMAppService.mainApp.status == .enabled)
            reportError(error.localizedDescription, in: .thisMac, recovery: .retryLaunchAtLogin(enabled: enabled))
        }
    }

    @ViewBuilder
    private func macDeviceRow(_ device: DesktopAssistantLink.LinkedDevice) -> some View {
        HStack(spacing: DS.Space.m) {
            Image(systemName: deviceIcon(device.platform))
                .font(.title3)
                .foregroundStyle(device.isDisconnected ? .secondary : .primary)
                .frame(width: DS.Row.iconTile, height: DS.Row.iconTile)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(device.name)
                Text(macDeviceSubtitle(device))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if device.isDisconnected {
                Button("Reconnect") {
                    link.reconnectDevice(id: device.id)
                }
                if device.source == .qr {
                    Button("Remove", role: .destructive) {
                        link.removeDisconnectedDevice(id: device.id)
                    }
                }
            } else {
                Button("Disconnect", role: .destructive) {
                    link.disconnectDevice(id: device.id)
                }
            }
        }
    }

    private func deviceIcon(_ platform: String) -> String {
        switch platform {
        case "ipad": "ipad"
        case "iphone": "iphone"
        case "macos": "laptopcomputer"
        default: "desktopcomputer"
        }
    }

    private func macDeviceSubtitle(_ device: DesktopAssistantLink.LinkedDevice) -> String {
        if device.isDisconnected {
            return "Disconnected"
        }
        let isActive = link.activeDeviceIDs.contains(device.id)
        if isActive {
            if let route = device.route {
                return "Connected · \(route.rawValue)"
            }
            return "Connected"
        }
        if let seen = device.lastSeenAt {
            let formatted = seen.formatted(.relative(presentation: .named))
            if let route = device.route {
                return "\(route.rawValue) · \(formatted)"
            }
            return formatted
        }
        return device.source == .account ? "Ready via Banana account" : "Paired"
    }
    #endif

    private func update(
        in section: DesktopLinkErrorSection,
        recovery: DesktopLinkErrorRecovery = .dismissOnly,
        _ operation: () throws -> Void
    ) {
        errors.clear(section)
        #if os(iOS)
        checkResult = nil
        #endif
        do { try operation() }
        catch { reportError(error.localizedDescription, in: section, recovery: recovery) }
    }

    #if os(iOS)
    private func saveTailscaleAddress() {
        switch TailscaleAddressValidation.validate(address) {
        case .valid(let normalized):
            update(in: .awayFromHome, recovery: .retryTailscaleSave) {
                try link.setTailscaleAddress(normalized)
                address = link.tailscaleAddress
            }
        case .invalid(let guidance):
            reportError(guidance, in: .awayFromHome, recovery: .dismissOnly)
        }
    }

    private var hostStatusValue: String {
        if let route = checkResult?.route ?? link.lastConnectedRoute {
            if let modelName = checkResult?.model?.name ?? link.lastConnectedModel?.name {
                return "\(route.rawValue) · \(modelName)"
            }
            return route.rawValue
        }
        return link.targetHost?.source == .account ? "Linked via account" : "Paired"
    }

    private func pairMac(_ pairing: DesktopPeerLink.PairingQR) {
        run(in: .manualPairing, recovery: .dismissOnly) {
            let route = try await link.pair(pairing)
            address = link.tailscaleAddress
            code = ""
            let probe = try? await link.checkConnection()
            return probe ?? .init(route: route, model: nil, modelIssue: nil)
        }
    }

    private var scanner: some View {
        NavigationStack {
            BarcodeScannerView(
                onScan: { payload in
                    guard let pairing = DesktopPeerLink.PairingQR(payload: payload) else { return }
                    showingScanner = false
                    pairMac(pairing)
                },
                onError: { message in
                    showingScanner = false
                    reportError(message, in: .manualPairing, recovery: .retryScanner)
                },
                symbologies: [.qr],
                accepts: { DesktopPeerLink.PairingQR(payload: $0) != nil },
                accessibilityID: "assistant.desktopLink.scanner",
                unavailableMessage: "The camera scanner is unavailable. You can still enter the pairing code.")
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle("Scan the code on your Mac")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { SheetClose { showingScanner = false } }
        }
    }

    private func openScanner() {
        requestingCamera = true
        errors.clear(.manualPairing)
        Task {
            defer { requestingCamera = false }
            if await requestBarcodeCameraAccess() {
                showingScanner = true
            } else {
                reportError(
                    "Allow camera access in Settings to scan, or enter the pairing code.",
                    in: .manualPairing,
                    recovery: .openSettings
                )
            }
        }
    }

    private func connect(_ pairingCode: String) {
        run(in: .manualPairing, recovery: .retryManualPairing) {
            let route = try await link.pair(with: pairingCode, tailscaleAddress: address)
            address = link.tailscaleAddress
            code = ""
            let probe = try? await link.checkConnection()
            return probe ?? .init(route: route, model: nil, modelIssue: nil)
        }
    }

    private func connectionMessage(_ result: DesktopAssistantLink.ConnectionCheckResult) -> String {
        let base: String = switch result.route {
        case .local: "Connected over the local network"
        case .tailscale: "Connected over Tailscale"
        case .cloud: "Connected over Banana Cloud"
        }
        guard let model = result.model else { return base }
        return "\(base) · \(model.name)"
    }

    private func run(
        in section: DesktopLinkErrorSection,
        recovery: DesktopLinkErrorRecovery,
        confirmOnSuccess: Bool = false,
        _ operation: @escaping @MainActor () async throws -> DesktopAssistantLink.ConnectionCheckResult
    ) {
        guard !waiting else { return }
        waiting = true
        errors.clear(section)
        checkResult = nil
        showingCheckConfirmation = false
        Task {
            defer { waiting = false }
            do {
                let result = try await operation()
                checkResult = result
                showingCheckConfirmation = confirmOnSuccess
                let announcement = result.modelIssue.map { "\(connectionMessage(result)). \($0)" } ?? connectionMessage(result)
                AccessibilityNotification.Announcement(announcement).post()
            } catch {
                reportError(error.localizedDescription, in: section, recovery: recovery)
            }
        }
    }
    #endif
}
#endif
