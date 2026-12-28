import AppKit
import SwiftUI

/// `--render-previews <folder>`: the menu bar icon, the panel under it and Settings drawn into one picture,
/// <folder>/preview.png (dark) and preview-light.png, plus each window in both looks, through hosting views in windows
/// that are never shown. Vibrancy needs the window server, so a flat color close to it stands in. Nothing starts: no
/// status item, no updater, no login item.
@MainActor
enum PreviewRenderer {
    static func run(into folder: URL) {
        Vibrancy.drawsFlat = true
        // The readings of this run are not the Mac's history: the running Breeze keeps that.
        HistoryRecorder.shared.recording = false
        FanController.shared.readOnly = true
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // Real readings in the panel: the controller reads, never writes here (no request without the helper and the
        // switch), and finds the sensors within two seconds.
        FanController.shared.start()
        RunLoop.main.run(until: Date().addingTimeInterval(TimeInterval(ProcessInfo.processInfo.environment["PREVIEW_WAIT"] ?? "") ?? 12))
        func save(_ shot: (image: CGImage, size: NSSize)?, _ name: String) {
            guard let shot, let data = NSBitmapImageRep(cgImage: shot.image).representation(using: .png, properties: [:]) else { return }
            try? data.write(to: folder.appendingPathComponent(name))
        }
        for (look, suffix) in [(NSAppearance.Name.aqua, "-light"), (.darkAqua, "")] {
            appearance = NSAppearance(named: look)
            NSApp.appearance = appearance
            save(snapshot(EditorWindow.makeWindow()), "editor\(suffix).png")
            save(snapshot(SensorsWindow.makeWindow()), "sensors\(suffix).png")
            AnalyticsModel.shared.load()
            RunLoop.main.run(until: Date().addingTimeInterval(1))
            save(snapshot(AnalyticsWindow.makeWindow()), "analytics\(suffix).png")
            save(snapshot(PanelView()), "panel\(suffix).png")
            composite(into: folder, name: "preview\(suffix).png", dark: look == .darkAqua)
        }
    }

    private static var appearance = NSAppearance(named: .darkAqua)

    private static func composite(into folder: URL, name: String, dark: Bool) {
        guard let panel = snapshot(PanelView()), let settings = snapshot(SettingsWindow.makeWindow()) else {
            print("failed to draw the views")
            return
        }
        let margin: CGFloat = 24, bar: CGFloat = 24, zoom: CGFloat = 4
        let left = max(panel.size.width, 160)
        let width = margin + left + margin + settings.size.width + margin
        let height = margin + max(bar + 6 + panel.size.height + margin + MenuBarIcon.canvas.height * zoom,
                                  settings.size.height) + margin
        let scale: CGFloat = 2
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(width * scale), pixelsHigh: Int(height * scale),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return }
        rep.size = NSSize(width: width, height: height)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor(white: dark ? 0.17 : 0.82, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()

        // A strip of menu bar with the icon at its real size, the panel under it.
        let top = height - margin
        let strip = NSRect(x: margin, y: top - bar, width: left, height: bar)
        NSColor(white: dark ? 0.08 : 0.96, alpha: 1).setFill()
        NSBezierPath(roundedRect: strip, xRadius: 6, yRadius: 6).fill()
        let icon = dark ? white(MenuBarIcon.image()) : MenuBarIcon.image()
        let iconRect = NSRect(x: strip.midX - MenuBarIcon.canvas.width / 2, y: strip.midY - MenuBarIcon.canvas.height / 2,
                              width: MenuBarIcon.canvas.width, height: MenuBarIcon.canvas.height)
        icon.draw(in: iconRect)
        let panelRect = NSRect(x: strip.midX - panel.size.width / 2, y: strip.minY - 6 - panel.size.height,
                               width: panel.size.width, height: panel.size.height)
        NSGraphicsContext.current?.cgContext.draw(panel.image, in: panelRect)
        // The icon with the dot of an update, four times larger.
        let large = NSSize(width: MenuBarIcon.canvas.width * zoom, height: MenuBarIcon.canvas.height * zoom)
        (dark ? white(MenuBarIcon.image(badge: true)) : MenuBarIcon.image(badge: true)).draw(in: NSRect(x: strip.midX - large.width / 2,
                                                              y: panelRect.minY - margin - large.height,
                                                              width: large.width, height: large.height))
        // Settings on the right.
        let settingsRect = NSRect(x: margin + left + margin, y: top - settings.size.height,
                                  width: settings.size.width, height: settings.size.height)
        NSGraphicsContext.current?.cgContext.draw(settings.image, in: settingsRect)
        NSGraphicsContext.restoreGraphicsState()

        let url = folder.appendingPathComponent(name)
        if let data = rep.representation(using: .png, properties: [:]), (try? data.write(to: url)) != nil {
            print("wrote \(url.path)")
        } else {
            print("failed to write \(url.path)")
        }
    }

    /// The view as drawn by a real hosting view, at its own size.
    private static func snapshot<V: View>(_ view: V) -> (image: CGImage, size: NSSize)? {
        let hosting = NSHostingView(rootView: view)
        let size = hosting.fittingSize
        hosting.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: hosting.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.appearance = appearance
        window.backgroundColor = .clear
        window.isOpaque = false
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { return nil }
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        return rep.cgImage.map { ($0, size) }
    }

    /// A window with its title bar, never ordered on screen.
    private static func snapshot(_ window: NSWindow) -> (image: CGImage, size: NSSize)? {
        window.appearance = appearance
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        guard let frame = window.contentView?.superview else { return nil }
        frame.layoutSubtreeIfNeeded()
        guard let rep = frame.bitmapImageRepForCachingDisplay(in: frame.bounds) else { return nil }
        frame.cacheDisplay(in: frame.bounds, to: rep)
        return rep.cgImage.map { ($0, frame.bounds.size) }
    }

    /// A template image in white, as the dark menu bar shows it.
    private static func white(_ image: NSImage) -> NSImage {
        NSImage(size: image.size, flipped: false) { rect in
            image.draw(in: rect)
            NSColor.white.set()
            rect.fill(using: .sourceAtop)
            return true
        }
    }
}
