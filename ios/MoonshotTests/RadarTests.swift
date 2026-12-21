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
            "situation": {
              "mood": "生态洗牌",
              "mood_tone": "hot",
              "strategic_verdict": "开源 Agent 工具链加速成型，与闭源厂商治理边界形成鲜明对照。",
              "word_cloud": [
                {"term": "Agent", "weight": 10, "count": 4, "sentiment": "rising", "category": "Agent与自动化"},
                {"term": "Sandboxing", "weight": 7, "count": 1, "sentiment": "controversy", "category": "安全与治理"}
              ],
              "sector_heat": [
                {"name": "Agent 与自动化", "count": 12, "heat": 94, "trend": "hot", "note": "桌面代理密集发布"}
              ],
              "cross_source_signals": [
                {"topic": "本地 Agent 沙箱争议", "sources": ["aihot", "hackernews"], "strength": "强共振", "summary": "多平台同时热议"}
              ],
              "debates": [
                {"topic": "云端 vs 端侧 Agent", "pro_label": "端侧隐私派", "pro_view": "数据不出本机", "con_label": "云端算力派", "con_view": "推理能力更强", "takeaway": "混合架构成为折中解"}
              ],
              "action_radar": {
                "opportunities": ["试用开源本地 Agent 底座"],
                "watch_closely": ["MCP 权限标准演进"],
                "risks": ["关注上游限流与许可变更"]
              }
            },
            "status": "ok",
            "primary_model": "workbuddy/hy4flash-free",
            "model_used": "workbuddy/hy4flash-free",
            "fallback_used": false,
            "attempts": [{"model": "workbuddy/hy4flash-free", "ok": true, "ms": 8120, "error": ""}],
            "usage": {"prompt_tokens": 5200, "completion_tokens": 1800, "total_tokens": 7000},
            "source_stats": {"aihot": {"ok": true, "ms": 210, "raw_count": 6}},
            "push_results": [{"channel": "feishu", "ok": true, "ms": 380, "error": ""}],
            "sections": [
              {
                "id": "hackernews",
                "title": "Hacker News 深度榜",
                "summary": "高赞讨论",
                "highlights": ["本地 Agent 架构争议"],
                "items": [
                  {
                    "title": "Local-first AI Agents",
                    "subtitle": "Local-first AI Agents in Production",
                    "tag": "争议",
                    "score": 5,
                    "takeaway": "本地 Agent 架构讨论",
                    "key_points": ["要点一", "要点二", "要点三"],
                    "analysis": "深度工程分析",
                    "why_it_matters": "对端侧自动化有直接参考价值",
                    "discussion": "社区对安全沙箱与本地算力成本存在分歧",
                    "entities": ["Agent", "Rust", "Sandboxing"],
                    "meta": "512 pts · 240 评论",
                    "url": "https://example.com/local-agents",
                    "secondary_url": "https://news.ycombinator.com/item?id=12345"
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
        XCTAssertEqual(ed.pushResults.first?.channelLabel, "飞书机器人")
        let item = try XCTUnwrap(ed.sections.first?.items.first)
        XCTAssertEqual(item.score, 5)
        XCTAssertEqual(item.keyPoints.count, 3)
        XCTAssertEqual(item.entities, ["Agent", "Rust", "Sandboxing"])
        XCTAssertEqual(item.validURL?.host, "example.com")
        XCTAssertEqual(item.validSecondaryURL?.host, "news.ycombinator.com")
        XCTAssertEqual(item.secondaryLinkLabel, "HN 讨论区")
        XCTAssertFalse(item.whyItMatters.isEmpty)
        XCTAssertFalse(item.discussion.isEmpty)
        XCTAssertTrue(item.matches(keyword: "rust"))
        XCTAssertTrue(item.matches(keyword: "Agent"))
        XCTAssertFalse(item.matches(keyword: "nonexistent"))

        let sit = try XCTUnwrap(ed.situation)
        XCTAssertEqual(sit.mood, "生态洗牌")
        XCTAssertEqual(sit.wordCloud.first?.term, "Agent")
        XCTAssertEqual(sit.wordCloud.first?.weight, 10)
        XCTAssertEqual(sit.sectorHeat.first?.heat, 94)
        XCTAssertEqual(sit.crossSourceSignals.first?.sources, ["aihot", "hackernews"])
        XCTAssertEqual(sit.debates.first?.proLabel, "端侧隐私派")
        XCTAssertEqual(sit.actionRadar.opportunities.count, 1)

        let cfgJSON = #"""
        {
          "config": {
            "enabled": true,
            "schedule": ["08:30", "20:30"],
            "timezone": "Asia/Shanghai",
            "items_per_section": 10,
            "primary_model": "workbuddy/hy4flash-free",
            "fallback_models": ["tokenhub/hy4-flash", "sg/agy-tui/gemini-helium"],
            "max_tokens": 16384,
            "temperature": 0.3,
            "sources": {"aihot": true, "hackernews": true, "github": true, "papers_products": true},
            "push": {"feishu_enabled": true, "push_on_manual": false, "bark_url": "", "webhook_url": ""},
            "custom_focus": "AI Agent"
          },
          "available_models": [
            {"id": "workbuddy/hy4flash-free", "provider": "workbuddy", "free": true},
            {"id": "tokenhub/hy4-flash", "provider": "tokenhub", "free": false}
          ],
          "next_run_at": "2026-12-22T08:30+08:00",
          "feishu_configured": true
        }
        """#
        let cfgResp = try JSONDecoder().decode(RadarConfigResponse.self, from: Data(cfgJSON.utf8))
        XCTAssertEqual(cfgResp.config.primaryModel, "workbuddy/hy4flash-free")
        XCTAssertEqual(cfgResp.config.itemsPerSection, 10)
        XCTAssertTrue(cfgResp.config.push.feishuEnabled)
        XCTAssertTrue(cfgResp.feishuConfigured)
        XCTAssertEqual(cfgResp.config.fallbackModels.count, 2)
        XCTAssertEqual(cfgResp.availableModels.first?.free, true)

        let ddJSON = #"""
        {
          "deep_dive": {
            "cache_key": "abc123",
            "title": "Local-first AI Agents",
            "fetched_source": true,
            "fetched_url": "https://example.com/local-agents",
            "model_used": "workbuddy/hy4flash-free",
            "fallback_used": false,
            "tldr": "核心总结",
            "mechanism": "技术机制拆解",
            "strengths": ["优势1"],
            "risks_and_limits": ["风险1"],
            "actionable_takeaways": ["建议1"],
            "follow_up_questions": ["问题1"],
            "created_at": "2026-12-21T20:35:00+08:00",
            "cached": false
          }
        }
        """#
        let ddResp = try JSONDecoder().decode(RadarDeepDiveResponse.self, from: Data(ddJSON.utf8))
        XCTAssertTrue(ddResp.deepDive.fetchedSource)
        XCTAssertEqual(ddResp.deepDive.shortModelName, "hy4flash-free")
        XCTAssertEqual(ddResp.deepDive.strengths, ["优势1"])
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
