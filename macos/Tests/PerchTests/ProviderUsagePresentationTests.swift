import XCTest
import PerchCore
@testable import Perch

final class ProviderUsagePresentationTests: XCTestCase {
    func testProviderRemainingQuotaConvertsToExistingUsedWindowsInDurationOrder() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let weeklyReset = now.addingTimeInterval(7 * 86400)
        let shortReset = now.addingTimeInterval(3600)
        let windows = ProviderUsagePresentation.windows(usage([
            .init(label: "Gemini Models · 每周", remainingPercent: 96.8, resetsAt: weeklyReset),
            .init(label: "Gemini Models · 5 小时", remainingPercent: 96.6, resetsAt: shortReset)
        ]))
        XCTAssertEqual(windows.map(\.minutes), [300, 10080])
        XCTAssertEqual(windows.map(\.label), ["5h", "周"])
        XCTAssertEqual(windows[0].usedPercent, 3.4, accuracy: 0.000001)
        XCTAssertEqual(windows[1].usedPercent, 3.2, accuracy: 0.000001)
        XCTAssertEqual(windows.map(\.resetsAt), [shortReset, weeklyReset])
        XCTAssertFalse(windows[0].hasReset(now: now))
        XCTAssertTrue(windows[0].hasReset(now: shortReset))
    }

    func testSeparatePoolsNameEveryWindowAndKeepTheMainPoolFirst() {
        let windows = ProviderUsagePresentation.windows(usage([
            .init(label: "Argon · 每周", remainingPercent: 98),
            .init(label: "Argon · 5 小时", remainingPercent: 21),
            .init(label: "Gemini Models · 每周", remainingPercent: 96),
            .init(label: "Gemini Models · 5 小时", remainingPercent: 100)
        ]))
        XCTAssertEqual(windows.map(\.label), ["Gemini 5h", "Gemini 周", "Argon 5h", "Argon 周"])
        XCTAssertEqual(windows.map(\.usedPercent), [0, 4, 79, 2])
        let display = QuotaDisplay(value: .windows(windows), observedAt: nil, cached: false, liveFailure: nil)
        XCTAssertEqual(QuotaCell.cells(windows, for: display).map(\.title),
                       ["Gemini · 5h", "Gemini · 每周", "Argon · 5h", "Argon · 每周"])
    }

    func testUnknownModelDurationIsNotInventedAndTimeWindowsDoNotDuplicateAsSummaryRows() {
        let sample = usage([
            .init(label: "Gemini Models · 每周", remainingPercent: 100),
            .init(label: "Gemini Models · 5 小时", remainingPercent: 0),
            .init(label: "gemini-model", remainingPercent: 70)
        ])
        XCTAssertEqual(ProviderUsagePresentation.windows(sample).map(\.usedPercent), [100, 0])
        XCTAssertEqual(ProviderUsagePresentation.rows(sample), [.init(label: "gemini-model", value: "剩余 70%", unit: nil)])
    }

    func testAClaudeCacheGapIsDifferentFromAnExpiredOrEmptyWindow() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let week = QuotaWindow(minutes: 10080, usedPercent: 100, resetsAt: now.addingTimeInterval(30))
        let cache = QuotaDisplay(value: .windows([week]), observedAt: now, cached: true, liveFailure: nil, isClaude: true)
        let cells = QuotaCell.cells([week], for: cache)
        XCTAssertEqual(cells.map(\.title), ["5 小时", "每周"])
        XCTAssertNil(cells[0].window)
        XCTAssertNil(cells[0].remaining(at: now))
        XCTAssertEqual(cells[1].remaining(at: now), 0)
        XCTAssertNil(cells[1].remaining(at: now.addingTimeInterval(30)))
        let other = QuotaDisplay(value: .windows([week]), observedAt: now, cached: true, liveFailure: nil)
        XCTAssertEqual(QuotaCell.cells([week], for: other).map(\.title), ["每周"])
    }

    func testExpirySchedulesTheLastResetEvenWhenThePanelStaysOpen() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let first = now.addingTimeInterval(4)
        let last = now.addingTimeInterval(17)
        let schedule = QuotaSchedule(resets: [last, now.addingTimeInterval(-2), first, last])
        XCTAssertEqual(Array(schedule.entries(from: now, mode: .normal).prefix(4)), [now, first, last, .distantFuture])
        let expired = last.addingTimeInterval(1)
        XCTAssertEqual(Array(schedule.entries(from: expired, mode: .normal).prefix(2)), [expired])
        let fixed = QuotaSchedule(resets: [now.addingTimeInterval(2 * 86400)])
        XCTAssertEqual(Array(fixed.entries(from: now, mode: .normal).prefix(2)), [now, now.addingTimeInterval(86401)])
    }

    func testUnrecognizedExpiredWindowCannotLeakThroughRowOrHover() {
        let sample = usage([
            .init(label: "Gemini Models · 特别周期", remainingPercent: 61, resetsAt: .distantPast),
            .init(label: "Argon · 每周", remainingPercent: 48, resetsAt: .distantPast),
            .init(label: "附加项", remainingPercent: 20, resetsAt: .distantFuture)
        ])
        XCTAssertEqual(ProviderUsagePresentation.rows(sample).map(\.value), ["已重置", "剩余 20%"])
        let details = ProviderUsagePresentation.details(sample)
        XCTAssertFalse(details.contains("61.0%"))
        XCTAssertFalse(details.contains("48.0%"))
        XCTAssertTrue(details.contains("剩余 20.0%"))
        let empty = usage([.init(label: "附加项", remainingPercent: 0)])
        XCTAssertTrue(ProviderUsagePresentation.rows(empty).first?.lowRemaining == true)
    }

    func testRemainingQuotaDistinguishesVeryLowFromEmpty() {
        XCTAssertEqual([0, 0.3, 7, 99.7, 100].map(QuotaFormat.percent), ["0%", "<1%", "7%", ">99%", "100%"])
    }

    func testProviderFailureUsesExistingCacheFreshnessWithoutChangingObservedTime() {
        let sample = usage([.init(label: "Gemini Models · 每周", remainingPercent: 96.8)])
        let fresh = ProviderUsagePresentation.display(usage: sample, error: nil)
        XCTAssertFalse(fresh.cached)
        XCTAssertFalse(fresh.liveFailed)
        let stale = ProviderUsagePresentation.display(usage: sample, error: "Fixture connection failure")
        XCTAssertTrue(stale.cached)
        XCTAssertEqual(stale.liveFailure, "Fixture connection failure")
        XCTAssertEqual(stale.observedAt, sample.observedAt)
        XCTAssertEqual(stale.value, fresh.value)
        XCTAssertFalse(stale.isClaude)
        let failedWithoutData = ProviderUsagePresentation.display(usage: nil, error: "Fixture failure")
        XCTAssertNil(failedWithoutData.value)
        XCTAssertNil(failedWithoutData.observedAt)
        XCTAssertTrue(failedWithoutData.liveFailed)
    }

    func testPaidAndGrantedBalancesUseDecimalSumAndHideUnusedCurrencies() {
        let rows = ProviderUsagePresentation.rows(usage([
            .init(label: "充值余额", value: "USD 0"),
            .init(label: "充值余额", value: "CNY 42.99"),
            .init(label: "赠送余额", value: "CNY 0.2")
        ]))
        XCTAssertEqual(rows, [.init(label: "余额", value: "43.19", unit: "CNY")])
    }

    func testAPITotalDoesNotDoubleCountPaidAndGrantedBreakdown() {
        let rows = ProviderUsagePresentation.rows(usage([
            .init(label: "API 余额", value: "CNY 43.19"),
            .init(label: "充值余额", value: "CNY 42.99"),
            .init(label: "赠送余额", value: "CNY 0.2"),
            .init(label: "API 余额", value: "USD 1.25")
        ]))
        XCTAssertEqual(rows, [.init(label: "余额", value: "43.19", unit: "CNY"), .init(label: "余额", value: "1.25", unit: "USD")])
    }

    func testZeroBalancesRemainVisibleAndMalformedMoneyIsNotInvented() {
        XCTAssertEqual(ProviderUsagePresentation.rows(usage([
            .init(label: "充值余额", value: "CNY 0"), .init(label: "赠送余额", value: "USD 0")
        ])), [.init(label: "余额", value: "0.00", unit: "CNY"), .init(label: "余额", value: "0.00", unit: "USD")])
        XCTAssertEqual(ProviderUsagePresentation.rows(usage([
            .init(label: "API 余额", value: "CNY 12oops")
        ])), [.init(label: "API 余额", value: "CNY 12oops", unit: nil)])
    }

    func testBalanceDetailsPreserveExactComponentsAndNeverBecomePercentageWindows() {
        let sample = usage([
            .init(label: "充值余额", value: "CNY 42.991234"),
            .init(label: "赠送余额", value: "CNY 0.2")
        ])
        XCTAssertTrue(ProviderUsagePresentation.windows(sample).isEmpty)
        let details = ProviderUsagePresentation.details(sample)
        XCTAssertTrue(details.contains("充值余额：CNY 42.991234"))
        XCTAssertTrue(details.contains("赠送余额：CNY 0.2"))
        XCTAssertTrue(details.contains("Fixture details"))
        XCTAssertTrue(details.contains("记录时间："))
    }

    private func usage(_ metrics: [ProviderUsageMetric]) -> ProviderUsage {
        .init(metrics: metrics, summary: "Fixture details", observedAt: Date(timeIntervalSince1970: 100), authenticationVerified: true)
    }
}
