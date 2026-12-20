import XCTest
@testable import Moonshot

@MainActor
final class TerminalWorkspaceTests: XCTestCase {
  func testManualSetupStaysInOrderWithIncomingLinks() throws {
    let queue = ClientImportLinks()
    let url = try XCTUnwrap(URL(string: "tmuxlink://client?host=example.com&name=Home"))
    queue.open(url)
    queue.requestNewClient()
    guard case .review(let profile)? = queue.takeNext() else {
      return XCTFail("An incoming link needs review before manual setup.")
    }
    XCTAssertEqual(profile.name, "Home")
    guard case .newClient? = queue.takeNext() else {
      return XCTFail("Manual setup must not reuse an imported profile.")
    }
    XCTAssertNil(queue.takeNext())
  }

  func testSearchMatchesNamesAndDirectoriesLocally() {
    let model = SessionListModel { _ in
      XCTFail("Search must stay local")
      return []
    }
    model.insert(RemoteSession(id: 1, name: "Deploy", directory: "/App/流浪计划"))
    model.insert(RemoteSession(id: 2, name: "Build"))

    XCTAssertEqual(model.matching(" build ").map(\.id), [2])
    XCTAssertEqual(model.matching("app/流浪").map(\.id), [1])
    XCTAssertEqual(model.matching(" \n").map(\.id), [2, 1])
    XCTAssertTrue(model.matching("missing").isEmpty)
  }

  func testRefreshDoesNotEraseANewerCreationOrKeepItAfterRemoval() async {
    let source = DirectoryFixture()
    let model = SessionListModel(fetch: source.read)
    source.model = model
    let client = ClientProfile()
    _ = await model.refresh(client)
    XCTAssertEqual(model.sessions.map(\.name), ["Build", "Deploy"])
    XCTAssertEqual(model.phase, .ready)

    // A subsequent fresh read is authoritative even when it no longer includes Deploy.
    _ = await model.refresh(client)
    XCTAssertEqual(model.sessions.map(\.name), ["Build"])
  }
}

@MainActor
private final class DirectoryFixture {
  weak var model: SessionListModel?

  func read(_ client: ClientProfile) async throws -> [RemoteSession] {
    model?.insert(RemoteSession(id: 2, name: "Deploy"))
    model = nil
    return [RemoteSession(id: 1, name: "Build")]
  }
}
