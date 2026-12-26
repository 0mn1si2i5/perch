import AppKit
import SwiftUI
import PerchCore
import XCTest
@testable import Perch

final class PanelRowTests: XCTestCase {
    @MainActor
    func testTightRowsKeepShortTitlesCompactAndBoundLongTitles() throws {
        _ = NSApplication.shared
        func size(_ title: String, status: TaskStatus = .waiting) -> NSSize {
            let task = CodexTask(id: "example", title: title, status: status, turnID: "turn",
                                 updatedAt: Date().addingTimeInterval(-720), source: "test")
            let row = SessionRow(kind: .codex(task))
            // 304 pt column, minus account and session padding on both edges.
            return NSHostingView(rootView: SessionSummary(row: row).frame(width: 290)).fittingSize
        }
        let short = size("检查导出")
        let regular = size("补齐多语言界面的空状态和键盘导航")
        let long = size(String(repeating: "核对每个语言的键盘操作和空状态", count: 8))
        XCTAssertEqual(short.width, 290, accuracy: 1)
        XCTAssertLessThanOrEqual(short.height, 29)
        XCTAssertEqual(regular.height, short.height, accuracy: 1)
        XCTAssertGreaterThan(long.height, short.height)
        XCTAssertLessThanOrEqual(long.height, short.height + 10)
        XCTAssertLessThanOrEqual(long.height, 40)
        XCTAssertEqual(size("检查导出", status: .completed), short)
    }

    @MainActor
    func testRowActivatesOnceForClickReturnAndSpace() async throws {
        _ = NSApplication.shared
        var calls = 0
        let view = NSHostingView(rootView: Text("查看示例任务")
            .frame(width: 304, height: 26, alignment: .leading)
            .contentShape(Rectangle())
            .modifier(PanelRow { calls += 1 })
            .draggable("sample"))
        let frame = NSRect(x: -32000, y: -32000, width: 304, height: 26)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        defer { window.orderOut(nil) }
        window.orderFront(nil)
        view.layoutSubtreeIfNeeded()
        window.recalculateKeyViewLoop()
        window.selectNextKeyView(nil)
        try await Task.sleep(for: .milliseconds(60))
        let point = NSPoint(x: 230, y: 12)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 1, clickCount: 1, pressure: 1))
            window.sendEvent(event)
        }
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(calls, 1, "Clicking whitespace should open the row")
        for (code, key) in [(36, "\r"), (49, " ")] {
            let before = calls
            for (type, repeatKey) in [(NSEvent.EventType.keyDown, false), (.keyDown, true), (.keyUp, false)] {
                let event = try XCTUnwrap(NSEvent.keyEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    characters: key, charactersIgnoringModifiers: key, isARepeat: repeatKey, keyCode: UInt16(code)))
                window.sendEvent(event)
            }
            XCTAssertEqual(calls, before + 1, "Key code \(code) should activate only on key down")
        }
    }
}
