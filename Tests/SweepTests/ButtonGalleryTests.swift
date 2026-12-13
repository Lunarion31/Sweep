import XCTest
import SwiftUI
@testable import SweepApp

/// Renders every button role, size and state. Run with SWEEP_PREVIEW_DIR set to look at it.
final class ButtonGalleryTests: XCTestCase {
    @MainActor func testGallery() throws {
        guard let dir = ProcessInfo.processInfo.environment["SWEEP_PREVIEW_DIR"] else { throw XCTSkip("preview only") }
        for font in ["SpaceGrotesk.ttf", "JetBrainsMono.ttf"] {
            CTFontManagerRegisterFontsForURL(URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                .appendingPathComponent("../../Fonts/" + font).standardized as CFURL, .process, nil)
        }
        for name in ["buttons"] {
            let gallery = VStack(alignment: .leading, spacing: 14) {
                ForEach([SweepSize.small, .regular, .large], id: \.self) { size in
                    HStack(spacing: 10) {
                        Button("Install and Relaunch") {}.buttonStyle(.sweep(.primary, size: size))
                        Button("Rescan", systemImage: "arrow.clockwise") {}.buttonStyle(.sweep(size: size))
                        Button("Move to Trash", systemImage: "trash") {}.buttonStyle(.sweep(.destructive, size: size))
                        Button("Back", systemImage: "arrow.left") {}.buttonStyle(.sweep(.icon, size: size))
                        Button("Show less") {}.buttonStyle(.sweep(.plain, size: size)).foregroundStyle(Theme.accent)
                    }
                }
                HStack(spacing: 10) {
                    Button("Disabled") {}.buttonStyle(.sweep(.primary)).disabled(true)
                    Button("Disabled", systemImage: "plus") {}.buttonStyle(.sweep()).disabled(true)
                    Button("Checking") {}.buttonStyle(.sweep(loading: true))
                    Button("Keep", systemImage: "checkmark.circle.fill") {}.buttonStyle(.sweep(size: .small, selected: true))
                    Button("Loading", systemImage: "xmark") {}.buttonStyle(.sweep(.icon, loading: true))
                }
                HStack(spacing: 10) {
                    HoldFace(title: "Hold to move to Trash", permanent: false, duration: 1.5, width: 260, phase: .idle)
                    HoldFace(title: "Hold", permanent: true, duration: 1.5, width: 200, phase: .pressing(0.8))
                    Button("Review before Trash", systemImage: "sparkle.magnifyingglass") {}.buttonStyle(.sweep(.primary, size: .large))
                }
            }
            .padding(24).background(Theme.bg).environment(\.colorScheme, .dark)
            let r = ImageRenderer(content: gallery); r.scale = 2
            let png = NSBitmapImageRep(cgImage: try XCTUnwrap(r.cgImage)).representation(using: .png, properties: [:])!
            try png.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
        }
    }
}
