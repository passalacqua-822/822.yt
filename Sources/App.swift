import SwiftUI
import AppKit

// MARK: - App

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let args = CommandLine.arguments
        // Build check only: `822.YT --snapshot <dir>` renders every screen of the real app to PNG, then quits.
        if let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count {
            Snapshot.run(to: URL(fileURLWithPath: args[i + 1], isDirectory: true))
            exit(0)
        }
        // Build check only: `822.YT --selftest <url> <dir> [audio|raw]` runs a real download with the app's engine.
        if let i = args.firstIndex(of: "--selftest"), i + 2 < args.count {
            let url = args[i + 1], dir = URL(fileURLWithPath: args[i + 2], isDirectory: true)
            let mode = i + 3 < args.count ? args[i + 3] : "video"
            Task { exit(await SelfTest.run(url: url, dir: dir, mode: mode)) }
            return
        }
        Task { await Downloader.shared.prepareEngine() }
    }
}

@main
struct YTApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        WindowGroup {
            if CommandLine.arguments.contains("--snapshot") || CommandLine.arguments.contains("--selftest") {
                Color.clear.frame(width: 1, height: 1)
            } else {
                ContentView()
                    .environmentObject(Downloader.shared)
            }
        }
        .windowResizability(.contentSize)
    }
}

// MARK: - Model

enum Phase: Equatable {
    case empty                 // no link yet
    case analysing
    case ready                 // video analysed, options shown
    case downloading
    case finished(URL)
    case failed(String)
}

enum EngineState: Equatable {
    case checking
    case ready(String)         // version
    case updated(String)
    case offline(String?)
    case missing
}

@MainActor
final class Downloader: ObservableObject {
    static let shared = Downloader()

    @Published var link = ""
    @Published var phase: Phase = .empty
    @Published var info: VideoInfo?
    @Published var thumbnail: NSImage?
    @Published var quality: Quality = .best
    @Published var kind: MediaKind = MediaKind(rawValue: UserDefaults.standard.string(forKey: "kind") ?? "") ?? .video {
        didSet { UserDefaults.standard.set(kind.rawValue, forKey: "kind") }
    }
    @Published var compatible: Bool = UserDefaults.standard.object(forKey: "compatible") as? Bool ?? true {
        didSet { UserDefaults.standard.set(compatible, forKey: "compatible") }
    }
    @Published var progress = JobProgress()
    @Published var destination: URL = Downloader.savedDestination()
    @Published var engine: EngineState = .checking
    @Published var analyseError: String?

    private var runner: Runner?
    private var engineTask: Task<Void, Never>?

    nonisolated static let destinationKey = "destinationPath"

    nonisolated static var defaultDestination: URL {
        let fm = FileManager.default
        return fm.urls(for: .desktopDirectory, in: .userDomainMask).first ?? fm.homeDirectoryForCurrentUser
    }

    nonisolated static func savedDestination() -> URL {
        if let path = UserDefaults.standard.string(forKey: destinationKey) {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue {
                return URL(fileURLWithPath: path, isDirectory: true)
            }
        }
        return defaultDestination
    }

    var isDefaultDestination: Bool { destination.standardizedFileURL == Self.defaultDestination.standardizedFileURL }

    var destinationLabel: String {
        let parts = FileManager.default.componentsToDisplay(forPath: destination.path) ?? [destination.lastPathComponent]
        return parts.suffix(2).joined(separator: " › ")
    }

    func setDestination(_ url: URL) {
        destination = url
        UserDefaults.standard.set(url.path, forKey: Self.destinationKey)
    }

    func resetDestination() {
        destination = Self.defaultDestination
        UserDefaults.standard.removeObject(forKey: Self.destinationKey)
    }

    var isBusy: Bool { phase == .analysing || phase == .downloading }

    // MARK: Engine

    func prepareEngine() async {
        if let t = engineTask { await t.value; return }
        engine = .checking
        let t = Task {
            let r = await Engine.prepareAndUpdate()
            guard let v = r.version else { engine = .missing; return }
            engine = r.updated ? .updated(v) : (r.online ? .ready(v) : .offline(v))
        }
        engineTask = t
        await t.value
        engineTask = nil
    }

    // MARK: Analyse

    func pasteIfUseful() {
        guard link.isEmpty, phase == .empty,
              let s = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
              s.hasPrefix("http"), !s.contains(" "), s.count < 2000 else { return }
        link = s
    }

    func analyse() {
        let url = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty, !isBusy else { return }
        analyseError = nil
        guard url.hasPrefix("http://") || url.hasPrefix("https://") else {
            analyseError = EngineError.unsupported.message
            return
        }
        phase = .analysing
        info = nil
        thumbnail = nil
        let r = Runner()
        runner = r
        Task {
            if let t = engineTask { await t.value }
            let result = await Engine.analyse(url, runner: r)
            guard runner === r else { return }
            switch result {
            case .success(let i):
                info = i
                quality = .best
                phase = .ready
                loadThumbnail(i)
            case .failure(let e):
                phase = .empty
                if e != .cancelled { analyseError = e.message }
            }
        }
    }

    /// Tries the thumbnails from best to smallest and keeps the first real one
    /// (a missing size answers 404 with a small grey placeholder).
    private func loadThumbnail(_ info: VideoInfo) {
        let candidates = info.thumbnailCandidates.isEmpty ? [info.thumbnailURL].compactMap { $0 } : info.thumbnailCandidates
        let key = info.url
        Task {
            for url in candidates.prefix(12) {
                guard let (data, response) = try? await URLSession.shared.data(from: url) else { continue }
                if let http = response as? HTTPURLResponse, http.statusCode != 200 { continue }
                guard let img = NSImage(data: data), img.size.width > 130 else { continue }
                if self.info?.url == key { thumbnail = img }
                return
            }
        }
    }

    func linkChanged() {
        if phase == .ready || isFailed || isFinished {
            phase = .empty
            info = nil
            thumbnail = nil
        }
        analyseError = nil
    }

    var isFailed: Bool { if case .failed = phase { return true }; return false }
    var isFinished: Bool { if case .finished = phase { return true }; return false }

    // MARK: Download

    func download() {
        guard let info, phase == .ready || isFailed || isFinished, hasRoom else { return }
        phase = .downloading
        progress = JobProgress(step: kind == .audio ? .audio : .video)
        let r = Runner()
        runner = r
        let kind = self.kind, quality = self.quality, compatible = self.compatible, dest = destination
        // Full priority while downloading, even if the window is hidden or behind other apps:
        // no App Nap, and the Mac does not go to sleep (the screen still can).
        let activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleSystemSleepDisabled], reason: "Téléchargement 822.YT")
        Task {
            defer { ProcessInfo.processInfo.endActivity(activity) }
            if let t = engineTask { await t.value }
            let result = await Engine.download(info, kind: kind, quality: quality, compatible: compatible,
                                               to: dest, runner: r) { p in
                Task { @MainActor in
                    guard Downloader.shared.runner === r else { return }
                    // Never go backwards (streams report separately).
                    var q = p
                    q.fraction = max(q.fraction, Downloader.shared.progress.fraction)
                    Downloader.shared.progress = q
                }
            }
            guard runner === r else { return }
            switch result {
            case .success(let file):
                phase = .finished(file)
                NSSound(named: "Glass")?.play()
            case .failure(let e):
                phase = e == .cancelled ? .ready : .failed(e.message)
            }
        }
    }

    func cancel() {
        runner?.cancel()
        if phase == .analysing { phase = .empty }
    }

    /// Lets the build screenshots show the "not enough space" case.
    var freeSpaceOverride: Double?

    var estimate: SizeEstimate? {
        guard let info else { return nil }
        return Estimate.compute(info, kind: kind, quality: quality, compatible: compatible)
    }

    var freeSpace: Double? { freeSpaceOverride ?? Estimate.freeSpace(at: destination) }

    /// False only when we are sure the download will not fit.
    var hasRoom: Bool {
        guard let e = estimate, let free = freeSpace else { return true }
        return e.needed <= free
    }

    var qualityChoices: [Quality] {
        [.best] + (info?.heights ?? []).map { .height($0) }
    }

    func label(_ q: Quality) -> String {
        switch q {
        case .best:
            if let h = info?.heights.first { return "Meilleure (\(Fmt.quality(h)))" }
            return "Meilleure"
        case .height(let h): return Fmt.quality(h)
        }
    }
}

// MARK: - Self test (build check)

enum SelfTest {
    nonisolated static func say(_ s: String) {
        FileHandle.standardOutput.write((s + "\n").data(using: .utf8)!)
    }

    @MainActor
    static func run(url: String, dir: URL, mode: String) async -> Int32 {
        let r = await Engine.prepareAndUpdate()
        say("ENGINE version=\(r.version ?? "none") updated=\(r.updated) online=\(r.online)")
        let runner = Runner()
        switch await Engine.analyse(url, runner: runner) {
        case .failure(let e):
            say("ANALYSE FAILED: \(e.message)")
            return 2
        case .success(let info):
            say("ANALYSE title=\(info.title) duration=\(info.duration) heights=\(info.heights)")
            if mode == "analyse" { return 0 }
            let kind: MediaKind = mode == "audio" ? .audio : .video
            let quality: Quality = mode == "small" ? .height(360) : .best
            let res = await Engine.download(info, kind: kind, quality: quality, compatible: mode != "raw",
                                            to: dir, runner: runner) { p in
                SelfTest.say(String(format: "PROGRESS %@ %.3f", "\(p.step)", p.fraction))
            }
            switch res {
            case .success(let f):
                let probe = await Probe.read(f)
                say("RESULT \(f.lastPathComponent) video=\(probe.vcodec) pix=\(probe.pixFmt) audio=\(probe.acodec) height=\(probe.height) duration=\(probe.duration)")
                return 0
            case .failure(let e):
                say("DOWNLOAD FAILED: \(e.message)")
                return 3
            }
        }
    }
}
