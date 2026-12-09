import Foundation
import AppKit

// MARK: - Tools bundled in the app

enum Tools {
    static var resources: URL { Bundle.main.resourceURL ?? URL(fileURLWithPath: "/") }
    static var ffmpeg: URL { resources.appendingPathComponent("ffmpeg") }
    static var ffprobe: URL { resources.appendingPathComponent("ffprobe") }
    static var deno: URL { resources.appendingPathComponent("deno") }
    static var bundledYTDLP: URL { resources.appendingPathComponent("yt-dlp") }

    /// yt-dlp lives in Application Support so it can update itself (YouTube changes often).
    static var supportDir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
        return base.appendingPathComponent("822.YT", isDirectory: true)
    }
    static var ytdlp: URL { supportDir.appendingPathComponent("bin/yt-dlp") }

    static var workDir: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("822.YT", isDirectory: true)
    }

    /// Log of the last download, to understand a slow or failed download.
    static var logFile: URL {
        let base = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
        return base.appendingPathComponent("Logs/822.YT/dernier-telechargement.log")
    }

    /// Files copied out of the app keep the "downloaded from the internet" flag; remove it.
    static func clearQuarantine(_ url: URL) {
        _ = removexattr(url.path, "com.apple.quarantine", 0)
    }

    static var bundledVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "YTDLPVersion") as? String ?? ""
    }

    /// Options given to every yt-dlp call.
    static var commonArgs: [String] {
        ["--no-playlist", "--ignore-config",
         "--ffmpeg-location", resources.path,
         "--js-runtimes", "deno:\(deno.path)",
         "--remote-components", "ejs:github"]
    }

    /// Download options that only change how fast the file arrives, never which file:
    /// 8 parallel pieces for fragmented streams, 10 MB chunks to get around YouTube's throttling,
    /// and a fresh address from YouTube if the speed falls under 300 KB/s.
    static var speedArgs: [String] {
        ["-N", "8", "--http-chunk-size", "10M", "--throttled-rate", "300K",
         "--retries", "20", "--fragment-retries", "20", "--progress-delta", "0.5"]
    }
}

/// Writes what yt-dlp and ffmpeg say during a download (progress lines thinned out).
final class JobLog: @unchecked Sendable {
    private let lock = NSLock()
    private var handle: FileHandle?
    private var progressLines = 0

    init(title: String, url: String) {
        let fm = FileManager.default
        let f = Tools.logFile
        try? fm.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true)
        fm.createFile(atPath: f.path, contents: nil)
        handle = try? FileHandle(forWritingTo: f)
        let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        write("822.YT \(v) — \(Date())\n\(title)\n\(url)\n")
    }

    func line(_ s: String) {
        if s.hasPrefix("822P|") || s.hasPrefix("frame=") || s.contains(" time=") {
            lock.lock(); progressLines += 1; let n = progressLines; lock.unlock()
            if n % 20 != 1 { return }
        }
        write(s)
    }

    func write(_ s: String) {
        lock.lock(); defer { lock.unlock() }
        handle?.write((s + "\n").data(using: .utf8) ?? Data())
    }

    func close() {
        lock.lock(); defer { lock.unlock() }
        try? handle?.close(); handle = nil
    }
}

// MARK: - Running a command

struct RunResult {
    var status: Int32
    var stdout: Data
    var stderr: String
}

/// Runs a program and streams its output line by line. Keeps a handle so the run can be cancelled.
final class Runner: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var cancelled = false

    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }

    func cancel() {
        lock.lock(); cancelled = true; let p = process; lock.unlock()
        if let p, p.isRunning { p.terminate() }
    }

    func run(_ exe: URL, _ args: [String], keepStdout: Bool = false,
             onLine: (@Sendable (String) -> Void)? = nil) async -> RunResult {
        await withCheckedContinuation { cont in
            let p = Process()
            p.executableURL = exe
            p.arguments = args
            var env = ProcessInfo.processInfo.environment
            env["PATH"] = Tools.resources.path + ":/usr/bin:/bin:/usr/sbin:/sbin"
            env["DENO_NO_UPDATE_CHECK"] = "1"
            env["DENO_DIR"] = Tools.workDir.appendingPathComponent("deno").path
            p.environment = env
            let out = Pipe(), err = Pipe()
            p.standardOutput = out
            p.standardError = err
            p.standardInput = FileHandle.nullDevice
            p.qualityOfService = .userInitiated

            let state = OutputState(keepStdout: keepStdout, onLine: onLine)
            let group = DispatchGroup()
            group.enter(); group.enter(); group.enter()
            // Each pipe is read on its own thread until the program closes it.
            DispatchQueue.global(qos: .userInitiated).async {
                let h = out.fileHandleForReading
                while true { let d = h.availableData; if d.isEmpty { break }; state.stdout(d) }
                group.leave()
            }
            DispatchQueue.global(qos: .userInitiated).async {
                let h = err.fileHandleForReading
                while true { let d = h.availableData; if d.isEmpty { break }; state.stderr(d) }
                group.leave()
            }
            p.terminationHandler = { _ in group.leave() }

            var launchError: String?
            lock.lock()
            if cancelled {
                launchError = ""
            } else {
                do { try p.run(); process = p } catch { launchError = error.localizedDescription }
            }
            lock.unlock()
            if launchError != nil {
                // Nothing runs: close the pipes so the reader threads stop.
                try? out.fileHandleForWriting.close()
                try? err.fileHandleForWriting.close()
                group.leave()
            }
            group.notify(queue: .global(qos: .userInitiated)) {
                state.flush()
                if let e = launchError {
                    cont.resume(returning: RunResult(status: -1, stdout: Data(), stderr: e))
                } else {
                    cont.resume(returning: RunResult(status: p.terminationStatus,
                                                     stdout: state.collected, stderr: state.errTail))
                }
            }
        }
    }
}

private final class OutputState: @unchecked Sendable {
    private let lock = NSLock()
    private let keepStdout: Bool
    private let onLine: (@Sendable (String) -> Void)?
    private var data = Data()
    private var outBuf = ""
    private var errBuf = ""
    private var errLines: [String] = []

    init(keepStdout: Bool, onLine: (@Sendable (String) -> Void)?) {
        self.keepStdout = keepStdout
        self.onLine = onLine
    }

    func stdout(_ d: Data) {
        lock.lock()
        if keepStdout { data.append(d) }
        var lines: [String] = []
        if onLine != nil { lines = split(&outBuf, d) }
        lock.unlock()
        lines.forEach { onLine?($0) }
    }

    func stderr(_ d: Data) {
        lock.lock()
        let lines = split(&errBuf, d)
        errLines.append(contentsOf: lines)
        if errLines.count > 60 { errLines.removeFirst(errLines.count - 60) }
        lock.unlock()
        lines.forEach { onLine?($0) }
    }

    func flush() {
        lock.lock()
        var rest: [String] = []
        if !outBuf.isEmpty { rest.append(outBuf); outBuf = "" }
        if !errBuf.isEmpty { errLines.append(errBuf); rest.append(errBuf); errBuf = "" }
        lock.unlock()
        rest.forEach { onLine?($0) }
    }

    private func split(_ buf: inout String, _ d: Data) -> [String] {
        buf += String(decoding: d, as: UTF8.self)
        var lines: [String] = []
        while let r = buf.rangeOfCharacter(from: CharacterSet(charactersIn: "\r\n")) {
            let line = String(buf[buf.startIndex..<r.lowerBound])
            buf.removeSubrange(buf.startIndex..<r.upperBound)
            if !line.isEmpty { lines.append(line) }
        }
        return lines
    }

    var collected: Data { lock.lock(); defer { lock.unlock() }; return data }
    var errTail: String { lock.lock(); defer { lock.unlock() }; return errLines.joined(separator: "\n") }
}

// MARK: - Video information

struct VideoInfo: Equatable {
    var url: String
    var title: String
    var duration: Double
    var heights: [Int]          // available video heights, highest first
    var thumbnailURL: URL?
    var thumbnailCandidates: [URL] = []   // best first; some of them do not exist on YouTube
    var isLive: Bool = false
    var formats: [FormatInfo] = []
}

/// One stream offered by YouTube, kept to estimate the size of a download.
struct FormatInfo: Equatable {
    var res: Int            // smaller side of the picture, 0 for sound only
    var fps: Double
    var vcodec: String
    var acodec: String
    var bytes: Double?      // exact or approximate size
    var tbr: Double         // total bitrate, kb/s
    var hdr: Bool

    var hasVideo: Bool { !vcodec.isEmpty && vcodec != "none" }
    var hasAudio: Bool { !acodec.isEmpty && acodec != "none" }

    func size(_ duration: Double) -> Double { bytes ?? tbr * 1000 / 8 * duration }

    /// yt-dlp's codec order: AV1 > VP9 > HEVC > H.264.
    var codecRank: Int {
        let c = vcodec.lowercased()
        if c.hasPrefix("av01") { return 4 }
        if c.hasPrefix("vp9") || c.hasPrefix("vp09") { return 3 }
        if c.hasPrefix("hev") || c.hasPrefix("hvc") || c.hasPrefix("h265") { return 2 }
        if c.hasPrefix("avc") || c.hasPrefix("h264") { return 1 }
        return 0
    }
    var isEditable: Bool { codecRank == 1 || codecRank == 2 }   // H.264 / HEVC: no conversion needed
}

struct SizeEstimate: Equatable {
    var videoBytes: Double = 0
    var audioBytes: Double = 0
    var download: Double    // what comes from YouTube
    var final: Double       // the file you get
    var needed: Double      // free space needed while working (download + file)
}

enum Estimate {
    /// Bitrate used to convert VP9 / AV1 to HEVC: about 2.5 times the source, so the result looks identical.
    static func targetBitrate(height: Int, sourceBitrate: Double) -> Double {
        let floor: Double = height >= 2000 ? 20e6 : height >= 1400 ? 12e6 : height >= 1000 ? 6e6
                          : height >= 700 ? 3e6 : 2e6
        return max(floor, sourceBitrate * 2.5)
    }

    /// Mirrors the choice yt-dlp makes with the app's settings (resolution, frame rate, SDR, codec).
    static func compute(_ info: VideoInfo, kind: MediaKind, quality: Quality, compatible: Bool) -> SizeEstimate? {
        let d = info.duration
        guard d > 0, !info.formats.isEmpty else { return nil }
        let audios = info.formats.filter { $0.hasAudio && !$0.hasVideo }
        let audio = audios.max { ($0.acodec.hasPrefix("opus") ? 1 : 0, $0.tbr) < ($1.acodec.hasPrefix("opus") ? 1 : 0, $1.tbr) }
        let audioSize = audio?.size(d) ?? 128_000 / 8 * d

        if kind == .audio {
            let final = (audio?.acodec.hasPrefix("mp4a") ?? false) ? audioSize : 320_000 / 8 * d
            return SizeEstimate(videoBytes: 0, audioBytes: audioSize, download: audioSize, final: final, needed: audioSize + final)
        }
        var videos = info.formats.filter { $0.hasVideo }
        guard !videos.isEmpty else { return nil }
        if case .height(let h) = quality {
            let under = videos.filter { $0.res <= h }
            if !under.isEmpty { videos = under }
        }
        let maxRes = videos.map(\.res).max() ?? 0
        videos = videos.filter { $0.res == maxRes }
        let maxFps = videos.map(\.fps).max() ?? 0
        videos = videos.filter { $0.fps == maxFps }
        if videos.contains(where: { !$0.hdr }) { videos = videos.filter { !$0.hdr } }
        guard let v = videos.max(by: { ($0.codecRank, $0.tbr) < ($1.codecRank, $1.tbr) }) else { return nil }

        let vSize = v.size(d)
        let download = vSize + (v.hasAudio ? 0 : audioSize)
        var final = download
        if compatible && !v.isEditable {
            let source = download * 8 / d
            final = targetBitrate(height: v.res, sourceBitrate: source) / 8 * d + 320_000 / 8 * d
        }
        return SizeEstimate(videoBytes: vSize, audioBytes: v.hasAudio ? 0 : audioSize,
                            download: download, final: final, needed: compatible ? download + final : download)
    }

    static func freeSpace(at folder: URL) -> Double? {
        let u = URL(fileURLWithPath: folder.path)
        guard let v = try? u.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
              let free = v.volumeAvailableCapacityForImportantUsage else { return nil }
        return Double(free)
    }
}

// MARK: - Choices

enum Quality: Hashable {
    case best
    case height(Int)
}

enum MediaKind: String, CaseIterable, Identifiable {
    case video = "Vidéo"
    case audio = "Son seul"
    var id: String { rawValue }
}

enum Step: Equatable {
    case video, audio, convert
}

struct JobProgress: Equatable {
    var step: Step = .video
    var fraction: Double = 0      // 0...1 within the current stage (download, then conversion)
    var done: Double? = nil       // bytes downloaded so far (image + sound)
    var total: Double? = nil      // bytes expected
    var speed: Double? = nil      // bytes per second, averaged over the last seconds
    var eta: Double? = nil        // seconds left in this stage, averaged
    var stage: Int = 1
    var stages: Int = 1
}

/// Smooths the time left of a stage so it does not jump around.
final class StageClock: @unchecked Sendable {
    private let lock = NSLock()
    private let start = ProcessInfo.processInfo.systemUptime
    private var eta: Double?

    func eta(for fraction: Double) -> Double? {
        lock.lock(); defer { lock.unlock() }
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        guard fraction > 0.02, elapsed > 3 else { return nil }
        let raw = elapsed * (1 - fraction) / fraction
        eta = eta.map { $0 * 0.8 + raw * 0.2 } ?? raw
        return eta
    }
}

// MARK: - Engine

enum Engine {

    // Copies the bundled yt-dlp to Application Support if missing or older, then asks it to update itself.
    // Returns the version that will be used, and whether it changed.
    static func prepareAndUpdate() async -> (version: String?, updated: Bool, online: Bool) {
        let fm = FileManager.default
        try? fm.createDirectory(at: Tools.ytdlp.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? fm.createDirectory(at: Tools.workDir, withIntermediateDirectories: true)

        var installed = await version()
        let bundled = Tools.bundledVersion
        if installed == nil || (!bundled.isEmpty && (installed ?? "") < bundled) {
            try? fm.removeItem(at: Tools.ytdlp)
            try? fm.copyItem(at: Tools.bundledYTDLP, to: Tools.ytdlp)
            _ = chmod(Tools.ytdlp.path, 0o755)
            Tools.clearQuarantine(Tools.ytdlp)
            installed = await version()
        }
        Tools.clearQuarantine(Tools.ytdlp)
        guard installed != nil else { return (nil, false, false) }

        let r = await Runner().run(Tools.ytdlp, ["-U"])
        let text = r.stderr + "\n" + String(decoding: r.stdout, as: UTF8.self)
        let after = await version()
        let updated = after != installed
        let online = r.status == 0 || text.localizedCaseInsensitiveContains("up to date") || updated
        return (after ?? installed, updated, online)
    }

    static func version() async -> String? {
        guard FileManager.default.isExecutableFile(atPath: Tools.ytdlp.path) else { return nil }
        let r = await Runner().run(Tools.ytdlp, ["--version"], keepStdout: true)
        let v = String(decoding: r.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return r.status == 0 && !v.isEmpty ? v : nil
    }

    // MARK: Analyse

    static func analyse(_ url: String, runner: Runner) async -> Result<VideoInfo, EngineError> {
        let r = await runner.run(Tools.ytdlp, Tools.commonArgs + ["-J", "--", url], keepStdout: true)
        if runner.isCancelled { return .failure(.cancelled) }
        guard r.status == 0,
              let obj = try? JSONSerialization.jsonObject(with: r.stdout) as? [String: Any] else {
            return .failure(EngineError.from(r.stderr))
        }
        var heights = Set<Int>()
        var formats: [FormatInfo] = []
        func num(_ v: Any?) -> Double? { (v as? NSNumber)?.doubleValue }
        for f in obj["formats"] as? [[String: Any]] ?? [] {
            let w = f["width"] as? Int ?? 0, h = f["height"] as? Int ?? 0
            let vc = f["vcodec"] as? String ?? "", ac = f["acodec"] as? String ?? ""
            let proto = f["protocol"] as? String ?? ""
            if (vc != "none" || ac != "none") && proto != "mhtml" {
                formats.append(FormatInfo(
                    res: (w > 0 && h > 0) ? min(w, h) : h, fps: num(f["fps"]) ?? 0, vcodec: vc, acodec: ac,
                    bytes: num(f["filesize"]) ?? num(f["filesize_approx"]), tbr: num(f["tbr"]) ?? 0,
                    hdr: (f["dynamic_range"] as? String).map { $0 != "SDR" } ?? false))
            }
            let vcodec = f["vcodec"] as? String ?? ""
            guard vcodec != "none", !vcodec.isEmpty || f["height"] != nil else { continue }
            if let w = f["width"] as? Int, let h = f["height"] as? Int, w > 0, h > 0 {
                heights.insert(min(w, h))   // vertical videos: use the smaller side, like yt-dlp's "res"
            } else if let h = f["height"] as? Int, h > 0 {
                heights.insert(h)
            }
        }
        if heights.isEmpty, let h = obj["height"] as? Int { heights.insert(h) }

        // Thumbnails, best first. YouTube lists sizes that often do not exist for a given video
        // (it then sends a grey placeholder), so the app tries them in order.
        var candidates: [URL] = []
        if let s = obj["thumbnail"] as? String, let u = URL(string: s) { candidates.append(u) }
        if let list = obj["thumbnails"] as? [[String: Any]] {
            let sorted = list.sorted { (num($0["preference"]) ?? 0) > (num($1["preference"]) ?? 0) }
            for t in sorted {
                if let s = t["url"] as? String, let u = URL(string: s), !candidates.contains(u) { candidates.append(u) }
            }
        }
        if let id = obj["id"] as? String, (obj["extractor_key"] as? String) == "Youtube" {
            for name in ["maxresdefault.jpg", "sddefault.jpg", "hqdefault.jpg", "mqdefault.jpg"] {
                if let u = URL(string: "https://i.ytimg.com/vi/\(id)/\(name)"), !candidates.contains(u) { candidates.append(u) }
            }
        }
        let thumb = candidates.first

        let info = VideoInfo(
            url: url,
            title: (obj["title"] as? String) ?? "Vidéo",
            duration: (obj["duration"] as? Double) ?? Double(obj["duration"] as? Int ?? 0),
            heights: heights.sorted(by: >),
            thumbnailURL: thumb,
            thumbnailCandidates: candidates,
            isLive: (obj["is_live"] as? Bool) ?? false,
            formats: formats)
        return .success(info)
    }

    // MARK: Download

    /// Downloads, then converts so the file opens in QuickTime and Premiere (if `compatible`).
    /// Returns the final file.
    static func download(_ info: VideoInfo, kind: MediaKind, quality: Quality, compatible: Bool,
                         to folder: URL, runner: Runner,
                         progress: @escaping @Sendable (JobProgress) -> Void) async -> Result<URL, EngineError> {
        let fm = FileManager.default
        let job = Tools.workDir.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? fm.createDirectory(at: job, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: job) }

        var args = Tools.commonArgs + Tools.speedArgs + ["-v"]
        let cap: String = { if case .height(let h) = quality { return ":\(h)" } else { return "" } }()
        switch kind {
        case .video:
            // Always the best YouTube stream (resolution, frame rate, then the best codec);
            // SDR preferred over HDR so colours stay right in Premiere and QuickTime.
            // "Compression" converts this same file afterwards.
            args += ["-f", "bv*+ba/b", "-S", "res\(cap),fps,+hdr", "--merge-output-format", "mkv"]
            if !compatible { args += ["--remux-video", "mkv"] }   // "Brut" always gives a .MKV
        case .audio:
            args += ["-f", "ba/b", "-S", "acodec,abr"]
        }
        args += ["-P", job.path, "-o", "media.%(ext)s",
                 "--newline", "--progress",
                 "--progress-template",
                 "download:822P|%(progress.downloaded_bytes)s|%(progress.total_bytes)s|%(progress.total_bytes_estimate)s|%(progress.speed)s|%(progress.eta)s|%(info.vcodec)s|%(progress.fragment_index)s|%(progress.fragment_count)s|%(info.format_id)s",
                 "--print", "after_move:822F|%(filepath)s",
                 "--", info.url]

        let log = JobLog(title: info.title, url: info.url)
        defer { log.close() }
        log.write("yt-dlp " + args.joined(separator: " "))
        let stages = (kind == .video && compatible) ? 2 : 1
        let expected = Estimate.compute(info, kind: kind, quality: quality, compatible: compatible)
        let tracker = DownloadTracker(kind: kind, stages: stages,
                                      expectedVideo: expected?.videoBytes ?? 0,
                                      expectedAudio: expected?.audioBytes ?? 0, report: progress)
        let r = await runner.run(Tools.ytdlp, args) { line in
            tracker.feed(line)
            log.line(line)
        }
        log.write("yt-dlp exit \(r.status)")
        if runner.isCancelled { return .failure(.cancelled) }
        guard r.status == 0, let file = tracker.file ?? firstMedia(in: job) else {
            return .failure(EngineError.from(r.stderr))
        }

        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = safeName(info.title)

        if kind == .video && !compatible {
            let dest = uniqueURL(folder, name, "mkv")
            do { try fm.moveItem(at: file, to: dest) } catch { return .failure(.disk) }
            progress(JobProgress(step: .convert, fraction: 1, stage: stages, stages: stages))
            return .success(dest)
        }

        // Convert (or just repackage) so QuickTime, Premiere, iPhone and TVs read it.
        let dest = uniqueURL(folder, name, kind == .audio ? "m4a" : "mp4")
        let probe = await Probe.read(file)
        let duration = probe.duration > 0 ? probe.duration : info.duration
        let clock = StageClock()
        progress(JobProgress(step: .convert, fraction: 0, stage: stages, stages: stages))
        let report: @Sendable (Double) -> Void = { p in
            progress(JobProgress(step: .convert, fraction: p, eta: clock.eta(for: p), stage: stages, stages: stages))
        }

        var ok = false, diskFull = false
        for plan in Convert.plans(for: probe, kind: kind) {
            if runner.isCancelled { break }
            log.write("ffmpeg " + plan.joined(separator: " "))
            let r = await Convert.run(file, to: dest, args: plan, duration: duration, runner: runner, log: log, progress: report)
            ok = r.ok; diskFull = r.diskFull
            log.write("ffmpeg ok=\(ok) diskFull=\(diskFull)")
            if !ok { try? fm.removeItem(at: dest) }
            if ok || diskFull { break }   // no point trying the slower encoder when the disk is full
        }
        if runner.isCancelled { try? fm.removeItem(at: dest); return .failure(.cancelled) }
        if diskFull { return .failure(.disk) }
        guard ok else { return .failure(.convert) }
        progress(JobProgress(step: .convert, fraction: 1, stage: stages, stages: stages))
        return .success(dest)
    }

    private static func firstMedia(in dir: URL) -> URL? {
        let items = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        return items.first { $0.lastPathComponent.hasPrefix("media.") && !$0.pathExtension.contains("part") }
    }

    static func safeName(_ title: String) -> String {
        var s = title.replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: " -")
            .replacingOccurrences(of: "\\", with: "-")
            .components(separatedBy: .controlCharacters).joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasPrefix(".") { s.removeFirst() }
        if s.count > 150 { s = String(s.prefix(150)).trimmingCharacters(in: .whitespaces) }
        return s.isEmpty ? "Vidéo" : s
    }

    static func uniqueURL(_ folder: URL, _ name: String, _ ext: String) -> URL {
        let fm = FileManager.default
        var u = folder.appendingPathComponent(name).appendingPathExtension(ext)
        var n = 2
        while fm.fileExists(atPath: u.path) {
            u = folder.appendingPathComponent("\(name) (\(n))").appendingPathExtension(ext)
            n += 1
        }
        return u
    }
}

/// Turns yt-dlp's progress lines into one steady progress for the whole download (image + sound):
/// bytes received over bytes expected, and a speed averaged over the last 10 seconds,
/// so the numbers do not jump each time YouTube's connection is renewed.
final class DownloadTracker: @unchecked Sendable {
    private let lock = NSLock()
    private let kind: MediaKind
    private let stages: Int
    private let expectedVideo: Double
    private let expectedAudio: Double
    private let report: @Sendable (JobProgress) -> Void
    private var streams: [String: (done: Double, total: Double)] = [:]
    private var soundSeen = false
    private var guessStream = 0
    private var lastBytes: Double = 0
    private var samples: [(t: Double, bytes: Double)] = []
    private var speed: Double?
    private var eta: Double?
    private var shown: Double = 0
    private var _file: URL?

    init(kind: MediaKind, stages: Int, expectedVideo: Double, expectedAudio: Double,
         report: @escaping @Sendable (JobProgress) -> Void) {
        self.kind = kind
        self.stages = stages
        self.expectedVideo = expectedVideo
        self.expectedAudio = expectedAudio
        self.report = report
    }

    var file: URL? { lock.lock(); defer { lock.unlock() }; return _file }

    func feed(_ line: String) {
        if line.hasPrefix("822F|") {
            lock.lock(); _file = URL(fileURLWithPath: String(line.dropFirst(5))); lock.unlock()
            return
        }
        guard line.hasPrefix("822P|") else { return }
        let f = line.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        guard f.count >= 7 else { return }
        let done = Double(f[1]) ?? 0
        let exact = Double(f[2])
        let est = Double(f[3])
        let codec = f[6]
        let fragIndex = f.count > 7 ? Double(f[7]) : nil
        let fragCount = f.count > 8 ? Double(f[8]) : nil
        let formatID = f.count > 9 ? f[9] : ""
        let codecKnown = !codec.isEmpty && codec != "NA"

        lock.lock()
        // Which stream: yt-dlp says it ("none" = sound). Only if it can't, guess from the count starting over.
        if !codecKnown && done + 1 < lastBytes { guessStream += 1 }
        lastBytes = done
        let sound = kind == .audio || (codecKnown ? codec == "none" : guessStream >= 1)
        if sound { soundSeen = true }
        let key = (!formatID.isEmpty && formatID != "NA") ? formatID : (sound ? "a" : "v\(guessStream)")

        // Size of this stream: exact, else from the pieces received, else yt-dlp's guess, else ours.
        var t = exact ?? 0
        if t <= 0, let i = fragIndex, let c = fragCount, c > 0, i > 0 { t = done * c / i }
        if t <= 0 { t = est ?? 0 }
        if t <= 0 { t = sound ? expectedAudio : expectedVideo }
        streams[key] = (done, max(t, done))

        let sumDone = streams.values.reduce(0) { $0 + $1.done }
        var sumTotal = streams.values.reduce(0) { $0 + $1.total }
        if kind == .video && !soundSeen { sumTotal += expectedAudio }   // the sound comes after the image
        sumTotal = max(sumTotal, sumDone, 1)

        // Speed averaged over the last 10 seconds, then smoothed again.
        let now = ProcessInfo.processInfo.systemUptime
        samples.append((now, sumDone))
        while samples.count > 2, now - samples[0].t > 10 { samples.removeFirst() }
        if let first = samples.first, now - first.t >= 2 {
            let inst = max(0, (sumDone - first.bytes) / (now - first.t))
            speed = speed.map { $0 * 0.6 + inst * 0.4 } ?? inst
        }
        if let s = speed, s > 1000 {
            let e = (sumTotal - sumDone) / s
            eta = eta.map { $0 * 0.75 + e * 0.25 } ?? e
        }
        shown = max(shown, min(sumDone / sumTotal, 1))   // never goes backwards
        let p = JobProgress(step: sound ? .audio : .video, fraction: shown, done: sumDone, total: sumTotal,
                            speed: speed, eta: eta, stage: 1, stages: stages)
        lock.unlock()
        report(p)
    }
}

// MARK: - Probe and conversion

struct ProbeInfo {
    var vcodec = ""
    var pixFmt = ""
    var acodec = ""
    var height = 0
    var duration: Double = 0
    var bitrate: Double = 0
    var hasVideo: Bool { !vcodec.isEmpty }
    var hasAudio: Bool { !acodec.isEmpty }
}

enum Probe {
    static func read(_ file: URL) async -> ProbeInfo {
        let r = await Runner().run(Tools.ffprobe, [
            "-v", "error", "-show_entries",
            "stream=codec_type,codec_name,pix_fmt,height:format=duration,bit_rate",
            "-of", "json", file.path], keepStdout: true)
        var info = ProbeInfo()
        guard let obj = try? JSONSerialization.jsonObject(with: r.stdout) as? [String: Any] else { return info }
        for s in obj["streams"] as? [[String: Any]] ?? [] {
            let type = s["codec_type"] as? String
            let name = s["codec_name"] as? String ?? ""
            if type == "video", info.vcodec.isEmpty, name != "mjpeg", name != "png" {
                info.vcodec = name
                info.pixFmt = s["pix_fmt"] as? String ?? ""
                info.height = s["height"] as? Int ?? 0
            } else if type == "audio", info.acodec.isEmpty {
                info.acodec = name
            }
        }
        if let f = obj["format"] as? [String: Any] {
            info.duration = Double(f["duration"] as? String ?? "") ?? 0
            info.bitrate = Double(f["bit_rate"] as? String ?? "") ?? 0
        }
        return info
    }
}

enum Convert {
    /// Conversion attempts, best first: the Mac's hardware encoder, then a software fallback.
    static func plans(for p: ProbeInfo, kind: MediaKind) -> [[String]] {
        var audio: [String] = []
        if p.hasAudio {
            audio = (p.acodec == "aac") ? ["-c:a", "copy"] : ["-c:a", "aac", "-b:a", "320k"]
        }
        if kind == .audio {
            return [["-vn", "-map", "0:a:0"] + audio]
        }
        let maps = ["-map", "0:v:0"] + (p.hasAudio ? ["-map", "0:a:0"] : [])
        let tail = ["-movflags", "+faststart"]

        if p.vcodec == "h264" {
            return [maps + ["-c:v", "copy"] + audio + tail]
        }
        if p.vcodec == "hevc" {
            return [maps + ["-c:v", "copy", "-tag:v", "hvc1"] + audio + tail]
        }

        // VP9 / AV1 (YouTube's best streams): re-encode to 10-bit HEVC with the Mac's encoder,
        // "quality first", at about 2.5 times the source bitrate so the result is visually identical.
        let target = Int(Estimate.targetBitrate(height: p.height, sourceBitrate: p.bitrate))
        let hw = ["-c:v", "hevc_videotoolbox", "-prio_speed", "0",
                  "-b:v", "\(target)", "-maxrate", "\(Int(Double(target) * 1.5))", "-bufsize", "\(target * 2)",
                  "-pix_fmt", "p010le", "-profile:v", "main10", "-tag:v", "hvc1", "-allow_sw", "1"]
        let sw = ["-c:v", "libx264", "-preset", "medium", "-crf", "16", "-pix_fmt", "yuv420p"]
        return [maps + hw + audio + tail, maps + sw + audio + tail]
    }

    static func run(_ input: URL, to output: URL, args: [String], duration: Double,
                    runner: Runner, log: JobLog? = nil, progress: @escaping @Sendable (Double) -> Void) async -> (ok: Bool, diskFull: Bool) {
        let parser = TimeParser(duration: duration, progress)
        let r = await runner.run(Tools.ffmpeg,
                                 ["-hide_banner", "-nostdin", "-y", "-i", input.path] + args + [output.path]) {
            parser.feed($0)
            log?.line($0)
        }
        let full = r.stderr.localizedCaseInsensitiveContains("No space left")
        return (r.status == 0 && FileManager.default.fileExists(atPath: output.path), full)
    }
}

final class TimeParser: @unchecked Sendable {
    private let duration: Double
    private let progress: @Sendable (Double) -> Void
    private let rx = try! NSRegularExpression(pattern: #"time=(\d+):(\d+):(\d+(?:\.\d+)?)"#)

    init(duration: Double, _ progress: @escaping @Sendable (Double) -> Void) {
        self.duration = duration
        self.progress = progress
    }

    func feed(_ line: String) {
        guard duration > 0 else { return }
        let ns = line as NSString
        guard let m = rx.matches(in: line, range: NSRange(location: 0, length: ns.length)).last else { return }
        let t = (Double(ns.substring(with: m.range(at: 1))) ?? 0) * 3600
              + (Double(ns.substring(with: m.range(at: 2))) ?? 0) * 60
              + (Double(ns.substring(with: m.range(at: 3))) ?? 0)
        progress(min(max(t / duration, 0), 1))
    }
}

// MARK: - Errors

enum EngineError: Error, Equatable {
    case cancelled
    case notFound
    case privateVideo
    case botCheck
    case unsupported
    case network
    case disk
    case convert
    case other(String)

    var message: String {
        switch self {
        case .cancelled: return "Téléchargement annulé"
        case .notFound: return "Cette vidéo est introuvable ou a été supprimée."
        case .privateVideo: return "Cette vidéo est privée ou réservée à certains comptes."
        case .botCheck: return "YouTube demande une vérification. Réessaie dans quelques minutes, ou clique sur « Vérifier les mises à jour »."
        case .unsupported: return "Ce lien n'est pas reconnu. Copie l'adresse complète de la vidéo."
        case .network: return "Pas de connexion internet ?"
        case .disk: return "Plus assez de place sur le disque. Libère de l'espace puis réessaie."
        case .convert: return "Le téléchargement a marché, mais la conversion a échoué. Clique sur « Journal » et envoie-le pour qu'on trouve la cause."
        case .other(let s): return s
        }
    }

    static func from(_ stderr: String) -> EngineError {
        let t = stderr.lowercased()
        if t.contains("sign in to confirm") || t.contains("not a bot") { return .botCheck }
        if t.contains("private video") || t.contains("members-only") || t.contains("join this channel") { return .privateVideo }
        if t.contains("video unavailable") || t.contains("http error 404") || t.contains("has been removed") { return .notFound }
        if t.contains("unsupported url") || t.contains("is not a valid url") { return .unsupported }
        if t.contains("getaddrinfo") || t.contains("timed out") || t.contains("network is unreachable")
            || t.contains("nodename nor servname") { return .network }
        if t.contains("no space left") || t.contains("permission denied") { return .disk }
        let lines = stderr.split(separator: "\n").map(String.init)
        if let e = lines.last(where: { $0.hasPrefix("ERROR:") }) {
            return .other(String(e.dropFirst(6)).trimmingCharacters(in: .whitespaces))
        }
        return .other(lines.last ?? "Erreur inconnue")
    }
}

// MARK: - Formatting

enum Fmt {
    static func quality(_ h: Int) -> String {
        switch h {
        case 4000...: return "\(h)p (8K)"
        case 2000...: return "\(h)p (4K)"
        case 1400...: return "\(h)p (2K)"
        case 1000...: return "\(h)p (Full HD)"
        case 700...: return "\(h)p (HD)"
        default: return "\(h)p"
        }
    }

    static func duration(_ s: Double) -> String {
        let t = Int(s.rounded())
        let h = t / 3600, m = (t % 3600) / 60, sec = t % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
    }

    static func speed(_ bps: Double?) -> String? {
        guard let b = bps, b > 0 else { return nil }
        if b < 1_000_000 { return "\(Int((b / 1000).rounded())) Ko/s" }
        let mo = b / 1_000_000
        let f = NumberFormatter()
        f.locale = Locale(identifier: "fr_FR")
        f.maximumFractionDigits = mo < 10 ? 1 : 0
        f.minimumFractionDigits = 0
        return (f.string(from: NSNumber(value: mo)) ?? "\(mo)") + " Mo/s"
    }

    static func gb(_ bytes: Double) -> String {
        let f = NumberFormatter()
        f.locale = Locale(identifier: "fr_FR")
        if bytes < 1e9 {
            return "\(Int((bytes / 1e6).rounded())) Mo"
        }
        f.maximumFractionDigits = bytes < 10e9 ? 1 : 0
        f.minimumFractionDigits = bytes < 10e9 ? 1 : 0
        return (f.string(from: NSNumber(value: bytes / 1e9)) ?? "") + " Go"
    }

    static func eta(_ s: Double?) -> String? {
        guard let s, s > 0 else { return nil }
        if s < 60 { return "reste moins d'une minute" }
        let m = Int((s / 60).rounded())
        if m < 60 { return "reste environ \(m) min" }
        return "reste environ \(m / 60) h \(String(format: "%02d", m % 60))"
    }
}
