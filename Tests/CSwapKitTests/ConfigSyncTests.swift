import Foundation
import Testing
@testable import CSwapKit

/// What `sync` does to a seat's `.claude.json`.
struct ConfigSyncTests {
    let home: TestHome
    let store: SeatStore
    let seat: Seat

    init() throws {
        home = try TestHome()
        store = home.store
        seat = try store.create(slug: "work")
    }

    private func sync(main: [String: Any], seat own: [String: Any]? = nil) throws -> NSDictionary {
        try home.writeJSON(main, to: ".claude.json")
        if let own { try home.writeJSON(own, to: ".cswap/work/.claude.json") }
        _ = try store.sync(seat)
        return try home.json(".cswap/work/.claude.json")
    }

    private func project(_ config: NSDictionary) -> NSDictionary? {
        (config["projects"] as? NSDictionary)?["/p"] as? NSDictionary
    }

    @Test func seatKeepsWhatItSetItself() throws {
        let result = try sync(
            main: ["mcpServers": ["db": ["url": "main"], "new": ["url": "n"]], "claudeInChromeDefaultEnabled": true,
                   "projects": ["/p": ["hasTrustDialogAccepted": false, "allowedTools": [String]()]]],
            seat: ["oauthAccount": ["emailAddress": "a@example.com"], "mcpServers": ["db": ["url": "own"]],
                   "claudeInChromeDefaultEnabled": false,
                   "projects": ["/p": ["hasTrustDialogAccepted": true, "allowedTools": ["Bash"]]]]
        )
        #expect(result["mcpServers"] as? NSDictionary == ["db": ["url": "own"], "new": ["url": "n"]])
        #expect(result["claudeInChromeDefaultEnabled"] as? Bool == false)
        #expect(project(result) == ["hasTrustDialogAccepted": true, "allowedTools": ["Bash"]])
        #expect(result["oauthAccount"] as? NSDictionary == ["emailAddress": "a@example.com"])
    }

    @Test func laterGrantInMainReachesASeatThatDecidedNothing() throws {
        let own: [String: Any] = ["projects": ["/p": ["hasTrustDialogAccepted": false, "allowedTools": [String]()]]]
        _ = try sync(main: ["projects": ["/p": ["hasTrustDialogAccepted": false]]], seat: own)
        let result = try sync(main: ["projects": ["/p": ["hasTrustDialogAccepted": true, "allowedTools": ["Bash"]]]])
        #expect(project(result) == ["hasTrustDialogAccepted": true, "allowedTools": ["Bash"]])
    }

    @Test func copiedValueFollowsMain() throws {
        _ = try sync(main: ["mcpServers": ["db": ["url": "old"]]], seat: ["mcpServers": ["db": ["url": "old"]]])
        let result = try sync(main: ["mcpServers": ["db": ["url": "new"]]])
        #expect(result["mcpServers"] as? NSDictionary == ["db": ["url": "new"]])
    }

    @Test func revokedInTheSeatStaysRevoked() throws {
        let main: [String: Any] = ["projects": ["/p": ["allowedTools": ["Bash"], "enabledMcpjsonServers": ["db"]]]]
        _ = try sync(main: main, seat: [:])
        let result = try sync(main: main, seat: ["projects": ["/p": [
            "allowedTools": [String](), "enabledMcpjsonServers": [String](), "disabledMcpjsonServers": ["db"],
        ]]])
        #expect(project(result) == ["allowedTools": [String](), "enabledMcpjsonServers": [String](), "disabledMcpjsonServers": ["db"]])
    }

    @Test func serverTurnedOffInTheSeatIsNotEnabledByMain() throws {
        let result = try sync(
            main: ["projects": ["/p": ["enabledMcpjsonServers": ["db"]]]],
            seat: ["projects": ["/p": ["disabledMcpjsonServers": ["db"]]]]
        )
        #expect(project(result) == ["disabledMcpjsonServers": ["db"]])
    }

    @Test func unreadableSeatConfigIsLeftAlone() throws {
        try home.writeJSON(["mcpServers": ["db": ["url": "x"]]], to: ".claude.json")
        try home.write("{\"oauthAccount\":", to: ".cswap/work/.claude.json")
        #expect(try !store.sync(seat).updatedConfig)
        #expect(try home.text(".cswap/work/.claude.json") == "{\"oauthAccount\":")
    }

    @Test func nothingIsRewrittenWithoutAChange() throws {
        _ = try sync(main: ["mcpServers": ["db": ["url": "x"]]], seat: [:])
        #expect(try !store.sync(seat).updatedConfig)
    }

    @Test func recordHoldsNoValues() throws {
        _ = try sync(main: ["mcpServers": ["db": ["env": ["TOKEN": "s3cret"]]]], seat: [:])
        #expect(try !home.text(".cswap/work/.cswap-sync.json").contains("s3cret"))
    }
}
