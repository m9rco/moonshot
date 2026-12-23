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
        XCTAssertTrue(ed.lessons.isEmpty)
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
        XCTAssertNil(ddResp.deepDive.lesson)
    }

    func testClassroomResolvesOnlyValidReadingsAndKeepsDistinctLessons() throws {
        let json = #"""
        {
          "sections": [
            {"id":"aihot","items":[{"title":"缓存失效"},{"title":"推理变慢"}]},
            {"id":"github","items":[{"title":"性能分析器"}]}
          ],
          "situation": {
            "lesson_model":"test/hy",
            "lessons":[
              null,
              {"concept":"缓存","intuition":"复用上次结果","mechanism":"  ","sources":["aihot:1"]},
              {"concept":"控制变量","intuition":"只改一项","mechanism":"固定输入","sources":["missing:1"]},
              {"concept":"奥卡姆剃刀","intuition":"解释力相当时，优先检验额外假设少的解释。","mechanism":"比较预测与实测。",
               "sources":["aihot:0","aihot:2","aihot:3","aihot:2","github:1","aihot:-1","aihot:01","aihot:1:2","https://example.com"],
               "question":"怎样区分缓存失效与推理变慢？","answer":"比较命中缓存前后的分段延迟。",
               "perspectives":[{"angle":"工程","insight":"分别计时"}]},
              {"concept":" 奥卡姆剃刀 ","intuition":"重复","mechanism":"重复","sources":["aihot:1"]},
              {"concept":"控制变量","intuition":"只改一项","mechanism":"固定输入","sources":["aihot:1"],"question":"比较什么？","answer":" "}
            ]
          }
        }
        """#
        let edition = try JSONDecoder().decode(RadarEdition.self, from: Data(json.utf8))
        XCTAssertEqual(edition.situation?.lessonModel, "test/hy")
        let lessons = edition.lessons
        XCTAssertEqual(lessons.map(\.concept), ["奥卡姆剃刀", "控制变量"])
        let first = try XCTUnwrap(lessons.first)
        let readings = first.readings(in: edition.sections)
        XCTAssertEqual(readings.map(\.id), ["aihot:2", "github:1"])
        XCTAssertEqual(readings.map(\.item.title), ["推理变慢", "性能分析器"])
        XCTAssertEqual(first.perspectives.first?.angle, "工程")
        XCTAssertTrue(first.hasQuiz)
        XCTAssertEqual(lessons.last?.hasQuiz, false)
    }

    func testDeepDiveLessonUsesItsParentArticleAndRequiresReadableContent() throws {
        let json = #"""
        {"lesson":{"concept":"控制变量","intuition":"只改一项","mechanism":"固定输入，切换模型。","answer":"比较延迟"}}
        """#
        let dive = try JSONDecoder().decode(RadarDeepDive.self, from: Data(json.utf8))
        let lesson = try XCTUnwrap(dive.lesson)
        XCTAssertTrue(lesson.sources.isEmpty)
        XCTAssertFalse(lesson.hasQuiz)

        let partial = #"{"tldr":"原摘要","lesson":{"concept":"控制变量","intuition":42}}"#
        let incomplete = try JSONDecoder().decode(RadarDeepDive.self, from: Data(partial.utf8))
        XCTAssertNil(incomplete.lesson)
        XCTAssertEqual(incomplete.tldr, "原摘要")
    }

    func testLessonCacheTracksArticleContextAndLearningFocus() throws {
        let decoder = JSONDecoder()
        let first = try decoder.decode(RadarItem.self, from: Data(#"{"title":"缓存","takeaway":"命中率"}"#.utf8))
        let next = try decoder.decode(RadarItem.self, from: Data(#"{"title":"缓存","takeaway":"回源成本"}"#.utf8))
        let store = RadarStore()
        store.deepDives[first] = try decoder.decode(RadarDeepDive.self, from: Data(#"{"tldr":"缓存命中率"}"#.utf8))
        XCTAssertEqual(first.id, next.id)
        XCTAssertNil(store.deepDives[next])
        store.config.temperature = 0.2
        XCTAssertNotNil(store.deepDives[first])
        store.config.customFocus = "多讲推理成本"
        XCTAssertTrue(store.deepDives.isEmpty)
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
