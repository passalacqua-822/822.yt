import SwiftUI
import AppKit

/// Renders every screen of the app, in dark and light mode, to PNG files.
/// Used by the build to check the interface before publishing.
private func captureWindow(_ number: Int) -> CGImage? {
    typealias Fn = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
    guard let lib = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_NOW),
          let sym = dlsym(lib, "CGWindowListCreateImage") else { return nil }
    let fn = unsafeBitCast(sym, to: Fn.self)
    return fn(CGRect.null, 8, UInt32(number), 9)?.takeRetainedValue()
}

@MainActor
enum Snapshot {
    static let sample = VideoInfo(
        url: "https://www.youtube.com/watch?v=exemple",
        title: "The Scars of Ali Boulala",
        duration: 6367,
        heights: [2160, 1440, 1080, 720, 480, 360, 240, 144],
        thumbnailURL: nil,
        formats: [
            FormatInfo(res: 2160, fps: 24, vcodec: "vp09.00.50.08", acodec: "none", bytes: 9.8e9, tbr: 12300, hdr: false),
            FormatInfo(res: 2160, fps: 24, vcodec: "av01.0.12M.08", acodec: "none", bytes: 8.1e9, tbr: 10200, hdr: false),
            FormatInfo(res: 1080, fps: 24, vcodec: "vp09.00.40.08", acodec: "none", bytes: 1.9e9, tbr: 2400, hdr: false),
            FormatInfo(res: 1080, fps: 24, vcodec: "avc1.640028", acodec: "none", bytes: 2.4e9, tbr: 3000, hdr: false),
            FormatInfo(res: 0, fps: 0, vcodec: "none", acodec: "opus", bytes: 1.0e8, tbr: 130, hdr: false),
            FormatInfo(res: 0, fps: 0, vcodec: "none", acodec: "mp4a.40.2", bytes: 1.0e8, tbr: 129, hdr: false),
        ])

    static var sampleThumb: NSImage {
        let img = NSImage(size: NSSize(width: 320, height: 180))
        img.lockFocus()
        NSColor(calibratedRed: 0.18, green: 0.2, blue: 0.24, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: 320, height: 180).fill()
        NSColor(calibratedRed: 0.55, green: 0.45, blue: 0.38, alpha: 1).setFill()
        NSBezierPath(ovalIn: NSRect(x: 110, y: 30, width: 100, height: 120)).fill()
        img.unlockFocus()
        return img
    }

    static func run(to dir: URL) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let ready: (Downloader) -> Void = { $0.info = sample; $0.thumbnail = sampleThumb; $0.phase = .ready
            $0.link = "https://www.youtube.com/watch?v=exemple" }
        let states: [(String, (Downloader) -> Void)] = [
            ("1_vide", { _ in }),
            ("2_analyse", { $0.link = "https://www.youtube.com/watch?v=exemple"; $0.phase = .analysing }),
            ("3_pret", ready),
            ("4_choix_qualite", { ready($0); $0.quality = .height(1080) }),
            ("5_telechargement", { ready($0); $0.phase = .downloading
                $0.progress = JobProgress(step: .video, fraction: 0.47, done: 1.03e9, total: 2.2e9,
                                          speed: 18_400_000, eta: 64, stage: 1, stages: 2) }),
            ("6_conversion", { ready($0); $0.phase = .downloading
                $0.progress = JobProgress(step: .convert, fraction: 0.31, eta: 540, stage: 2, stages: 2) }),
            ("7_termine", { ready($0)
                $0.phase = .finished(URL(fileURLWithPath: "/Users/lucas/Desktop/The Scars of Ali Boulala.mp4")) }),
            ("8_erreur", { ready($0); $0.phase = .failed(EngineError.botCheck.message) }),
            ("9_son_seul", { ready($0); $0.kind = .audio }),
            ("10_lien_invalide", { $0.link = "bonjour"; $0.analyseError = EngineError.unsupported.message }),
            ("11_brut", { ready($0); $0.compatible = false }),
            ("12_pas_de_place", { ready($0); $0.freeSpaceOverride = 7.5e9 }),
        ]
        let looks: [(String, NSAppearance.Name)] = [("sombre", .darkAqua), ("clair", .aqua)]
        let size = ContentView.size

        for (lookName, look) in looks {
            for (name, setup) in states {
                let model = Downloader()
                model.kind = .video
                model.compatible = true
                model.engine = .ready("2026.12.06")
                model.freeSpaceOverride = 180e9
                setup(model)
                let root = ContentView()
                    .environmentObject(model)
                    .background(Color(nsColor: .windowBackgroundColor))
                let host = NSHostingView(rootView: root)
                host.frame = NSRect(origin: .zero, size: size)
                let win = NSWindow(contentRect: host.frame, styleMask: [.titled, .closable, .miniaturizable],
                                   backing: .buffered, defer: false)
                win.title = "822.YT"
                win.appearance = NSAppearance(named: look)
                win.contentView = host
                host.layoutSubtreeIfNeeded()
                win.center()
                NSApp.activate(ignoringOtherApps: true)
                win.makeKeyAndOrderFront(nil)
                win.orderFrontRegardless()
                RunLoop.main.run(until: Date().addingTimeInterval(0.9))
                if let cg = captureWindow(win.windowNumber) {
                    let rep = NSBitmapImageRep(cgImage: cg)
                    if let data = rep.representation(using: .png, properties: [:]) {
                        try? data.write(to: dir.appendingPathComponent("\(lookName)_\(name).png"))
                    }
                } else if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                    host.cacheDisplay(in: host.bounds, to: rep)
                    if let data = rep.representation(using: .png, properties: [:]) {
                        try? data.write(to: dir.appendingPathComponent("\(lookName)_\(name).png"))
                    }
                }
                win.close()
            }
        }
    }
}
