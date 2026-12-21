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

        let store = MagpieStore(loadSaved: false)
        XCTAssertTrue(store.workbenchSummary.contains("Magpie"))
    }
}
