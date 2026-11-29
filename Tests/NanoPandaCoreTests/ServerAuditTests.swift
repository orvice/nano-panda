import XCTest
@testable import NanoPandaCore

final class ServerAuditTests: XCTestCase {
    private func audit(_ transport: Transport, tools: Set<ToolID> = [.cursor], exists: Bool = true) -> ServerAudit {
        ServerAudit(MCPServer(id: "demo", transport: transport, enabledTools: tools), executableExists: { _ in exists })
    }

    private func stdio(_ command: String = "node", args: [String] = [], env: [String: String] = [:]) -> Transport {
        .stdio(command: command, args: args, env: env)
    }

    func testPlaintextCredentialIsWarnedByKeyNameAndNeverEchoesTheValue() throws {
        let result = audit(stdio(env: ["GITHUB_TOKEN": "ghp_abcdefghijklmnopqrstuvwxyz0123"]), tools: [.cursor, .codex])
        let finding = try XCTUnwrap(result.findings.first { $0.id == "plaintext-secret" })
        XCTAssertEqual(finding.severity, .warning)
        XCTAssertTrue(finding.detail.contains("GITHUB_TOKEN"))
        XCTAssertTrue(finding.detail.contains("2 个工具"))
        XCTAssertFalse(finding.detail.contains("ghp_"))
        XCTAssertFalse(result.passed.contains("未发现明文凭据"))
    }

    func testVariableReferencesPassInsteadOfWarning() {
        let result = audit(stdio(env: ["GITHUB_TOKEN": "${GITHUB_TOKEN}"]))
        XCTAssertNil(result.findings.first { $0.id == "plaintext-secret" })
        XCTAssertTrue(result.passed.contains("凭据通过变量引用，未以明文保存"))
    }

    func testBlankCredentialIsInformationalAndManyKeysAreSummarized() throws {
        let blank = audit(stdio(env: ["API_KEY": ""]))
        XCTAssertEqual(blank.findings.first { $0.id == "blank-secret" }?.severity, .info)

        let many = audit(stdio(env: Dictionary(uniqueKeysWithValues: (1...5).map { ("SECRET_\($0)", "value-\($0)") })))
        let detail = try XCTUnwrap(many.findings.first { $0.id == "plaintext-secret" }).detail
        XCTAssertTrue(detail.contains("等 5 项"))
    }

    func testRemoteTransportChecks() throws {
        let secure = audit(.http(url: "https://mcp.example.com/mcp", headers: [:], bearerTokenEnvVar: "MCP_TOKEN"), tools: [.codex])
        XCTAssertTrue(secure.isClean)
        XCTAssertTrue(secure.passed.contains("使用 HTTPS 加密传输"))
        XCTAssertTrue(secure.passed.contains("Bearer Token 通过环境变量引用"))

        let insecure = audit(.sse(url: "http://mcp.example.com/sse", headers: [:]))
        XCTAssertEqual(insecure.findings.first { $0.id == "insecure-transport" }?.severity, .warning)

        for url in ["http://localhost:8080/mcp", "http://127.0.0.1/mcp", "http://[::1]:3000/mcp"] {
            let local = audit(.http(url: url, headers: [:], bearerTokenEnvVar: nil))
            XCTAssertNil(local.findings.first { $0.id == "insecure-transport" }, url)
        }

        let leaking = audit(.http(url: "https://mcp.example.com/mcp?api_key=abc123", headers: [:], bearerTokenEnvVar: nil))
        XCTAssertNotNil(leaking.findings.first { $0.id == "url-credential" })
        let userinfo = audit(.http(url: "https://user:hunter2@mcp.example.com/mcp", headers: [:], bearerTokenEnvVar: nil))
        XCTAssertNotNil(userinfo.findings.first { $0.id == "url-credential" })
        let referenced = audit(.http(url: "https://mcp.example.com/mcp?api_key=$KEY", headers: [:], bearerTokenEnvVar: nil))
        XCTAssertNil(referenced.findings.first { $0.id == "url-credential" })
    }

    func testRemoteHeaderCredentialsAreTreatedLikeEnvironmentValues() {
        let result = audit(.http(url: "https://mcp.example.com/mcp", headers: ["Authorization": "Bearer abc"], bearerTokenEnvVar: nil))
        XCTAssertNotNil(result.findings.first { $0.id == "plaintext-secret" })
        let referenced = audit(.http(url: "https://mcp.example.com/mcp", headers: ["Authorization": "Bearer ${TOKEN}"], bearerTokenEnvVar: nil))
        XCTAssertNil(referenced.findings.first { $0.id == "plaintext-secret" })
    }

    func testCredentialsInStartupArgumentsAreWarnedByNameAndNeverEchoed() throws {
        let leaking = audit(stdio("npx", args: ["-y", "pkg@1.0.0", "--token=ghp_abcdefghijklmnop9a4f"]))
        let finding = try XCTUnwrap(leaking.findings.first { $0.id == "argument-secret" })
        XCTAssertEqual(finding.severity, .warning)
        XCTAssertTrue(finding.detail.contains("--token"))
        XCTAssertFalse(finding.detail.contains("ghp_"))
        XCTAssertFalse(leaking.passed.contains("启动参数中未发现凭据"))

        let clean = audit(stdio("npx", args: ["-y", "pkg@1.0.0", "--max-tokens", "4096", "--key=$API_KEY"]))
        XCTAssertNil(clean.findings.first { $0.id == "argument-secret" })
        XCTAssertTrue(clean.passed.contains("启动参数中未发现凭据"))

        XCTAssertFalse(audit(stdio("node")).passed.contains("启动参数中未发现凭据"), "没有参数时不需要声明通过")
    }

    func testPackageRunnersMustPinAVersion() {
        let unpinned: [(String, [String])] = [
            ("npx", ["-y", "@modelcontextprotocol/server-github"]),
            ("npx", ["-y", "some-package@latest"]),
            ("uvx", ["mcp-server-fetch"]),
            ("pnpm", ["dlx", "some-package@^1.0.0"]),
            ("/opt/homebrew/bin/npx", ["pkg"])
        ]
        for (command, args) in unpinned {
            let result = audit(stdio(command, args: args))
            XCTAssertEqual(result.findings.first { $0.id == "unpinned-package" }?.severity, .info, "\(command) \(args)")
        }

        let pinned: [(String, [String])] = [
            ("npx", ["-y", "@modelcontextprotocol/server-github@1.2.3"]),
            ("npx", ["pkg@2"]),
            ("uvx", ["pkg==1.0.0"]),
            ("pnpm", ["dlx", "pkg@1.0.0"])
        ]
        for (command, args) in pinned {
            let result = audit(stdio(command, args: args))
            XCTAssertNil(result.findings.first { $0.id == "unpinned-package" }, "\(command) \(args)")
            XCTAssertTrue(result.passed.contains("包版本已固定"), "\(command) \(args)")
        }
    }

    func testNonRunnersLocalPathsAndGitReferencesAreNotJudged() {
        for (command, args) in [("node", ["server.js"]), ("npx", ["./local-server"]), ("npx", ["github:owner/repo"]),
                                ("pnpm", ["install"]), ("python3", ["-m", "server"])] {
            let result = audit(stdio(command, args: args))
            XCTAssertNil(result.findings.first { $0.id == "unpinned-package" }, "\(command) \(args)")
            XCTAssertFalse(result.passed.contains("包版本已固定"), "\(command) \(args)")
        }
    }

    func testMissingCommandIsWarnedAndFoundCommandPasses() {
        let missing = audit(stdio("npx"), exists: false)
        XCTAssertEqual(missing.findings.first { $0.id == "command-missing" }?.severity, .warning)
        XCTAssertTrue(missing.findings.first { $0.id == "command-missing" }?.detail.contains("npx") == true)
        XCTAssertTrue(audit(stdio("npx"), exists: true).passed.contains("启动命令「npx」可用"))
    }

    func testCompatibilityWarningsOnlyCoverEnabledTools() {
        let remote = Transport.http(url: "https://mcp.example.com/mcp", headers: [:], bearerTokenEnvVar: nil)
        let withDesktop = audit(remote, tools: [.claudeDesktop, .cursor])
        XCTAssertEqual(withDesktop.findings.filter { $0.id.hasPrefix("compatibility-claudeDesktop") }.count, 1)
        XCTAssertTrue(withDesktop.findings.contains { $0.title == "Claude Desktop 兼容性" })
        XCTAssertFalse(withDesktop.passed.contains("已启用的工具均支持此传输配置"))

        let withoutDesktop = audit(remote, tools: [.codex])
        XCTAssertTrue(withoutDesktop.findings.isEmpty)
        XCTAssertTrue(withoutDesktop.passed.contains("已启用的工具均支持此传输配置"))
        XCTAssertFalse(audit(remote, tools: []).passed.contains("已启用的工具均支持此传输配置"))
    }

    func testWarningsSortBeforeInfoAndKeepInsertionOrderWithinASeverity() {
        let result = audit(
            stdio("npx", args: ["pkg"], env: ["API_KEY": "plaintext-value", "AUTH_TOKEN": ""]),
            exists: false
        )
        XCTAssertEqual(result.findings.map(\.id), ["command-missing", "plaintext-secret", "unpinned-package", "blank-secret"])
        XCTAssertEqual(result.warningCount, 2)
        XCTAssertFalse(result.isClean)
    }
}
