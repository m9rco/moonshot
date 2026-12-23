import UserNotifications
import XCTest
@testable import Moonshot

@MainActor
final class MagpieTests: XCTestCase {
    func testConnectInviteParsesValidLinksAndRejectsMalformedOnes() throws {
        let valid = "moonshot://magpie/connect?url=https%3A%2F%2Fcenter.example.com%2Fmagpie-api%2F&key=sk-magpie-sample-1234567890&name=Main%20Magpie&mtls=1"
        let invite = try XCTUnwrap(MagpieConnectInvite.parse(valid))
        XCTAssertEqual(invite.name, "Main Magpie")
        XCTAssertEqual(invite.baseURL, "https://center.example.com/magpie-api")
        XCTAssertEqual(invite.host, "center.example.com")
        XCTAssertTrue(invite.useMTLS)
        XCTAssertEqual(invite.fallbackPort, 8443)
        XCTAssertTrue(invite.maskedKey.contains("…"))

        let lan = try XCTUnwrap(MagpieConnectInvite.parse("magpie://connect?url=http%3A%2F%2F192.168.1.20%3A3425&key=sk-magpie-lan-abcdef12&mtls=0"))
        XCTAssertFalse(lan.useMTLS)
        XCTAssertNil(lan.fallbackPort)
        XCTAssertEqual(lan.name, "192.168.1.20")

        // Reject missing/short keys, embedded credentials, duplicate params, bad schemes, bad ports.
        for bad in [
            "moonshot://magpie/connect?url=https%3A%2F%2Fcenter.example.com&key=short",
            "moonshot://magpie/connect?url=ftp%3A%2F%2Fcenter.example.com&key=sk-magpie-12345678",
            "moonshot://magpie/connect?url=https%3A%2F%2Fuser%3Apass%40center.example.com&key=sk-magpie-12345678",
            "moonshot://magpie/connect?url=https%3A%2F%2Fcenter.example.com&key=sk-magpie-12345678&key=other",
            "moonshot://magpie/connect?url=https%3A%2F%2Fcenter.example.com&key=sk-magpie-12345678&alt_port=99999",
            "moonshot://magpie/unknown?url=https%3A%2F%2Fcenter.example.com&key=sk-magpie-12345678",
        ] {
            XCTAssertNil(MagpieConnectInvite.parse(bad), "Expected nil for \(bad)")
        }
    }

    func testRouterRoutesMagpieInviteWithoutLeakingSecretOnFailure() throws {
        let router = MoonshotRouter()
        let appStore = AppStore(prepareDevice: false)
        let links = ClientImportLinks()
        let magpie = MagpieStore(loadSaved: false)

        let good = try XCTUnwrap(URL(string: "moonshot://magpie/connect?url=https%3A%2F%2Fcenter.example.com%2Fmagpie-api&key=sk-magpie-secret-987654321&name=Relay"))
        router.route(good, redlander: appStore, bluelanderLinks: links, magpie: magpie)
        XCTAssertEqual(router.selectedTab, .magpie)
        XCTAssertEqual(magpie.incomingInvite?.name, "Relay")
        XCTAssertEqual(magpie.incomingInvite?.baseURL, "https://center.example.com/magpie-api")

        router.selectedTab = .hub
        router.bannerMessage = nil
        let bad = try XCTUnwrap(URL(string: "moonshot://magpie/connect?url=ftp%3A%2F%2Fexample.com&key=supersecretkey1234"))
        router.route(bad, redlander: appStore, bluelanderLinks: links, magpie: magpie)
        XCTAssertEqual(router.selectedTab, .hub)
        XCTAssertFalse(try XCTUnwrap(router.bannerMessage).contains("supersecretkey1234"))
    }

    func testCandidateURLsAddPort8443FallbackForHTTPS443Only() {
        let https443 = MagpieGatewayProfile(name: "Relay", baseURL: "https://center.example.com/magpie-api", useMTLS: true, fallbackPort: 8443)
        XCTAssertEqual(
            MagpieClient.candidateURLs(for: https443, path: "/v1/magpie/quotas").map(\.absoluteString),
            [
                "https://center.example.com/magpie-api/v1/magpie/quotas",
                "https://center.example.com:8443/magpie-api/v1/magpie/quotas",
            ]
        )

        let lan = MagpieGatewayProfile(name: "LAN", baseURL: "http://192.168.1.20:3425", useMTLS: false, fallbackPort: nil)
        XCTAssertEqual(
            MagpieClient.candidateURLs(for: lan, path: "/v1/magpie/quotas").map(\.absoluteString),
            ["http://192.168.1.20:3425/v1/magpie/quotas"]
        )
    }

    func testDecodesLiveMagpiePayloadsAccurately() throws {
        let providersJSON = #"""
        {
          "providers": [
            {
              "id": "demo-provider",
              "name": "Demo Provider",
              "host": "api.example.com",
              "chat": "https://api.example.com/v1",
              "ready": true,
              "off": false,
              "speaks": ["chat"],
              "exposed": 24,
              "models": [{"id": "demo-flash", "name": "Demo Flash", "on": true}],
              "key": {"set": true, "masked": "sk-d…0001"},
              "keyList": [{"id": "demo0001", "masked": "sk-d…0001", "active": true, "on": true}]
            }
          ],
          "plugins": [
            {"id": "workbuddy", "name": "WorkBuddy", "spec": "@magpie-community/opencode-workbuddy-auth@latest", "signedIn": false, "models": 17}
          ],
          "gateway": {"url": "http://127.0.0.1:3425", "lan": false, "running": true, "models": 49}
        }
        """#
        let providersResp = try JSONDecoder().decode(MagpieProvidersResponse.self, from: Data(providersJSON.utf8))
        XCTAssertEqual(providersResp.providers.count, 1)
        XCTAssertEqual(providersResp.providers[0].name, "Demo Provider")
        XCTAssertEqual(providersResp.providers[0].exposed, 24)
        XCTAssertEqual(providersResp.providers[0].totalModels, 1)
        XCTAssertEqual(providersResp.plugins.first?.id, "workbuddy")
        XCTAssertEqual(providersResp.gateway?.models, 49)

        let quotasJSON = #"""
        {
          "data": [
            {
              "provider": "codex",
              "name": "ChatGPT",
              "kind": "subscription",
              "user": "me@example.com",
              "plan": "pro",
              "pin": "codex/acct-1",
              "last": true,
              "windows": [
                {"name": "5 hours", "used": 38, "remaining": 62, "resetsAt": "2026-12-21T15:00:00Z"}
              ]
            }
          ]
        }
        """#
        let quotasResp = try JSONDecoder().decode(MagpieQuotaListResponse.self, from: Data(quotasJSON.utf8))
        XCTAssertEqual(quotasResp.data.count, 1)
        XCTAssertEqual(quotasResp.data[0].lowestRemainingPct, 62)
        XCTAssertEqual(quotasResp.data[0].windows[0].usedFraction, 0.38, accuracy: 0.001)

        let keysJSON = #"""
        {
          "keys": [
            {
              "id": "demo-key-id-0001",
              "name": "Moonshot",
              "masked": "sk-magpie-…0001",
              "quotas": true,
              "admin": "any",
              "spend": {"today": {"calls": 3, "tokens": 1200, "cost": 0.02}, "month": {"calls": 10, "tokens": 5000, "cost": 0.1}}
            }
          ]
        }
        """#
        let keysResp = try JSONDecoder().decode(MagpieGatewayKeysResponse.self, from: Data(keysJSON.utf8))
        XCTAssertEqual(keysResp.keys.count, 1)
        XCTAssertTrue(keysResp.keys[0].isAdmin)
        XCTAssertEqual(keysResp.keys[0].spendTodayCalls, 3)

        let groupsJSON = #"""
        {
          "groups": [
            {
              "id": "auto-minimax-m4",
              "name": "MiniMax-M4",
              "ref": "auto/minimax-m4",
              "members": ["demo-provider/minimax-m4", "relay-b/MiniMax-M4"],
              "auto": true,
              "ready": true
            }
          ]
        }
        """#
        let groupsResp = try JSONDecoder().decode(MagpieRoutingGroupsResponse.self, from: Data(groupsJSON.utf8))
        XCTAssertEqual(groupsResp.groups.first?.ref, "auto/minimax-m4")
        XCTAssertEqual(groupsResp.groups.first?.members.count, 2)
    }

    func testFormattingAndWorkbenchSummary() {
        XCTAssertEqual(MagpieFormat.tokens(950), "950")
        XCTAssertEqual(MagpieFormat.tokens(12_400), "12.4K")
        XCTAssertEqual(MagpieFormat.tokens(2_500_000), "2.5M")
        XCTAssertEqual(MagpieFormat.usd(0), "$0.00")
        XCTAssertEqual(MagpieFormat.usd(0.0042), "$0.0042")
        XCTAssertEqual(MagpieFormat.usd(1.25), "$1.25")
        XCTAssertEqual(MagpieFormat.currency(12.5, code: "CNY"), "¥12.50")
        XCTAssertEqual(MagpieFormat.latency(615), "615ms")
        XCTAssertEqual(MagpieFormat.latency(4514), "4.5s")

        let store = MagpieStore(loadSaved: false)
        XCTAssertTrue(store.workbenchSummary.contains("Magpie"))
    }

    func testQuotaSummaryCondensesPooledAndCreditPoolCards() throws {
        let json = #"""
        {
          "data": [
            {
              "provider": "workbuddy",
              "name": "WorkBuddy",
              "kind": "subscription",
              "plan": "Pro",
              "user": "demo-user",
              "windows": [
                {"name": "Credits", "used": 2.33, "remaining": 97.67, "amount": 466.61, "limit": 20000, "aside": true},
                {"name": "Extra credits", "used": 33.92, "remaining": 66.08, "amount": 15500, "limit": 45700, "aside": true},
                {"name": "Total credits", "used": 24.30, "remaining": 75.70, "amount": 15966.61, "limit": 65700}
              ]
            },
            {
              "provider": "sg/agy-tui",
              "name": "Antigravity (agy TUI) · SG Magpie",
              "kind": "subscription",
              "plan": "Google AI Ultra",
              "user": "ultra@example.com",
              "from": "SG Magpie",
              "windows": [
                {"name": "Claude & GPT · Claude Opus 5.5", "used": 100, "remaining": 0, "pool": "Claude & GPT"},
                {"name": "Gemini · Gemini Carbon", "used": 13.5, "remaining": 86.5, "pool": "Gemini"},
                {"name": "Gemini · Gemini Neon", "used": 13.5, "remaining": 86.5, "pool": "Gemini"},
                {"name": "Gemini · 7 days", "used": 12.9, "remaining": 87.1, "pool": "Gemini", "aside": true},
                {"name": "Gemini · 5 hours", "used": 13.5, "remaining": 86.5, "pool": "Gemini", "aside": true},
                {"name": "Claude & GPT · 7 days", "used": 100, "remaining": 0, "pool": "Claude & GPT", "aside": true}
              ]
            },
            {
              "provider": "relay-x",
              "name": "Relay X",
              "kind": "balance",
              "windows": [],
              "error": "unlimited key has no balance endpoint"
            }
          ]
        }
        """#

        let resp = try JSONDecoder().decode(MagpieQuotaListResponse.self, from: Data(json.utf8))
        XCTAssertEqual(resp.data.count, 3)

        // 1. WorkBuddy -> creditPool layout
        let wb = resp.data[0]
        XCTAssertTrue(wb.hasLiveQuota)
        XCTAssertEqual(wb.serviceDisplayName, "WorkBuddy")
        XCTAssertEqual(wb.shortPlanBadge, "Pro")
        XCTAssertEqual(wb.workbenchHeadlinePct, 76)
        if case let .creditPool(primary, breakdown) = wb.summaryLayout {
            XCTAssertEqual(primary.shortLabel, "总积分")
            XCTAssertEqual(MagpieFormat.remainingCredits(primary), "49.7K / 65.7K")
            XCTAssertEqual(breakdown.map(\.shortLabel), ["基础积分", "附加积分"])
        } else {
            XCTFail("Expected .creditPool layout for WorkBuddy")
        }

        // 2. Antigravity -> pooled layout (Gemini 5h/7d + Claude & GPT 7d, model details tucked away)
        let agy = resp.data[1]
        XCTAssertTrue(agy.hasLiveQuota)
        XCTAssertEqual(agy.serviceDisplayName, "Antigravity")
        XCTAssertEqual(agy.nodeBadge, "SG")
        XCTAssertEqual(agy.shortPlanBadge, "Ultra")
        XCTAssertEqual(agy.workbenchHeadlinePct, 87)
        XCTAssertTrue(agy.hasExhaustedWindow)
        if case let .pooled(pools) = agy.summaryLayout {
            XCTAssertEqual(pools.map(\.poolName), ["Gemini", "Claude & GPT"])
            XCTAssertEqual(pools[0].meters.map(\.shortLabel), ["5 小时", "7 天"])
            XCTAssertEqual(pools[0].detailWindows.count, 2)
            XCTAssertEqual(pools[1].meters.map(\.shortLabel), ["7 天"])
            XCTAssertEqual(pools[1].detailWindows.count, 1)
        } else {
            XCTFail("Expected .pooled layout for Antigravity")
        }

        // 3. Error-only balance relay -> separated from live quota cards
        let relay = resp.data[2]
        XCTAssertFalse(relay.hasLiveQuota)

        // 4. Workbench chips reflect live quotas without false 0% headline
        let store = MagpieStore(loadSaved: false)
        store.snapshot.quotas = resp.data
        let chips = store.workbenchQuotaChips
        XCTAssertEqual(chips.count, 2)
        XCTAssertEqual(chips[0].label, "WorkBuddy")
        XCTAssertEqual(chips[0].percent, 76)
        XCTAssertFalse(chips[0].hasWarning)
        XCTAssertEqual(chips[0].brand, .workbuddy)
        XCTAssertEqual(chips[1].label, "AGY Ultra")
        XCTAssertEqual(chips[1].percent, 87)
        XCTAssertTrue(chips[1].hasWarning)
        XCTAssertEqual(chips[1].brand, .antigravity)

        XCTAssertEqual(MagpieQuotaStyle.agentBrand(provider: "codex", name: "ChatGPT"), .codex)
        XCTAssertEqual(MagpieQuotaStyle.agentBrand(provider: "codebuddy", name: "CodeBuddy"), .codebuddy)
        XCTAssertNil(MagpieQuotaStyle.agentBrand(provider: "openlux", name: "OpenLux"))
    }

    func testActionableUnsignedPluginsSuppressSiblingEditionWhenSignedIn() throws {
        let pluginsJSON = #"""
        {
          "providers": [],
          "plugins": [
            {"id": "workbuddy-ai", "name": "WorkBuddy AI", "spec": "@magpie-community/opencode-workbuddy-auth@latest", "signedIn": false, "models": 18},
            {"id": "workbuddy", "name": "WorkBuddy", "spec": "@magpie-community/opencode-workbuddy-auth@latest", "signedIn": true, "models": 27},
            {"id": "other-plugin", "name": "Other Plugin", "spec": "@magpie-community/other@latest", "signedIn": false, "models": 5}
          ]
        }
        """#
        let resp = try JSONDecoder().decode(MagpieProvidersResponse.self, from: Data(pluginsJSON.utf8))
        var snap = MagpieDashboardSnapshot()
        snap.plugins = resp.plugins
        XCTAssertEqual(snap.actionableUnsignedPlugins.map(\.id), ["other-plugin"])
        XCTAssertEqual(snap.optionalSiblingPlugins.map(\.id), ["workbuddy-ai"])
    }

    func testResetPaceAndBurnPriorityQueueRankAndFormatAccurately() throws {
        let now = try XCTUnwrap(MagpieISOParser.parse("2026-12-22T01:00:00+08:00"))

        // 5h window with 60% remaining and 2h left -> top sprint urgency
        let shortEntry = MagpieQuotaEntry(
            provider: "sg/codex",
            name: "ChatGPT · SG Magpie",
            kind: "subscription",
            user: "user@example.com",
            plan: "pro",
            from: "SG Magpie",
            windows: [
                MagpieQuotaWindow(name: "5 hours", used: 40, remaining: 60, resetsAt: "2026-12-22T03:00:00+08:00"),
                MagpieQuotaWindow(name: "7 days", used: 57, remaining: 43, resetsAt: "2026-12-27T06:00:00+08:00"),
            ]
        )

        // 7d pool with 87% remaining and 5d left (+15% surplus) vs depleted 0% pool (excluded from burn queue)
        let agyEntry = MagpieQuotaEntry(
            provider: "sg/agy-tui",
            name: "Antigravity (agy TUI) · SG Magpie",
            kind: "subscription",
            user: "user@example.com",
            plan: "Google AI Ultra",
            from: "SG Magpie",
            windows: [
                MagpieQuotaWindow(name: "Gemini · 7 days", used: 13, remaining: 87, resetsAt: "2026-12-27T01:00:00+08:00", pool: "Gemini", aside: true),
                MagpieQuotaWindow(name: "Claude & GPT · 7 days", used: 100, remaining: 0, resetsAt: "2026-12-23T01:00:00+08:00", pool: "Claude & GPT", aside: true),
            ]
        )

        // 30d WorkBuddy credit pool with 76% remaining and 21d left
        let wbEntry = MagpieQuotaEntry(
            provider: "workbuddy",
            name: "WorkBuddy",
            kind: "subscription",
            user: "Demo",
            plan: "Pro",
            windows: [
                MagpieQuotaWindow(name: "Total credits", used: 24, remaining: 76, resetsAt: "2027-01-12T01:00:00+08:00", limit: 65700, amount: 15800, unit: "credits", aside: false),
                MagpieQuotaWindow(name: "Credits", used: 3, remaining: 97, resetsAt: "2027-01-12T01:00:00+08:00", limit: 20000, amount: 500, unit: "credits", aside: true),
            ]
        )

        let byBurn = MagpieResetQueueItem.buildQueue(from: [wbEntry, agyEntry, shortEntry], sort: .burnPriority, referenceDate: now)
        // 4 eligible items (depleted 0% Claude & GPT pool is excluded)
        XCTAssertEqual(byBurn.count, 4)
        XCTAssertEqual(byBurn[0].windowLabel, "5 小时")
        XCTAssertEqual(byBurn[0].pace.urgency, .sprint)
        XCTAssertTrue(byBurn[0].pace.burnHint.contains("时均可用"))
        // AGY Gemini 87% / 5d (useFirst) ranks ahead of WorkBuddy (steady +6%), while tight ChatGPT 7d (-31%) sinks to the bottom
        XCTAssertEqual(byBurn[1].poolName, "Gemini")
        XCTAssertEqual(byBurn[2].serviceName, "WorkBuddy")
        XCTAssertTrue(byBurn[2].pace.burnHint.contains("积分"))
        XCTAssertEqual(byBurn[3].windowLabel, "7 天")
        XCTAssertEqual(byBurn[3].pace.urgency, .tight)
        XCTAssertTrue(byBurn[3].pace.burnHint.contains("建议日均 ≤"))

        let bySoonest = MagpieResetQueueItem.buildQueue(from: [wbEntry, agyEntry, shortEntry], sort: .soonestReset, referenceDate: now)
        XCTAssertEqual(bySoonest[0].windowLabel, "5 小时")
        XCTAssertEqual(bySoonest[1].poolName, "Gemini")
        XCTAssertEqual(bySoonest[2].windowLabel, "7 天")
        XCTAssertEqual(bySoonest[3].serviceName, "WorkBuddy")

        XCTAssertEqual(MagpieFormat.countdown(5 * 86400 + 5 * 3600), "5天5时")
        XCTAssertEqual(MagpieFormat.countdown(2 * 3600 + 15 * 60), "2时15分")

        // Verify TaskAlerts routes reset reminder notifications straight to Magpie
        let alerts = TaskAlerts(defaults: UserDefaults(suiteName: "magpie.reset.test.\(UUID().uuidString)")!)
        XCTAssertFalse(alerts.openMagpieRequested)
        alerts.receive(category: MagpieStore.resetNotificationCategory, action: UNNotificationDefaultActionIdentifier)
        XCTAssertTrue(alerts.openMagpieRequested)
        XCTAssertEqual(alerts.presentation(for: MagpieStore.resetNotificationCategory), [.banner, .list, .sound])
    }

    func testAccurateCapacityProjectionsAcrossDeferredAgyOutlastsWorkBuddyAndTightCodex() throws {
        let now = try XCTUnwrap(MagpieISOParser.parse("2026-12-24T01:20:00+08:00"))

        // 1. Stale deferred Antigravity reading (3 days old) must be flagged and excluded from burn-sprint queue
        let staleAgyJSON = #"""
        {
          "provider": "sg/agy-tui",
          "name": "Antigravity (agy TUI) · SG Magpie",
          "kind": "subscription",
          "plan": "Google AI Ultra",
          "user": "ultra@example.com",
          "from": "SG Magpie",
          "asOf": "2026-12-21T12:19:54+08:00",
          "readDeferred": true,
          "readWhenAsked": true,
          "windows": [
            {"name": "Gemini · 7 days", "used": 13, "remaining": 87, "resetsAt": "2026-12-26T23:50:19Z", "pool": "Gemini", "aside": true},
            {"name": "Gemini · 5 hours", "used": 0, "remaining": 100, "notReadSince": "2026-12-21T05:52:01Z", "pool": "Gemini", "aside": true}
          ]
        }
        """#
        let staleAgy = try JSONDecoder().decode(MagpieQuotaEntry.self, from: Data(staleAgyJSON.utf8))
        XCTAssertTrue(staleAgy.needsTargetedRefresh)
        XCTAssertTrue(staleAgy.isStaleReading(referenceDate: now))
        XCTAssertTrue(MagpieResetQueueItem.buildQueue(from: [staleAgy], sort: .burnPriority, referenceDate: now).isEmpty)
        let freshLabel = MagpieFormat.freshnessLabel("2026-12-21T12:19:54+08:00", deferred: true, referenceDate: now)
        XCTAssertTrue(freshLabel.isStale)
        XCTAssertTrue(freshLabel.text.contains("待刷新"))
        XCTAssertTrue(staleAgy.windows[1].isUnactivated)

        // 2. Live Antigravity: Gemini 5h=96% (4h45m left, ~0% surplus) + 7d=68% (3.27d left, +21% surplus), Claude 7d=0% + 5h=100%
        let liveAgy = MagpieQuotaEntry(
            provider: "sg/agy-tui",
            name: "Antigravity (agy TUI) · SG Magpie",
            kind: "subscription",
            user: "ultra@example.com",
            plan: "Google AI Ultra",
            from: "SG Magpie",
            readAt: "2026-12-24T01:20:01+08:00",
            windows: [
                MagpieQuotaWindow(name: "Gemini · 7 days", used: 32.4, remaining: 67.6, resetsAt: "2026-12-26T23:50:19Z", pool: "Gemini", aside: true),
                MagpieQuotaWindow(name: "Gemini · 5 hours", used: 3.8, remaining: 96.2, resetsAt: "2026-12-23T22:04:58Z", pool: "Gemini", aside: true),
                MagpieQuotaWindow(name: "Claude & GPT · 7 days", used: 100, remaining: 0, resetsAt: "2026-12-29T05:41:35Z", pool: "Claude & GPT", aside: true),
                MagpieQuotaWindow(name: "Claude & GPT · 5 hours", used: 0, remaining: 100, resetsAt: "2026-12-23T22:04:58Z", pool: "Claude & GPT", aside: true),
            ]
        )
        // Workbench headline must reflect true pool bottleneck min(96.2, 67.6) = 68%, NOT 96%
        XCTAssertEqual(liveAgy.workbenchHeadlinePct, 68)

        // 3. WorkBuddy with 30,500 non-expiring `outlasts` credits -> burn hint uses only ~19.4K expiring credits (~1.0K/day, not 2.6K/day)
        let wb = MagpieQuotaEntry(
            provider: "workbuddy",
            name: "WorkBuddy",
            kind: "subscription",
            user: "Demo",
            plan: "Pro",
            readAt: "2026-12-24T01:18:03+08:00",
            windows: [
                MagpieQuotaWindow(name: "Credits", used: 3.12, remaining: 96.88, resetsAt: "2027-01-12T05:54:02Z", limit: 20000, amount: 623.69, unit: "credits", aside: true, runsOut: 19376.31),
                MagpieQuotaWindow(name: "Extra credits", used: 33.55, remaining: 66.45, limit: 45900, amount: 15400, unit: "credits", aside: true, runsOut: 100),
                MagpieQuotaWindow(name: "Total credits", used: 24.32, remaining: 75.68, resetsAt: "2027-01-12T05:54:02Z", limit: 65900, amount: 16023.69, unit: "credits", aside: false, runsOut: 100, outlasts: 30500),
            ]
        )
        let wbTotalPace = try XCTUnwrap(wb.windows[2].resetPace(referenceDate: now))
        XCTAssertEqual(wbTotalPace.burnHint, "日均可用 992 积分")

        // 4. Tight Codex Pro (27% left, 3.2d left -> -19% tight)
        let codex = MagpieQuotaEntry(
            provider: "sg/codex",
            name: "ChatGPT · SG Magpie",
            kind: "subscription",
            user: "pro@example.com",
            plan: "pro",
            from: "SG Magpie",
            readAt: "2026-12-24T01:17:52+08:00",
            windows: [
                MagpieQuotaWindow(name: "7 days", used: 73, remaining: 27, resetsAt: "2026-12-27T05:58:56+08:00"),
            ]
        )

        let queue = MagpieResetQueueItem.buildQueue(from: [codex, liveAgy, wb], sort: .burnPriority, referenceDate: now)
        // Claude & GPT 5h must be excluded because Claude & GPT 7d is 0% exhausted!
        XCTAssertFalse(queue.contains { $0.poolName == "Claude & GPT" })
        // Gemini 5h is capped by Gemini 7d (68%) and has low surplus, so WorkBuddy sprint (+33%) and Gemini 7d (+21%) rank ABOVE Gemini 5h and tight Codex
        let wbIdx = try XCTUnwrap(queue.firstIndex { $0.serviceName == "WorkBuddy" })
        let gem7dIdx = try XCTUnwrap(queue.firstIndex { $0.poolName == "Gemini" && $0.windowLabel == "7 天" })
        let gem5hIdx = try XCTUnwrap(queue.firstIndex { $0.poolName == "Gemini" && $0.windowLabel == "5 小时" })
        let codexIdx = try XCTUnwrap(queue.firstIndex { $0.provider == "sg/codex" })
        XCTAssertLessThan(wbIdx, gem5hIdx)
        XCTAssertLessThan(gem7dIdx, gem5hIdx)
        XCTAssertLessThan(gem5hIdx, codexIdx)
        XCTAssertEqual(queue[gem5hIdx].remainingPct, 68)
        XCTAssertEqual(queue[codexIdx].pace.urgency, .tight)
        XCTAssertEqual(queue[codexIdx].pace.burnHint, "建议日均 ≤ 8%")
    }
}
