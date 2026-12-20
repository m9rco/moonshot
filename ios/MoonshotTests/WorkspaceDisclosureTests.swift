import XCTest
@testable import Moonshot

@MainActor
final class WorkspaceDisclosureTests: XCTestCase {
    func testFoldedDirectoriesPersistByHostAndFullPathAndOpenDuringSearch() throws {
        let suite = "WorkspaceDisclosureTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let host = UUID()
        let path = "/home/private-projects/team/app"
        let list = WorkspaceDisclosure(hostID: host, cwd: path, defaults: defaults)
        XCTAssertTrue(list.isExpanded(searching: false))
        list.toggle()

        let restored = try XCTUnwrap(UserDefaults(suiteName: suite))
        let drawer = WorkspaceDisclosure(hostID: host, cwd: path, defaults: restored)
        XCTAssertFalse(drawer.isExpanded(searching: false))
        XCTAssertTrue(drawer.isExpanded(searching: true))
        XCTAssertFalse(drawer.isExpanded(searching: false))
        XCTAssertTrue(WorkspaceDisclosure(hostID: host, cwd: "/other/team/app", defaults: restored)
            .isExpanded(searching: false))
        XCTAssertTrue(WorkspaceDisclosure(hostID: UUID(), cwd: path, defaults: restored)
            .isExpanded(searching: false))
        let saved = try XCTUnwrap(restored.persistentDomain(forName: suite))
        XCTAssertEqual(saved.count, 1)
        XCTAssertFalse(String(describing: saved).contains("private-projects"))

        drawer.toggle()
        XCTAssertTrue(WorkspaceDisclosure(hostID: host, cwd: path, defaults: restored)
            .isExpanded(searching: false))
    }

    func testExpandAfterMoveLeavesUnrelatedGroupsFolded() throws {
        let suite = "WorkspaceDisclosureTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let host = UUID()
        let destination = #"C:\projects\app"#
        for cwd in [destination, "", "/source"] {
            WorkspaceDisclosure(hostID: host, cwd: cwd, defaults: defaults).toggle()
        }

        WorkspaceDisclosure.expand(hostID: host, cwd: destination, defaults: defaults)
        XCTAssertTrue(WorkspaceDisclosure(hostID: host, cwd: destination, defaults: defaults)
            .isExpanded(searching: false))
        for cwd in ["", " \n", "/source"] {
            XCTAssertFalse(WorkspaceDisclosure(hostID: host, cwd: cwd, defaults: defaults)
                .isExpanded(searching: false))
        }
    }
}
