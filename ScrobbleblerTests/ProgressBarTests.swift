import SwiftUI
import XCTest
@testable import Scroblebler

final class ProgressBarTests: XCTestCase {
    @MainActor
    func testReopeningShowsCurrentProgressOnFirstFrame() throws {
        _ = NSApplication.shared
        let bounds = NSRect(x: 0, y: 0, width: 100, height: 8)
        let window = NSWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }

        func bar(_ value: Double) -> ProgressBar {
            ProgressBar(value: value, maxValue: 100, backgroundColor: .clear, foregroundColor: .black)
        }
        let view = NSHostingView(rootView: bar(20))
        window.contentView = view
        func filledFraction() throws -> Double {
            view.layoutSubtreeIfNeeded()
            let frame = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: bounds))
            view.cacheDisplay(in: bounds, to: frame)
            let filled = (0..<frame.pixelsWide).filter { x in
                (frame.colorAt(x: x, y: frame.pixelsHigh / 2)?.alphaComponent ?? 0) > 0.5
            }
            return Double(filled.count) / Double(frame.pixelsWide)
        }

        XCTAssertEqual(try filledFraction(), 0.2, accuracy: 0.01)
        // A quick close can leave the popover's hosting view alive while playback advances.
        NotificationCenter.default.post(name: .init("ScrobleblerWillHide"), object: nil)
        RunLoop.main.run(until: Date().addingTimeInterval(1.1))
        view.rootView = bar(70)
        NotificationCenter.default.post(name: .init("ScrobleblerDidShow"), object: nil)
        XCTAssertEqual(try filledFraction(), 0.7, accuracy: 0.01)
    }
}
