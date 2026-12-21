import UserNotifications
import XCTest
@testable import Moonshot

@MainActor
final class RadarTests: XCTestCase {
    func testEndpointDerivesRadarPathAndFallbackPortFromMagpieProfile() throws {
        let profile = MagpieGatewayProfile(
            name: "Main",
            baseURL: "https://center.example.com/magpie-api/",
            useMTLS: true,
            fallbackPort: 8443
        )
        let endpoint = try XCTUnwrap(RadarEndpoint.derive(from: profile))
        XCTAssertEqual(endpoint.baseURL, "https://center.example.com/radar-api")
        XCTAssertEqual(endpoint.host, "center.example.com")
        XCTAssertTrue(endpoint.useMTLS)
        XCTAssertEqual(endpoint.fallbackPort, 8443)

        XCTAssertEqual(
            RadarClient.candidateURLs(for: endpoint, path: "/v1/status").map(\.absoluteString),
            [
                "https://center.example.com/radar-api/v1/status",
                "https://center.example.com:8443/radar-api/v1/status",
            ]
        )
    }

    func testDecodesRadarEditionAndConfigPayloads() throws {
        let editionJSON = #"""
        {
          "edition": {
            "id": "2026-12-21-evening-abc123",
            "date": "2026-12-21",
            "slot": "evening",
            "title": "AI 视野 · 12/21 晚报",
            "headline": "开源 Agent 框架迎来端侧推理加速浪潮",
            "executive_summary": ["趋势1", "趋势2", "趋势3"],
            "status": "ok",
            "primary_model": "workbuddy/hy4flash-free",
            "model_used": "workbuddy/hy4flash-free",
            "fallback_used": false,
            "attempts": [{"model": "workbuddy/hy4flash-free", "ok": true, "ms": 8120, "error": ""}],
            "usage": {"prompt_tokens": 5200, "completion_tokens": 1800, "total_tokens": 7000},
            "source_stats": {"aihot": {"ok": true, "ms": 210, "raw_count": 6}},
            "sections": [
              {
                "id": "hackernews",
                "title": "Hacker News 深度榜",
                "summary": "高赞讨论",
                "items": [
                  {
                    "title": "Local-first AI Agents",
                    "tag": "争议",
                    "takeaway": "本地 Agent 架构讨论",
                    "analysis": "深度工程分析",
                    "discussion": "社区对安全沙箱与本地算力成本存在分歧",
                    "meta": "512 pts · 240 评论",
                    "url": "https://news.ycombinator.com/item?id=12345"
                  }
                ]
              }
            ],
            "item_count": 1,
            "created_at": "2026-12-21T20:30:12+08:00"
          }
        }
        """#
        let resp = try JSONDecoder().decode(RadarEditionResponse.self, from: Data(editionJSON.utf8))
        let ed = try XCTUnwrap(resp.edition)
        XCTAssertEqual(ed.slotLabel, "晚报")
        XCTAssertEqual(ed.shortModelName, "hy4flash-free")
        XCTAssertFalse(ed.fallbackUsed)
        XCTAssertEqual(ed.sections.first?.items.first?.validURL?.host, "news.ycombinator.com")
        XCTAssertFalse(ed.sections.first?.items.first?.discussion.isEmpty ?? true)

        let cfgJSON = #"""
        {
          "config": {
            "enabled": true,
            "schedule": ["08:30", "20:30"],
            "timezone": "Asia/Shanghai",
            "primary_model": "workbuddy/hy4flash-free",
            "fallback_models": ["tokenhub/hy4-flash", "sg/agy-tui/gemini-helium"],
            "max_tokens": 16384,
            "temperature": 0.3,
            "sources": {"aihot": true, "hackernews": true, "github": true, "papers_products": true},
            "custom_focus": "AI Agent"
          },
          "available_models": [
            {"id": "workbuddy/hy4flash-free", "provider": "workbuddy", "free": true},
            {"id": "tokenhub/hy4-flash", "provider": "tokenhub", "free": false}
          ],
          "next_run_at": "2026-12-22T08:30+08:00"
        }
        """#
        let cfgResp = try JSONDecoder().decode(RadarConfigResponse.self, from: Data(cfgJSON.utf8))
        XCTAssertEqual(cfgResp.config.primaryModel, "workbuddy/hy4flash-free")
        XCTAssertEqual(cfgResp.config.fallbackModels.count, 2)
        XCTAssertEqual(cfgResp.availableModels.first?.free, true)
    }

    func testRouterAndAlertsRouteRadarDeepLinkAndNotification() throws {
        let url = try XCTUnwrap(URL(string: "moonshot://radar"))
        XCTAssertEqual(MoonshotRouter.classify(url), .openRadar)

        let alerts = TaskAlerts(defaults: UserDefaults(suiteName: "radar.test.\(UUID().uuidString)")!)
        XCTAssertFalse(alerts.openRadarRequested)
        alerts.receive(category: RadarStore.notificationCategory, action: UNNotificationDefaultActionIdentifier)
        XCTAssertTrue(alerts.openRadarRequested)
        XCTAssertEqual(alerts.presentation(for: RadarStore.notificationCategory), [.banner, .list, .sound])
    }
}
