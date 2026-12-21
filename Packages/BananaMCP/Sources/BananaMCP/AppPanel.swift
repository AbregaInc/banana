import MCP
import SwiftUI
import WebKit

struct AppPanel: Identifiable, Sendable {
    let id = UUID()
    let document: String

    static func load(_ client: Client, uri: String, arguments: [String: Value], result: CallTool.Result) async throws -> Self {
        guard uri.hasPrefix("ui://") else { throw AutomationFailure.denied }
        let resource = try await client.readResource(uri: uri)
        guard resource.contents.count == 1, let item = resource.contents.first, item.uri == uri,
              item.mimeType == UIResource.mimeType else { throw AutomationFailure.invalidResponse }
        let data: Data
        switch item.body {
        case .text(let text): data = Data(text.utf8)
        case .blob(let bytes): data = bytes
        }
        return try Self(html: data, arguments: arguments, result: result)
    }

    init(html: Data, arguments: [String: Value], result: CallTool.Result) throws {
        guard !html.isEmpty, html.count <= 786432, String(data: html, encoding: .utf8) != nil else {
            throw AutomationFailure.invalidResponse
        }
        let encoder = JSONEncoder()
        let input = try encoder.encode(arguments).base64EncodedString()
        let response = try encoder.encode(result).base64EncodedString()
        document = """
        <!doctype html><html><head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; frame-src about:; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src data:; media-src data:; font-src data:; connect-src 'none'; form-action 'none'; base-uri 'none'; object-src 'none'">
        <style>html,body,iframe{width:100%;height:100%;margin:0;border:0;display:block;color-scheme:light dark}</style>
        </head><body>
        <iframe title="MCP app" sandbox="allow-scripts" referrerpolicy="no-referrer" allow="camera 'none'; microphone 'none'; geolocation 'none'; clipboard-read 'none'; clipboard-write 'none'"></iframe>
        <script>
        const decode = s => new TextDecoder().decode(Uint8Array.from(atob(s), c => c.charCodeAt(0)));
        const frame = document.querySelector("iframe");
        const args = JSON.parse(decode("\(input)"));
        const result = JSON.parse(decode("\(response)"));
        \(Self.channel)
        frame.srcdoc = decode("\(html.base64EncodedString())");
        </script></body></html>
        """
    }

    static let channel = """
    let state = 0;
    const send = packet => frame.contentWindow.postMessage({jsonrpc:"2.0", ...packet}, "*");
    window.addEventListener("message", event => {
      if (event.source !== frame.contentWindow || event.origin !== "null") return;
      const m = event.data;
      if (!m || m.jsonrpc !== "2.0" || typeof m.method !== "string") return;
      const id = m.id;
      if (m.method === "ui/initialize" && state === 0 && (typeof id === "string" || typeof id === "number")) {
        state = 1;
        send({id, result:{protocolVersion:"2026-01-26",hostInfo:{name:"Banana",version:"1"},
          hostCapabilities:{},hostContext:{displayMode:"inline",theme:matchMedia("(prefers-color-scheme: dark)").matches?"dark":"light"}}});
      } else if (m.method === "ui/notifications/initialized" && id === undefined && state === 1) {
        state = 2;
        send({method:"ui/notifications/tool-input",params:{arguments:args}});
        send({method:"ui/notifications/tool-result",params:result});
        window.webkit?.messageHandlers?.bananaReady?.postMessage("ready");
      } else if (typeof id === "string" || typeof id === "number") {
        send({id,error:{code:-32601,message:"Host method unavailable"}});
      }
    });
    """
}

@MainActor final class AppNavigation: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
    var ready: (() -> Void)?
    var initialized = false
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard !initialized, message.frameInfo.isMainFrame, message.name == "bananaReady",
              message.body as? String == "ready" else { return }
        initialized = true
        ready?()
    }

    var loading: Task<Void, Never>?
    let failed: () -> Void

    init(failed: @escaping () -> Void) { self.failed = failed }

    func make(_ panel: AppPanel) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.userContentController.add(self, name: "bananaReady")
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = self
        loading = Task { [weak self, weak view] in
            do {
                let rules = #"[{"trigger":{"url-filter":"^[a-zA-Z][a-zA-Z0-9+.-]*://"},"action":{"type":"block"}}]"#
                let list = try await WKContentRuleListStore.default().compileContentRuleList(
                    forIdentifier: "BananaMCPOffline", encodedContentRuleList: rules)
                guard let view, !Task.isCancelled else { return }
                guard let list else { throw AutomationFailure.denied }
                view.configuration.userContentController.add(list)
                view.loadHTMLString(panel.document, baseURL: nil)
                try await Task.sleep(for: .seconds(10))
                if self?.initialized == false { self?.failed() }
            } catch { if !Task.isCancelled { self?.failed() } }
        }
        return view
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard action.targetFrame != nil, let url = action.request.url?.absoluteString,
              ["about:blank", "about:srcdoc"].contains(url) else { return .cancel }
        return .allow
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { failed() }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { failed() }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { failed() }
}

#if os(macOS)
typealias PlatformAppView = NSViewRepresentable
#else
typealias PlatformAppView = UIViewRepresentable
#endif

struct EmbeddedApp: PlatformAppView {
    let panel: AppPanel
    let ready: () -> Void
    let failed: () -> Void
    func makeCoordinator() -> AppNavigation {
        let coordinator = AppNavigation(failed: failed)
        coordinator.ready = ready
        return coordinator
    }

    #if os(macOS)
    func makeNSView(context: Context) -> WKWebView { context.coordinator.make(panel) }
    func updateNSView(_ view: WKWebView, context: Context) {}
    static func dismantleNSView(_ view: WKWebView, coordinator: AppNavigation) { coordinator.loading?.cancel(); view.stopLoading() }
    #else
    func makeUIView(context: Context) -> WKWebView { context.coordinator.make(panel) }
    func updateUIView(_ view: WKWebView, context: Context) {}
    static func dismantleUIView(_ view: WKWebView, coordinator: AppNavigation) { coordinator.loading?.cancel(); view.stopLoading() }
    #endif
}
