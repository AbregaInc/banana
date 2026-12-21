import MCP
import Testing
@testable import BananaMCP

@Test func toolNamesAndRisk() {
    let read = MCP.Tool(name: "find_openings", annotations: [.readOnly])
    #expect(read.displayTitle == "Find openings")
    #expect(read.readOnly)
    let unmarked = MCP.Tool(name: "edit-event", title: "Change meeting")
    #expect(unmarked.displayTitle == "Change meeting")
    #expect(!unmarked.readOnly)
    #expect(!unmarked.allowsAutomation)
    var conflicting = read
    conflicting.annotations.destructiveHint = true
    #expect(!conflicting.readOnly)
    #expect(!conflicting.allowsAutomation)
}

@Test func reviewPreservesArguments() {
    let values = ToolPresentation.summary(#"{"optional":null,"day":"Friday","count":4,"enabled":true}"#)
    #expect(values.map(\.0) == ["count","day","enabled","optional"])
    #expect(values.map(\.1) == ["4","Friday","true","null"])
    #expect(ToolPresentation.summary("{}").isEmpty)
}
