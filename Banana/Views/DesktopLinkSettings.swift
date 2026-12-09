#if BANANA_AI && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
import SwiftUI
#if os(macOS)
import AppKit
import ServiceManagement
#else
import Accessibility
import PhotosUI
import Vision
#endif

struct DesktopLinkSettings: View {
    @ObservedObject private var link = DesktopAssistantLink.shared
    @State private var error: String?
    #if os(iOS)
    @State private var code = ""
    @State private var address = ""
    @State private var waiting = false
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
            LocalModelSettingsSection()
            Section("Share this Mac’s model") {
                if let code = link.pairingCode {
                    LabeledContent("Status", value: link.status)
                    if let pairing = DesktopPeerLink.Pairing(code: code) {
                        DisclosureGroup("Pairing QR code", isExpanded: $showingQRCode) {
                            if let qrImage {
                                if let detectedAddress { LabeledContent("Tailscale address", value: detectedAddress) }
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
                        .task(id: showingQRCode ? pairing.code : nil) {
                            qrImage = nil
                            detectedAddress = nil
                            guard showingQRCode else { return }
                            let address = await DesktopTailscaleAddress.detect()
                            guard !Task.isCancelled else { return }
                            detectedAddress = address
                            qrImage = DesktopPairingQRCode.image(for: DesktopPeerLink.PairingQR(pairing: pairing, tailscaleAddress: address).payload)
                        }
                    }
                    Button(copied ? "Copied" : "Copy pairing code") {
                        NSPasteboard.general.clearContents()
                        copied = NSPasteboard.general.setString(code, forType: .string)
                    }
                    if !link.hosting {
                        Button("Try again") { link.startHosting() }
                    }
                    Button("Turn off and revoke pairing", role: .destructive) {
                        update {
                            try link.forget()
                            qrImage = nil
                            showingQRCode = false
                            copied = false
                        }
                    }
                } else {
                    Button("Enable desktop link") {
                        update {
                            try link.enableHosting()
                            showingQRCode = true
                        }
                    }
                }
            }
            if link.isPaired {
                Section("Availability") {
                    Toggle("Start Banana at login", isOn: Binding(
                        get: { launchAtLogin },
                        set: { enabled in
                            error = nil
                            do {
                                if enabled {
                                    try SMAppService.mainApp.register()
                                } else {
                                    try SMAppService.mainApp.unregister()
                                }
                                launchAtLogin = (SMAppService.mainApp.status == .enabled)
                            } catch {
                                launchAtLogin = (SMAppService.mainApp.status == .enabled)
                                self.error = error.localizedDescription
                            }
                        }))
                }
                Section("Away from home") {
                    Toggle("Use Banana Cloud relay", isOn: Binding(
                        get: { link.cloudEnabled }, set: { link.setCloudRelayEnabled($0) }))
                    if link.cloudEnabled {
                        LabeledContent("Cloud relay", value: link.cloudConnected ? "Connected" : "Waiting for connection")
                    }
                }
            }
            #else
            Section("Mac model") {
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
                    do {
                        guard let data = try await qrPhoto.loadTransferable(type: Data.self) else { throw DesktopPeerLink.Failure.invalidMessage }
                        let payload = try await Task.detached(priority: .utility) {
                            let request = VNDetectBarcodesRequest()
                            request.symbologies = [.qr]
                            try VNImageRequestHandler(data: data).perform([request])
                            return request.results?.compactMap(\.payloadStringValue).first { DesktopPeerLink.PairingQR(payload: $0) != nil }
                        }.value
                        guard let payload, let pair = DesktopPeerLink.PairingQR(payload: payload) else {
                            error = "No Banana Mac pairing code found in this photo."
                            return
                        }
                        pairMac(pair)
                    } catch { self.error = error.localizedDescription }
                }
                if link.isPaired {
                    Button("Check connection") { run { try await link.checkConnection() } }
                        .disabled(waiting)
                    #if !BANANA_PUBLIC
                    Toggle("Allow email with Mac model", isOn: Binding(
                        get: { link.allowPeerMail },
                        set: { enabled in link.setPeerMailAllowed(enabled) }))
                        .disabled(waiting)
                    #endif
                    Button("Forget Mac", role: .destructive) {
                        update {
                            try link.forget()
                            address = link.tailscaleAddress
                        }
                    }
                    .disabled(waiting)
                } else {
                    SecureField("Pairing code", text: $code)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .disabled(waiting)
                    Button("Connect to Mac") {
                        connect(code)
                    }
                    .disabled(code.isEmpty || waiting || requestingCamera)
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
                        Label(connectionMessage(checkResult), systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    }
                }
            }
            Section("Away from home") {
                TextField("Mac’s Tailscale IPv4 address", text: $address)
                    .keyboardType(.decimalPad)
                    .autocorrectionDisabled()
                    .disabled(waiting)
                if link.isPaired && address != link.tailscaleAddress {
                    Button("Save address") {
                        update {
                            try link.setTailscaleAddress(address)
                            address = link.tailscaleAddress
                        }
                    }
                    .disabled(waiting)
                }
                if !link.tailscaleAddress.isEmpty {
                    Toggle("Use Tailscale", isOn: Binding(
                        get: { link.allowTailscale },
                        set: { enabled in update { link.setTailscaleAllowed(enabled) } }))
                        .disabled(waiting)
                }
            }
            #endif
            if let error { Text(error).foregroundStyle(.secondary) }
        }
        .settingsFormStyle()
        .navigationTitle("Desktop Link")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            address = link.tailscaleAddress
            if let route = link.lastConnectedRoute, link.isPaired {
                checkResult = .init(route: route, model: link.lastConnectedModel, modelIssue: link.lastModelError)
            }
        }
        .sheet(isPresented: $showingScanner) { scanner }
        #else
        .onAppear { launchAtLogin = (SMAppService.mainApp.status == .enabled) }
        #endif
    }

    private func update(_ operation: () throws -> Void) {
        error = nil
        #if os(iOS)
        checkResult = nil
        #endif
        do { try operation() }
        catch { self.error = error.localizedDescription }
    }

    #if os(iOS)
    private func pairMac(_ pairing: DesktopPeerLink.PairingQR) {
        run {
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
                onError: { message in showingScanner = false; error = message },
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
        error = nil
        Task {
            defer { requestingCamera = false }
            if await requestBarcodeCameraAccess() {
                showingScanner = true
            } else {
                error = "Allow camera access in Settings to scan, or enter the pairing code."
            }
        }
    }

    private func connect(_ pairingCode: String) {
        run {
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

    private func run(_ operation: @escaping @MainActor () async throws -> DesktopAssistantLink.ConnectionCheckResult) {
        guard !waiting else { return }
        waiting = true
        error = nil
        checkResult = nil
        Task {
            defer { waiting = false }
            do {
                let result = try await operation()
                checkResult = result
                let announcement = result.modelIssue.map { "\(connectionMessage(result)). \($0)" } ?? connectionMessage(result)
                AccessibilityNotification.Announcement(announcement).post()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
    #endif
}
#endif
