import XCTest
@testable import NanoPandaCore

final class AssignmentStateTests: XCTestCase {
    private var temporary: URL!
    private var engine: SyncEngine!

    override func setUpWithError() throws {
        temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        engine = SyncEngine(
            store: RegistryStore(directory: temporary.appendingPathComponent("state")),
            home: temporary.appendingPathComponent("home"), environment: [:]
        )
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: temporary)
    }

    func testStateFollowsTheSyncLifecycle() throws {
        var registry = Registry()
        registry.servers = [server(args: [])]
        try engine.store.save(registry, replacing: Registry())
        var current = registry.servers[0]

        var plan = engine.preview(registry)
        XCTAssertEqual(plan.state(of: current, in: .cursor), .pending)
        XCTAssertEqual(plan.state(of: current, in: .codex), .pending)
        XCTAssertEqual(plan.state(of: current, in: .claudeCode), .disabled)

        registry = try engine.apply(plan)
        plan = engine.preview(registry)
        XCTAssertEqual(plan.state(of: current, in: .cursor), .synced)
        XCTAssertEqual(plan.state(of: current, in: .codex), .synced)
        XCTAssertEqual(plan.state(of: current, in: .claudeCode), .disabled)

        let url = engine.path(for: .cursor, in: registry)
        try (Data(contentsOf: url) + Data("\n".utf8)).write(to: url)
        plan = engine.preview(registry)
        XCTAssertEqual(plan.state(of: current, in: .cursor), .drift)
        XCTAssertEqual(plan.state(of: current, in: .codex), .synced, "其他工具不受影响")

        let applied = registry
        registry.servers[0] = server(args: ["changed"])
        try engine.store.save(registry, replacing: applied)
        current = registry.servers[0]
        plan = engine.preview(registry)
        XCTAssertEqual(plan.state(of: current, in: .codex), .pending, "传输配置变化后应重新待写入")
    }

    func testUnreadableToolConfigurationIsUnavailable() throws {
        var registry = Registry()
        registry.servers = [server(args: [])]
        try engine.store.save(registry, replacing: Registry())
        let url = engine.path(for: .cursor, in: registry)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{ not json".utf8).write(to: url)

        let plan = engine.preview(registry)
        XCTAssertEqual(plan.state(of: registry.servers[0], in: .cursor), .unavailable)
        XCTAssertEqual(plan.state(of: registry.servers[0], in: .codex), .pending)
    }

    func testMissingToolOverridesOnlyMarkTheAffectedServerPending() throws {
        var registry = Registry()
        registry.servers = [server(args: []), MCPServer(
            id: "other", transport: .stdio(command: "node", args: [], env: [:]), enabledTools: [.cursor, .codex]
        )]
        try engine.store.save(registry, replacing: Registry())
        let synced = try engine.apply(engine.preview(registry))
        registry = synced
        for tool: ToolID in [.cursor, .codex] {
            registry.servers[0].perToolOverrides[tool] = ServerOverride(fields: ["timeout": .integer(30)])
        }
        try engine.store.save(registry, replacing: synced)
        let plan = engine.preview(registry)
        XCTAssertEqual(plan.changeCount, 2)
        for tool: ToolID in [.cursor, .codex] {
            XCTAssertEqual(plan.state(of: registry.servers[0], in: tool), .pending)
            XCTAssertEqual(plan.state(of: registry.servers[1], in: tool), .synced)
        }
    }

    func testRemovingAnAssignmentLeavesTheToolDisabledForThatServer() throws {
        var registry = Registry()
        registry.servers = [server(args: [])]
        try engine.store.save(registry, replacing: Registry())
        let synced = try engine.apply(engine.preview(registry))

        var updated = synced
        updated.set(ToolAssignment(serverID: "demo", tool: .cursor), enabled: false)
        try engine.store.save(updated, replacing: synced)
        let plan = engine.preview(updated)
        XCTAssertEqual(plan.state(of: updated.servers[0], in: .cursor), .disabled)
        XCTAssertEqual(plan.state(of: updated.servers[0], in: .codex), .synced)
    }

    private func server(args: [String]) -> MCPServer {
        MCPServer(id: "demo", transport: .stdio(command: "node", args: args, env: [:]), enabledTools: [.cursor, .codex])
    }
}
