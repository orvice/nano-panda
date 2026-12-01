import XCTest
@testable import NanoPandaCore

final class AdapterTests: XCTestCase {
    private let command = Transport.stdio(command: "/opt/test app/run", args: ["", "a b", "#[text]"], env: ["KEY.X": "a\nb"])

    func testStdioRoundTripAndUntouchedConfigurationForAllAdapters() throws {
        for tool in ToolID.allCases {
            let adapter = AgentAdapter(tool)
            let sentinel = tool == .codex ? "model = 'example' # untouched\n" : #""ui": { "theme": "dark" }"#
            let input = Data((tool == .codex ? sentinel : "{\n  " + sentinel + "\n}\n").utf8)
            let entry = MCPServer(id: "demo.server", transport: command, enabledTools: [tool])
            let output = try XCTUnwrap(adapter.merge(input, servers: [entry], removing: []), tool.title)
            XCTAssertTrue(String(decoding: output, as: UTF8.self).contains(sentinel), tool.title)
            let server = try XCTUnwrap(adapter.read(output).first, tool.title)
            XCTAssertEqual(server.id, entry.id, tool.title)
            XCTAssertEqual(server.transport, entry.transport, tool.title)
            XCTAssertEqual(server.enabledTools, entry.enabledTools, tool.title)
            XCTAssertEqual(try adapter.merge(output, servers: [entry], removing: []), output, tool.title)
            let removed = try XCTUnwrap(adapter.merge(output, servers: [], removing: [entry.id]))
            XCTAssertTrue(try adapter.read(removed).isEmpty, tool.title)
            XCTAssertTrue(String(decoding: removed, as: UTF8.self).contains(sentinel), tool.title)
        }
    }

    func testHTTPRoundTripForAllAdaptersAndSSEForTypedAdapters() throws {
        for tool in ToolID.allCases {
            let adapter = AgentAdapter(tool)
            let transport = Transport.http(url: "https://example.invalid/mcp", headers: ["X-Test": "token"],
                                           bearerTokenEnvVar: tool == .codex ? "MCP_AUTH" : nil)
            let server = MCPServer(id: "remote", transport: transport)
            let output = try XCTUnwrap(adapter.merge(nil, servers: [server], removing: []))
            XCTAssertEqual(try adapter.read(output).first?.transport, transport, tool.title)
        }
        for tool in [ToolID.claudeCode, .geminiCLI] {
            let adapter = AgentAdapter(tool)
            let transport = Transport.sse(url: "https://example.invalid/events", headers: ["X-Test": "token"])
            let output = try XCTUnwrap(adapter.merge(nil, servers: [MCPServer(id: "events", transport: transport)], removing: []))
            XCTAssertEqual(try adapter.read(output).first?.transport, transport, tool.title)
        }
    }

    func testSwitchTransportPreservesUnknownFieldsAndOtherServers() throws {
        let adapter = AgentAdapter(.claudeCode)
        let input = Data(#"{"mcpServers":{"local":{"type":"stdio","command":"node","env":{"A":"b"},"custom":99},"other":{"command":"a"}},"project":{"mcpServers":{"nested":true}}}"#.utf8)
        let entry = MCPServer(
            id: "local", transport: .http(url: "https://example.invalid/mcp", headers: [:], bearerTokenEnvVar: nil),
            perToolOverrides: [.claudeCode: ServerOverride(fields: ["custom": .integer(1)])]
        )
        let output = try XCTUnwrap(adapter.merge(input, servers: [entry], removing: []))
        let text = String(decoding: output, as: UTF8.self)
        XCTAssertTrue(text.contains(#""custom":99"#))
        XCTAssertTrue(text.contains(#""other":{"command":"a"}"#))
        XCTAssertTrue(text.contains(#""project":{"mcpServers":{"nested":true}}"#))
        XCTAssertFalse(text.contains(#""env""#))
        let read = try adapter.read(output)
        XCTAssertEqual(read.first { $0.id == "local" }?.transport, entry.transport)
    }

    func testPiReadsDocumentedEntriesAndRejectsSSE() throws {
        XCTAssertEqual(ToolID.pi.relativePath, ".pi/agent/mcp.json")
        let input = Data("""
        {"mcpServers":{
          "local":{"type":"stdio","command":"npx","args":["-y","pkg"],"env":{"A":"${B}"},"cwd":"~/work","timeout":20},
          "remote":{"type":"streamable-http","url":"https://example.invalid/mcp","headers":{"Authorization":"Bearer ${T}"},
                    "oauth":{"clientId":"id"},"exposure":"direct"},
          "off":{"command":"node","enabled":false},
          "legacy":{"type":"sse","url":"https://example.invalid/sse"}
        }}
        """.utf8)
        let inventory = try AgentAdapter(.pi).inventory(input)
        XCTAssertEqual(inventory.servers.map(\.id), ["local", "remote", "off"])
        XCTAssertEqual(inventory.issues.count, 1)
        XCTAssertTrue(inventory.issues[0].hasPrefix("legacy"))
        let local = try XCTUnwrap(inventory.servers.first { $0.id == "local" })
        XCTAssertEqual(local.transport, .stdio(command: "npx", args: ["-y", "pkg"], env: ["A": "${B}"]))
        XCTAssertEqual(local.perToolOverrides[.pi]?.fields["cwd"], .string("~/work"))
        XCTAssertEqual(local.perToolOverrides[.pi]?.fields["timeout"], .integer(20))
        let remote = try XCTUnwrap(inventory.servers.first { $0.id == "remote" })
        XCTAssertEqual(remote.transport, .http(url: "https://example.invalid/mcp", headers: ["Authorization": "Bearer ${T}"], bearerTokenEnvVar: nil))
        XCTAssertNotNil(remote.perToolOverrides[.pi]?.fields["oauth"])
        XCTAssertEqual(inventory.servers.first { $0.id == "off" }?.enabledTools, [])
        XCTAssertThrowsError(try AgentAdapter(.pi).read(input))
    }

    func testPiMergeKeepsUnrelatedConfigurationAndWritesMCPServers() throws {
        let adapter = AgentAdapter(.pi)
        let input = Data(#"{"autoEnableCodemode":false,"mcpServers":{"remote":{"type":"stdio","command":"node","cwd":"~/work","timeout":20},"other":{"url":"https://other.invalid/mcp","exposure":"direct"}}}"#.utf8)
        let entry = MCPServer(
            id: "remote", transport: .http(url: "https://example.invalid/mcp", headers: [:], bearerTokenEnvVar: nil),
            perToolOverrides: [.pi: ServerOverride(fields: ["cwd": .string("~/work"), "timeout": .integer(20)])]
        )
        let added = MCPServer(id: "added", transport: .stdio(command: "uvx", args: ["tool"], env: [:]))
        let output = try XCTUnwrap(adapter.merge(input, servers: [entry, added], removing: []))
        let text = String(decoding: output, as: UTF8.self)
        XCTAssertTrue(text.contains(#""autoEnableCodemode":false"#))
        XCTAssertTrue(text.contains(#""other":{"url":"https://other.invalid/mcp","exposure":"direct"}"#))
        XCTAssertTrue(text.contains(#""timeout":20"#))
        XCTAssertFalse(text.contains(#""command":"node""#))
        XCTAssertFalse(text.contains(#""type""#))
        let read = try adapter.read(output)
        XCTAssertEqual(read.first { $0.id == "remote" }?.transport, entry.transport)
        XCTAssertEqual(read.first { $0.id == "added" }?.transport, added.transport)
        XCTAssertEqual(try adapter.merge(output, servers: [entry, added], removing: []), output)

        let created = try XCTUnwrap(adapter.merge(nil, servers: [added], removing: []))
        XCTAssertTrue(String(decoding: created, as: UTF8.self).contains(#""mcpServers""#))
        XCTAssertEqual(adapter.warnings(for: MCPServer(id: "events", transport: .sse(url: "https://example.invalid/sse", headers: [:]))).count, 1)
    }

    func testExistingDataThatReferencesWindsurfStillDecodesAndRoundTrips() throws {
        XCTAssertFalse(ToolID.allCases.contains(.windsurf))
        var registry = Registry()
        registry.servers = [MCPServer(
            id: "legacy", transport: .stdio(command: "node", args: [], env: [:]), enabledTools: [.windsurf, .cursor],
            perToolOverrides: [.windsurf: ServerOverride(fields: ["serverUrl": .string("https://example.invalid")])]
        )]
        registry.customPaths[.windsurf] = "~/windsurf.json"
        registry.environments[0].enabledTools = [.windsurf, .pi]
        registry.environments[0].customPaths = [.windsurf: "~/windsurf.json"]
        registry.receipts[.windsurf] = SyncReceipt(path: "/tmp/windsurf.json", digest: nil, managedIDs: ["legacy"])

        let data = try JSONEncoder().encode(registry)
        XCTAssertEqual(try JSONDecoder().decode(Registry.self, from: data), registry)
        XCTAssertEqual(try JSONDecoder().decode([ToolID].self, from: Data(#"["windsurf","pi"]"#.utf8)), [.windsurf, .pi])
    }

    func testOpenCodeV1AndV2PreserveCommentsAndEnableFlags() throws {
        let adapter = AgentAdapter(.openCode)
        let v1 = """
        {
          // config note
          "mcp": {
            "old": { "type": "local", "command": ["node"], "enabled": false },
            "other": { "type": "local", "command": ["npm"] }, // retain note
          },
        }
        """
        let v2 = """
        {
          // config note
          "mcp": {
            "timeout": { "startup": 2000 },
            "servers": {
              "old": { "type": "local", "command": ["node"], "disabled": true },
              "other": { "type": "local", "command": ["npm"] }, // retain note
            },
          },
        }
        """
        for input in [v1, v2] {
            XCTAssertEqual(try adapter.read(Data(input.utf8)).first?.enabledTools, [])
            let servers = [MCPServer(id: "added", transport: command)]
            let output = try XCTUnwrap(adapter.merge(Data(input.utf8), servers: servers, removing: ["old"]))
            let text = String(decoding: output, as: UTF8.self)
            XCTAssertTrue(text.contains("// config note"))
            XCTAssertTrue(text.contains(#""other": { "type": "local", "command": ["npm"] }, // retain note"#))
            XCTAssertEqual(try adapter.read(output).first { $0.id == "added" }?.enabledTools, [.openCode])
            if input == v2 {
                XCTAssertTrue(text.contains(#""timeout": { "startup": 2000 }"#))
                XCTAssertFalse(text.contains(#""enabled""#))
            } else {
                XCTAssertTrue(text.contains(#""enabled""#))
                XCTAssertFalse(text.contains(#""servers""#))
            }
        }
    }

    func testJSONHandlesAddingAndRemovingAdjacentProperties() throws {
        let adapter = AgentAdapter(.cursor)
        let input = Data(#"{"mcpServers":{"first":{"command":"x"},"second":{"command":"x"},"third":{"command":"x"}}}"#.utf8)
        for removed: Set<String> in [["first"], ["third"], ["first", "third"], ["first", "second", "third"]] {
            let add = MCPServer(id: "added", transport: command)
            for additions in [[add], []] {
                let output = try adapter.merge(input, servers: additions, removing: removed)
                let ids = Set(try adapter.read(output).map(\.id))
                XCTAssertEqual(ids, Set(["first", "second", "third"]).subtracting(removed).union(additions.map(\.id)))
            }
        }
    }

    func testPasteAcceptsWrapperFragmentAndSingleEntry() throws {
        for text in [
            #"{"mcpServers": {"pasted": {"command": "node"}}}"#,
            #""pasted": {"command": "node"},"#,
            #"{"command": "node"}"#
        ] {
            let entries = try AgentAdapter.paste(text, defaultID: "pasted")
            XCTAssertEqual(entries.first?.id, "pasted")
            XCTAssertEqual(entries.first?.transport, .stdio(command: "node", args: [], env: [:]))
        }
    }

    func testStrictJSONAndMalformedContentsCannotBeOverwritten() throws {
        let adapter = AgentAdapter(.cursor)
        let server = MCPServer(id: "x", transport: command)
        for text in [#"{"mcpServers":null}"#, #"{"mcpServers":{},"mcpServers":{}}"#, #"{"mcpServers":{},}"#, "{"] {
            XCTAssertThrowsError(try adapter.merge(Data(text.utf8), servers: [server], removing: []))
        }
    }
}
