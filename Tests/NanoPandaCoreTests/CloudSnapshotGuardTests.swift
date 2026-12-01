import Foundation
import XCTest
@testable import NanoPandaCore

final class CloudSnapshotGuardTests: XCTestCase {
    func testLocalSnapshotCannotRemoveBoundProfileButCloudPullCan() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = RegistryStore(directory: directory)
        let original = try store.load()
        let snapshot = CloudWorkspace(servers: [], profiles: [])

        XCTAssertThrowsError(try store.replaceCloudWorkspace(snapshot, replacing: original, restorationID: UUID()))
        XCTAssertEqual(try store.load(), original)

        try store.replaceCloudWorkspace(snapshot, replacing: original)
        let pulled = try store.load()
        XCTAssertTrue(pulled.profiles.isEmpty)
        XCTAssertEqual(pulled.environments, original.environments)
    }
}
