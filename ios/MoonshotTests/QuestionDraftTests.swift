import XCTest
@testable import Moonshot

final class QuestionDraftTests: XCTestCase {
  private func questions() throws -> [InteractionQuestion] {
    let json = #"""
    [
      {"question":"目录？","options":[{"label":"A","value":"原始 A","recommended":true},{"label":"B"}]},
      {"question":"助手？","multi_select":true,"options":[{"label":"A"},{"label":"B"},{"label":"C"}]},
      {"question":"说明？"}
    ]
    """#
    return try JSONDecoder().decode([InteractionQuestion].self, from: Data(json.utf8))
  }

  func testSingleChoiceReplacesPreviousSelectionOrCustomText() throws {
    let q = try questions()[0]
    var draft = QuestionDraft()
    XCTAssertFalse(draft.answered(0), "The recommended option is not consent.")
    draft.toggle(0, at: 0, in: q)
    XCTAssertEqual(draft.response(to: [q])?.message, "原始 A")
    draft.toggle(1, at: 0, in: q)
    XCTAssertEqual(draft.answer(0), QuestionAnswer(selected: [1]))
    draft.write("其他", at: 0, in: q)
    XCTAssertEqual(draft.answer(0), QuestionAnswer(text: "其他"))
    draft.toggle(0, at: 0, in: q)
    XCTAssertEqual(draft.answer(0), QuestionAnswer(selected: [0]))
    draft.toggle(0, at: 0, in: q)
    XCTAssertNil(draft.response(to: [q]))
  }

  func testMultiSelectOrdersAndPreservesAnswersAcrossPages() throws {
    let q = try questions()
    var draft = QuestionDraft()
    draft.toggle(1, at: 0, in: q[0])
    for option in [2, 1, 0, 1] { draft.toggle(option, at: 1, in: q[1]) }
    draft.write("  另一个  ", at: 1, in: q[1])
    draft.write(" \n", at: 2, in: q[2])
    XCTAssertNil(draft.response(to: q))
    draft.write("  补充 \n", at: 2, in: q[2])
    let result = try XCTUnwrap(draft.response(to: q))
    XCTAssertEqual(result.answers, [QuestionAnswer(selected: [1]),
                                    QuestionAnswer(selected: [0, 2], text: "另一个"),
                                    QuestionAnswer(text: "补充")])
    XCTAssertEqual(result.message, "1. 目录？\nB\n\n2. 助手？\nA、C、另一个\n\n3. 说明？\n补充")
    let data = try JSONEncoder().encode(result.answers)
    let decoded = try JSONDecoder().decode([QuestionAnswer].self, from: data)
    XCTAssertEqual(decoded, result.answers)
  }

  func testUsesPositionsForRepeatedQuestionsAndRejectsInvalidChoices() throws {
    let q = try questions()
    var draft = QuestionDraft()
    draft.toggle(-1, at: 0, in: q[0])
    draft.toggle(2, at: 0, in: q[0])
    XCTAssertFalse(draft.answered(0))
    draft.toggle(1, at: 0, in: q[0])
    draft.toggle(0, at: 1, in: q[0])
    XCTAssertEqual(draft.response(to: [q[0], q[0]])?.answers.map(\.selected), [[1], [0]])
    XCTAssertNil(draft.response(to: [q[2]]))
    XCTAssertNil(draft.response(to: []))
  }
}
