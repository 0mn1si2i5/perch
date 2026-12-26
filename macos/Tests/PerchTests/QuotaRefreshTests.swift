import XCTest
@testable import PerchCore
@testable import Perch

final class QuotaRefreshTests: XCTestCase {
    @MainActor
    func testLimitedAccountRechecksLocalIdentityWithoutAnotherQuery() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("perch-quota-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = AccountStore(root: root, agentDeskProfiles: root.appendingPathComponent("missing"), home: root.path)
        try store.load()
        let account = try store.create(name: "示例", app: .claude)
        let dir = URL(fileURLWithPath: account.profilePath)
        let config = dir.appendingPathComponent("config.json")
        try #"{"lastKnownAccountUuid":"first"}"#.write(to: config, atomically: true, encoding: .utf8)
        let stamp = Date().timeIntervalSince1970 * 1000
        let sample = #"{"samples":[{"t":\#(stamp),"org":"example","u":{"fh":30}}]}"#
        try sample.write(to: dir.appendingPathComponent("plan-usage-history.json"), atomically: true, encoding: .utf8)
        let request = expectation(description: "one query before rate limit")
        request.assertForOverFulfill = true
        let model = PerchModel(store: store, claudeQuery: { _, _ in
            request.fulfill()
            return .failure(.rateLimited(180))
        })
        model.refreshQuota(account)
        await fulfillment(of: [request], timeout: 3)
        for _ in 0..<100 where model.refreshingQuotas.contains(account.id) {
            try await Task.sleep(for: .milliseconds(15))
        }
        XCTAssertTrue(model.quotas[account.id]?.liveFailed == true)
        XCTAssertEqual(model.quotas[account.id]?.owner, "first")
        XCTAssertNotNil(model.quotas[account.id]?.value)
        try #"{"lastKnownAccountUuid":"second"}"#.write(to: config, atomically: true, encoding: .utf8)
        model.refreshQuota(account)
        XCTAssertFalse(model.refreshingQuotas.contains(account.id))
        for _ in 0..<100 where model.quotas[account.id]?.owner == "first" {
            try await Task.sleep(for: .milliseconds(15))
        }
        XCTAssertNotEqual(model.quotas[account.id]?.owner, "first")
        XCTAssertNil(model.quotas[account.id]?.value)
    }

    @MainActor
    func testLocalHistoryCannotReappearUnderAnotherLogin() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("perch-quota-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = AccountStore(root: root, agentDeskProfiles: root.appendingPathComponent("missing"), home: root.path)
        try store.load()
        let account = try store.create(name: "示例", app: .claude)
        let dir = URL(fileURLWithPath: account.profilePath)
        let config = dir.appendingPathComponent("config.json")
        let history = dir.appendingPathComponent("plan-usage-history.json")
        let model = PerchModel(store: store, claudeQuery: { _, _ in .failure(.network) })
        func refresh(_ owner: String) async throws {
            try #"{"lastKnownAccountUuid":"\#(owner)"}"#.write(to: config, atomically: true, encoding: .utf8)
            model.refreshQuota(account)
            for _ in 0..<100 where model.refreshingQuotas.contains(account.id) {
                try await Task.sleep(for: .milliseconds(15))
            }
            XCTAssertEqual(model.quotas[account.id]?.owner, owner)
        }
        func record(_ used: Int) throws {
            let stamp = Date().timeIntervalSince1970 * 1000
            try #"{"samples":[{"t":\#(stamp),"org":"fixture","u":{"fh":\#(used)}}]}"#
                .write(to: history, atomically: true, encoding: .utf8)
        }
        try record(30)
        try await refresh("first")
        XCTAssertNotNil(model.quotas[account.id]?.value)
        try await refresh("second")
        XCTAssertNil(model.quotas[account.id]?.value)
        try await refresh("second")
        XCTAssertNil(model.quotas[account.id]?.value)
        try record(78)
        try await refresh("second")
        XCTAssertEqual(model.quotas[account.id]?.value, .windows([.init(minutes: 300, usedPercent: 78, resetsAt: nil)]))
    }

    @MainActor
    func testReplyFromAReplacedLoginIsNotApplied() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("perch-quota-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = AccountStore(root: root, agentDeskProfiles: root.appendingPathComponent("missing"), home: root.path)
        try store.load()
        let account = try store.create(name: "示例", app: .claude)
        let config = URL(fileURLWithPath: account.profilePath).appendingPathComponent("config.json")
        try #"{"lastKnownAccountUuid":"first"}"#.write(to: config, atomically: true, encoding: .utf8)
        let history = config.deletingLastPathComponent().appendingPathComponent("plan-usage-history.json")
        let model = PerchModel(store: store, claudeQuery: { _, _ in
            if FileManager.default.fileExists(atPath: history.path) { return .failure(.network) }
            do {
                try #"{"lastKnownAccountUuid":"second"}"#.write(to: config, atomically: true, encoding: .utf8)
            } catch {
                XCTFail("Cannot replace fixture login")
                return .failure(.network)
            }
            let value = QuotaValue.windows([.init(minutes: 300, usedPercent: 67, resetsAt: nil)])
            return .success(.init(value: value, account: "first", organization: "example"))
        })
        model.refreshQuota(account)
        for _ in 0..<100 where model.refreshingQuotas.contains(account.id) {
            try await Task.sleep(for: .milliseconds(15))
        }
        XCTAssertFalse(model.refreshingQuotas.contains(account.id))
        XCTAssertEqual(ClaudeQuota.signedInAccount(dataDir: config.deletingLastPathComponent()), "second")
        XCTAssertNil(model.quotas[account.id]?.value)
        XCTAssertEqual(model.quotas[account.id]?.owner, "second")
        // The second login records its usage, then the first returns before
        // the next refresh. Neither live response can vouch for that history.
        let stamp = Date().timeIntervalSince1970 * 1000
        try #"{"samples":[{"t":\#(stamp),"org":"other","u":{"fh":69}}]}"#
            .write(to: history, atomically: true, encoding: .utf8)
        try #"{"lastKnownAccountUuid":"first"}"#.write(to: config, atomically: true, encoding: .utf8)
        model.refreshQuota(account)
        for _ in 0..<100 where model.refreshingQuotas.contains(account.id) {
            try await Task.sleep(for: .milliseconds(15))
        }
        XCTAssertEqual(model.quotas[account.id]?.owner, "first")
        XCTAssertNil(model.quotas[account.id]?.value)
    }
}
