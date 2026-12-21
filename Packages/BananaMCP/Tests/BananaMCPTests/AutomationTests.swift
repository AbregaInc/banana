import Foundation
import JavaScriptCore
import MCP
import Testing
@testable import BananaMCP

@Test func scopedAutonomy() async throws {
    let tool = MCP.Tool(name: "lookup", annotations: [.readOnly])
    let run = RunAllowance(tool)
    #expect(!MCP.Tool(name: "write").allowsAutomation)
    var hidden = tool
    hidden.ui = UIToolMetadata(visibility: [.app])
    #expect(!hidden.allowsAutomation)
    await #expect(throws: AutomationFailure.self) { try await run.approve(hidden, [:]) }
    for _ in 0..<4 {
        let allowed = try await run.approve(tool, ["query": "plans"])
        #expect(allowed)
    }
    await #expect(throws: AutomationFailure.self) { try await run.approve(tool, [:]) }
}

@Test func eventPositionAndReplay() throws {
    var position = EventPosition(name: "inbox")
    let event = EventPoll.Occurrence(eventId: "1", name: "inbox", data: [:])
    let page = EventPoll.Result(events: [event], cursor: "next", truncated: false, hasMore: false, nextPollMs: 5000)
    #expect(try position.accept(page).count == 1)
    #expect(position.cursor == "next")
    #expect(try position.accept(page).isEmpty)
    #expect(throws: AutomationFailure.self) {
        try position.accept(.init(events: [], cursor: "next", truncated: false, hasMore: true, nextPollMs: 5000))
    }
}

@Test func appHandshake() throws {
    let markup = "</script><script>escape()</script>"
    let panel = try AppPanel(html: Data(markup.utf8), arguments: ["value": .string(markup)], result: .text(markup))
    #expect(!panel.document.contains(markup))
    #expect(panel.document.contains("connect-src 'none'"))
    #expect(!panel.document.contains("allow-same-origin"))
    let context = try #require(JSContext())
    context.evaluateScript("""
    const sent = [], args = {input:42}, result = {content:[]};
    const frame = {contentWindow:{postMessage: p => sent.push(p)}};
    let receive;
    const window = {addEventListener:(name, f) => receive = f};
    const matchMedia = () => ({matches:false});
    function post(method,id,source=frame.contentWindow) {
        receive({source,origin:"null",data:{jsonrpc:"2.0",method,id}});
    }
    \(AppPanel.channel)
    post("ui/initialize", 0, {});
    post("ui/notifications/initialized");
    post("ui/initialize", 1);
    post("ui/notifications/initialized");
    post("ui/notifications/initialized");
    post("tools/call", 2);
    """)
    #expect(context.exception == nil)
    #expect(context.evaluateScript("sent.length")?.toInt32() == 4)
    #expect(context.evaluateScript("sent[1].params.arguments.input")?.toInt32() == 42)
    #expect(context.evaluateScript("sent[2].method")?.toString() == "ui/notifications/tool-result")
    #expect(context.evaluateScript("sent[3].error.code")?.toInt32() == -32601)
}

#if os(macOS)
import WebKit

@Test @MainActor func isolatedWebKitApp() async throws {
    let sample = """
    <script>
    const send = (method, id) => parent.postMessage({jsonrpc:"2.0",method,id}, "*");
    addEventListener("message", e => {
      if (e.data.id === 1) send("ui/notifications/initialized");
      if (e.data.method === "ui/notifications/tool-result" && e.data.params.content[0].text === "sample") {
        send("tools/call", 2);
      }
      if (e.data.id === 2 && e.data.error.code === -32601) send("verified");
    });
    send("ui/initialize", 1);
    </script>
    """
    let panel = try AppPanel(html: Data(sample.utf8), arguments: [:], result: .text("sample"))
    let host = AppNavigation { Issue.record("WebKit failed to load the app.") }
    let web = host.make(panel)
    let observer = WKUserScript(source: """
    window.addEventListener("message", e => {
        if (e.data.method === "verified") document.title = "verified";
    });
    """, injectionTime: .atDocumentStart, forMainFrameOnly: true)
    web.configuration.userContentController.addUserScript(observer)
    for _ in 0..<200 where web.title != "verified" {
        try await Task.sleep(for: .milliseconds(50))
    }
    #expect(web.title == "verified")
    #expect(host.initialized)
    web.stopLoading()
}
#endif
