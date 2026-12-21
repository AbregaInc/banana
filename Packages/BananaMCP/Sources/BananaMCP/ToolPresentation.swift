import SwiftUI
import MCP

enum ToolPresentation {
    static func title(_ identifier: String) -> String {
        let words = identifier.split(whereSeparator: { "_-.".contains($0) }).joined(separator: " ")
        guard let first = words.first else { return identifier }
        return first.uppercased() + words.dropFirst()
    }

    static func summary(_ json: String) -> [(String, String)] {
        guard let values = try? ExternalTools.arguments(json) else { return [] }
        return values.keys.sorted().map { key in
            let value = values[key] ?? .null
            return (key, value.stringValue ?? ExternalTools.display(value))
        }
    }
}

extension MCP.Tool {
    var displayTitle: String {
        guard let title, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return ToolPresentation.title(name)
        }
        return title
    }

    var readOnly: Bool { annotations.readOnlyHint == true && annotations.destructiveHint != true }
}

struct ToolArguments: View {
    let json: String
    var body: some View {
        let values = ToolPresentation.summary(json)
        if values.isEmpty { Text("No arguments").foregroundStyle(.secondary) }
        ForEach(values, id: \.0) { key, value in
            LabeledContent {
                Text(verbatim: value).textSelection(.enabled)
            } label: { Text(verbatim: key) }
        }
        if !values.isEmpty {
            DisclosureGroup("Raw JSON") { Text(verbatim: json).font(.body.monospaced()).textSelection(.enabled) }
        }
    }
}

struct ToolEditor: View {
    let schema: Value
    @Binding var arguments: String
    @State private var raw = false
    @State private var expanded = false

    private var keys: [String] {
        guard let fields = schema.objectValue?["properties"]?.objectValue, fields.count <= 6,
              fields.values.allSatisfy({ $0.objectValue?["type"] == "string" }),
              let current = try? ExternalTools.arguments(arguments),
              current.allSatisfy({ fields[$0.key] != nil && $0.value.stringValue != nil }) else { return [] }
        return fields.keys.sorted()
    }

    var body: some View {
        if !raw && !keys.isEmpty {
            ForEach(keys, id: \.self) { key in
                let label = ToolPresentation.title(key)
                LabeledContent {
                    TextField(label, text: Binding(get: {
                        (try? ExternalTools.arguments(arguments))?[key]?.stringValue ?? ""
                    }, set: { value in
                        guard var current = try? ExternalTools.arguments(arguments) else { return }
                        current[key] = value.isEmpty ? nil : .string(value)
                        arguments = ExternalTools.display(.object(current))
                    })).labelsHidden().accessibilityLabel(label).multilineTextAlignment(.trailing)
                } label: { Text(verbatim: label) }
            }
            Button("Edit as JSON") { raw = true }
        } else {
            TextEditor(text: $arguments).font(.body.monospaced()).frame(minHeight: 72)
                .autocorrectionDisabled().accessibilityLabel("JSON arguments")
            if !keys.isEmpty { Button("Use fields") { raw = false } }
        }
        DisclosureGroup("Input schema", isExpanded: $expanded) {
            Text(verbatim: ExternalTools.display(schema)).textSelection(.enabled)
        }
    }
}
