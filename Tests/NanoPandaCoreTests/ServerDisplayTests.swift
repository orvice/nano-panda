import XCTest
@testable import NanoPandaCore

final class ServerDisplayTests: XCTestCase {
    func testMaskedSnippetsPreserveVariableReferences() throws {
        let local = MCPServer(id: "local", transport: .stdio(
            command: "node", args: [], env: ["TOKEN": "$SERVICE_TOKEN"]
        ))
        let remote = MCPServer(id: "remote", transport: .http(
            url: "https://example.com/mcp", headers: ["Authorization": "Bearer $SERVICE_TOKEN"], bearerTokenEnvVar: nil
        ))
        let adapter = AgentAdapter(.cursor)
        XCTAssertTrue(try adapter.snippet(for: local.masked()).contains("$SERVICE_TOKEN"))
        XCTAssertTrue(try adapter.snippet(for: remote.masked()).contains("Bearer $SERVICE_TOKEN"))
    }

    private let token = "ghp_abcdefghijklmnop9a4f"

    func testMaskedServerHidesEnvironmentHeadersURLsAndSensitiveOverridesOnly() throws {
        let local = MCPServer(
            id: "github",
            transport: .stdio(command: "npx", args: ["-y", "pkg"], env: ["GITHUB_TOKEN": token, "LOG": "debug"]),
            enabledTools: [.cursor],
            perToolOverrides: [.cursor: ServerOverride(fields: [
                "authToken": .string("super-secret-value-123"), "timeout": .integer(30),
                "nested": .object(["client_secret": .string("another-long-secret-value"), "label": .string("keep")])
            ])]
        )
        let masked = local.masked()
        guard case let .stdio(command, args, env) = masked.transport else { return XCTFail("应保持 stdio 传输") }
        XCTAssertEqual(command, "npx")
        XCTAssertEqual(args, ["-y", "pkg"])
        XCTAssertEqual(env["GITHUB_TOKEN"], "ghp_••••••••9a4f")
        XCTAssertEqual(env["LOG"], SecretMask.bullets)
        let fields = try XCTUnwrap(masked.perToolOverrides[.cursor]?.fields)
        XCTAssertNotEqual(fields["authToken"], .string("super-secret-value-123"))
        XCTAssertEqual(fields["timeout"], .integer(30))
        guard case let .object(nested)? = fields["nested"] else { return XCTFail("应保持嵌套对象") }
        XCTAssertNotEqual(nested["client_secret"], .string("another-long-secret-value"))
        XCTAssertEqual(nested["label"], .string("keep"))
        XCTAssertEqual(masked.id, local.id)
        XCTAssertEqual(masked.enabledTools, local.enabledTools)

        let remote = MCPServer(id: "linear", transport: .http(
            url: "https://user:hunter2@mcp.example.com/mcp?token=abc123",
            headers: ["Authorization": "Bearer " + token], bearerTokenEnvVar: "LINEAR_TOKEN"
        ))
        guard case let .http(url, headers, bearer) = remote.masked().transport else { return XCTFail("应保持 http 传输") }
        XCTAssertEqual(url, "https://user:••••••••@mcp.example.com/mcp?token=••••••••")
        XCTAssertFalse(headers["Authorization"]?.contains("abcdefghijklmnop") ?? true)
        XCTAssertEqual(bearer, "LINEAR_TOKEN", "环境变量名不是凭据，应原样保留")

        guard case let .sse(sseURL, sseHeaders) = MCPServer(
            id: "events", transport: .sse(url: "https://example.com/sse?api_key=abc", headers: ["X-API-Key": token])
        ).masked().transport else { return XCTFail("应保持 sse 传输") }
        XCTAssertEqual(sseURL, "https://example.com/sse?api_key=••••••••")
        XCTAssertEqual(sseHeaders["X-API-Key"], "ghp_••••••••9a4f")
    }

    func testDisplayHelpersMaskCredentialsAndDescribeTheEndpoint() {
        let stdio = MCPServer(id: "github", transport: .stdio(
            command: "/opt/homebrew/bin/npx",
            args: ["-y", "@modelcontextprotocol/server-github", "--token=" + token, "--name", "my server"],
            env: [:]
        ))
        XCTAssertEqual(
            stdio.displayCommand,
            "/opt/homebrew/bin/npx -y @modelcontextprotocol/server-github --token=ghp_••••••••9a4f --name 'my server'"
        )
        XCTAssertEqual(stdio.displaySubtitle, "@modelcontextprotocol/server-github")
        XCTAssertEqual(stdio.displayEndpoint, "npx")

        let script = MCPServer(id: "local", transport: .stdio(command: "node", args: ["server.js"], env: [:]))
        XCTAssertEqual(script.displaySubtitle, "node", "不是包运行器时回退到命令名")
        XCTAssertEqual(MCPServer(id: "empty", transport: .stdio(command: "", args: [], env: [:])).displayEndpoint, "")

        let remote = MCPServer(id: "linear", transport: .http(
            url: "https://user:hunter2@mcp.linear.app/mcp?token=abc123", headers: [:], bearerTokenEnvVar: nil
        ))
        XCTAssertEqual(remote.displayCommand, "https://user:••••••••@mcp.linear.app/mcp?token=••••••••")
        XCTAssertEqual(remote.displaySubtitle, "mcp.linear.app")
        XCTAssertEqual(remote.displayEndpoint, "mcp.linear.app")
    }

    func testVariablesAreSortedByKeyForEnvironmentAndHeaders() {
        let local = MCPServer(id: "a", transport: .stdio(command: "x", args: [], env: ["B": "2", "A": "1"]))
        XCTAssertEqual(local.variables.map(\.key), ["A", "B"])
        XCTAssertEqual(local.variables.map(\.value), ["1", "2"])
        let remote = MCPServer(id: "b", transport: .sse(url: "https://example.com/sse", headers: ["Y": "1", "X": "2"]))
        XCTAssertEqual(remote.variables.map(\.key), ["X", "Y"])
        XCTAssertTrue(MCPServer(id: "c", transport: .http(url: "https://example.com", headers: [:], bearerTokenEnvVar: nil)).variables.isEmpty)
    }

    func testSnippetRendersTheEntryInEachToolsFormatAndRoundTrips() throws {
        let server = MCPServer(id: "github", transport: .stdio(command: "npx", args: ["-y", "pkg"], env: ["A": "b"]))
        for tool in ToolID.allCases {
            let adapter = AgentAdapter(tool)
            let text = try adapter.snippet(for: server)
            XCTAssertTrue(text.contains("github"), tool.title)
            XCTAssertEqual(try adapter.read(Data(text.utf8)).first?.transport, server.transport, tool.title)
        }
        XCTAssertTrue(try AgentAdapter(.cursor).snippet(for: server).contains("\"mcpServers\""))
        XCTAssertTrue(try AgentAdapter(.codex).snippet(for: server).contains(#"["mcp_servers"."github"]"#))
        XCTAssertTrue(try AgentAdapter(.openCode).snippet(for: server).contains("\"mcp\""))
    }

    func testMaskedSnippetNeverContainsTheSecret() throws {
        let server = MCPServer(id: "github", transport: .stdio(command: "npx", args: [], env: ["GITHUB_TOKEN": token]))
        for tool in ToolID.allCases {
            let text = try AgentAdapter(tool).snippet(for: server.masked())
            XCTAssertFalse(text.contains("abcdefghijklmnop"), tool.title)
            XCTAssertTrue(text.contains("ghp_••••••••9a4f"), tool.title)
        }
    }
}
