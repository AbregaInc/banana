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
    @State private var showingQRCode = false
    @State private var qrImage: CGImage?
    @State private var detectedAddress: String?
    @State private var launchAtLogin = (SMAppService.mainApp.status == .enabled)
    #endif

    var body: some View {
        Form {
            #if os(macOS)
            LocalModelSettingsSection().id("desktop.model")
            Section("This Mac") {
                Toggle("Share this Mac", isOn: Binding(
                    get: { link.hostingEnabled },
                    set: { link.setHostingEnabled($0) }
                ))
                if link.hostingEnabled {
                    LabeledContent("Status", value: link.status.isEmpty ? "Starting…" : link.status)
                    Toggle("Use Banana Cloud relay", isOn: Binding(
                        get: { link.cloudEnabled },
                        set: { link.setCloudRelayEnabled($0) }
                    ))
                    if link.cloudEnabled {
                        LabeledContent("Cloud relay", value: link.cloudConnected ? "Connected" : "Waiting for connection")
                    }
                    Toggle("Start Banana at login", isOn: Binding(
                        get: { launchAtLogin },
                        set: { setLaunchAtLogin($0) }
                    ))
                }
                if let sectionError = errors[.thisMac] {
                    inlineErrorBanner(sectionError)
                }
            }
            if link.hostingEnabled {
                Section("Connected devices") {
                    if link.connectedDevices.isEmpty {
                        Text("No other devices linked yet.")
                            .foregroundStyle(.secondary)
                    } else {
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
                Section("Manual pairing") {
                    DisclosureGroup("Pairing QR code", isExpanded: $showingQRCode) {
                        if let qrImage {
                            if let detectedAddress {
                                LabeledContent("Tailscale address", value: detectedAddress)
                            }
                            Image(decorative: qrImage, scale: 1)
                                .interpolation(.none)
                                .resizable()
                                .frame(width: 164, height: 164)
                                .padding(20)
                                .background(.white)
                                .frame(maxWidth: .infinity)
                                .accessibilityLabel("Desktop link QR code")
                        } else {
                            ProgressView("Preparing QR code…")
                        }
                    }
                    .task(id: showingQRCode ? link.manualPairingCode : nil) {
                        qrImage = nil
                        detectedAddress = nil
                        guard showingQRCode else { return }
                        let address = await DesktopTailscaleAddress.detect()
                        guard !Task.isCancelled else { return }
                        detectedAddress = address
                        qrImage = DesktopPairingQRCode.image(for: link.qrPayload)
                    }
                    Button(copied ? "Copied" : "Copy pairing code") {
                        NSPasteboard.general.clearContents()
                        copied = NSPasteboard.general.setString(link.manualPairingCode, forType: .string)
                    }
                }
            }
            #else
            Section("Connected Mac") {
                if let host = link.targetHost {
                    LabeledContent(host.name, value: hostStatusValue)
                    Button("Check connection") {
                        run(in: .connectedMac, recovery: .retryConnectionCheck) {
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
                    Button("Disconnect", role: .destructive) {
                        link.disconnectFromMac()
                        checkResult = nil
                        errors.clear(.connectedMac)
                    }
                    .disabled(waiting)
                } else if let disconnectedName = link.disconnectedByHostName {
                    LabeledContent(disconnectedName, value: "Disconnected on Mac")
                } else if !link.availableHosts.isEmpty {
                    ForEach(link.availableHosts) { host in
                        Button("Connect to \(host.name)") {
                            link.connectToHost(id: host.id)
                            checkResult = nil
                            errors.clear(.connectedMac)
                        }
                    }
                } else {
                    Text("Sign in to Banana on your Mac to link automatically.")
                        .foregroundStyle(.secondary)
                }
                if waiting {
                    ProgressView(link.isPaired ? "Checking connection…" : "Connecting…")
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
                    } else {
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
            }
            Section("Away from home") {
                TextField("Mac’s Tailscale IPv4 address", text: $address)
                    .keyboardType(.numbersAndPunctuation)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .disabled(waiting)
                    .onChange(of: address) { _, _ in
                        errors.clear(.awayFromHome)
                    }
                if link.isPaired && address != link.tailscaleAddress {
                    Button("Save address") {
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
            Section("Manual pairing") {
                DisclosureGroup("Pair with QR code", isExpanded: $showingManualPairing) {
                    if BarcodeScannerView.isSupported {
                        Button("Scan Mac QR code", systemImage: "qrcode.viewfinder") { openScanner() }
                            .disabled(waiting || requestingCamera)
                    }
                    PhotosPicker(selection: $qrPhoto, matching: .images) {
                        Label("Choose Mac QR screenshot", systemImage: "photo")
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
                if let sectionError = errors[.manualPairing] {
                    inlineErrorBanner(sectionError)
                }
            }
            #endif
        }
        .settingsFormStyle()
        .navigationTitle("Desktop Link")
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
            Button("Try again") {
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
                run(in: .connectedMac, recovery: .retryConnectionCheck) {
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
                Button("Try again") {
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
        HStack(spacing: 10) {
            Image(systemName: deviceIcon(device.platform))
                .foregroundStyle(device.isDisconnected ? .secondary : .primary)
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
        _ operation: @escaping @MainActor () async throws -> DesktopAssistantLink.ConnectionCheckResult
    ) {
        guard !waiting else { return }
        waiting = true
        errors.clear(section)
        checkResult = nil
        Task {
            defer { waiting = false }
            do {
                let result = try await operation()
                checkResult = result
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
