import UIKit
import XCTest
@testable import Moonshot

final class AgentBrandTests: XCTestCase {
    func testAgentKindMapsToExpectedBrand() {
        XCTAssertEqual(AgentKind.codex.brand, .codex)
        XCTAssertEqual(AgentKind.agv.brand, .antigravity)
        XCTAssertEqual(AgentKind.codebuddy.brand, .codebuddy)
    }

    func testWorkBuddySessionUsesWorkBuddyBrand() {
        let workbuddy = makeSession(agent: .codebuddy, source: "workbuddy")
        let workbuddyUpper = makeSession(agent: .codebuddy, source: "WorkBuddy")
        let codebuddy = makeSession(agent: .codebuddy, source: "codebuddy")
        let codebuddyNil = makeSession(agent: .codebuddy, source: nil)
        let codex = makeSession(agent: .codex, source: "workbuddy")

        XCTAssertTrue(workbuddy.isWorkBuddy)
        XCTAssertEqual(workbuddy.brand, .workbuddy)
        XCTAssertEqual(workbuddy.brand.displayName, "WorkBuddy")

        XCTAssertTrue(workbuddyUpper.isWorkBuddy)
        XCTAssertEqual(workbuddyUpper.brand, .workbuddy)

        XCTAssertFalse(codebuddy.isWorkBuddy)
        XCTAssertEqual(codebuddy.brand, .codebuddy)
        XCTAssertEqual(codebuddyNil.brand, .codebuddy)

        XCTAssertFalse(codex.isWorkBuddy)
        XCTAssertEqual(codex.brand, .codex)
    }

    func testIconNamesMatchEachBrand() {
        for brand in AgentBrand.allCases {
            XCTAssertEqual(brand.iconAssetName, "AgentIcon\(brand.displayName)")
            XCTAssertEqual(brand.menuIconAssetName, "AgentMenuIcon\(brand.displayName)")
        }
    }

    func testAllBrandIconAssetsLoadWithOriginalRenderingMode() throws {
        let bundle = Bundle(for: AppStore.self)
        for scale in 1...3 {
            let traits = UITraitCollection(displayScale: CGFloat(scale))
            var seen = Set<Data>()
            for brand in AgentBrand.allCases {
                let assets: [(String, CGFloat)] = [(brand.iconAssetName, 64), (brand.menuIconAssetName, 20)]
                for (name, side) in assets {
                    let label = "\(name) @\(scale)x"
                    let image = try XCTUnwrap(UIImage(named: name, in: bundle, compatibleWith: traits), label)
                    XCTAssertEqual(image.renderingMode, .alwaysOriginal, label)
                    XCTAssertEqual(image.size, CGSize(width: side, height: side), label)
                    let data = try XCTUnwrap(image.pngData(), label)
                    XCTAssertTrue(seen.insert(data).inserted, "Duplicate artwork for \(label)")
                }
            }
        }
    }

    private func makeSession(agent: AgentKind, source: String?) -> AgentSession {
        AgentSession(
            id: "s1",
            agent: agent,
            title: "Sample",
            preview: "",
            cwd: "/tmp/demo",
            status: .idle,
            model: nil,
            updatedAtMs: 1_700_000_000_000,
            messageCount: 1,
            controllable: true,
            controlHint: nil,
            source: source
        )
    }
}
