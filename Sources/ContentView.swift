import SwiftUI
import AppKit

struct ContentView: View {
    @EnvironmentObject var d: Downloader
    @FocusState private var linkFocused: Bool

    static let size = CGSize(width: 560, height: 640)

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 16) {
                linkRow
                videoCard
                options
                Spacer(minLength: 0)
                statusArea
            }
            .padding(20)
            .background(alignment: .topLeading) { crow }
            .clipped()
            Divider()
            footer
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .onAppear { d.pasteIfUseful() }
    }

    // MARK: Link

    private var linkRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                TextField("Colle ici le lien de la vidéo", text: $d.link)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.large)
                    .focused($linkFocused)
                    .onSubmit { d.analyse() }
                    .onChange(of: d.link) { _ in d.linkChanged() }
                    .disabled(d.phase == .downloading)
                if d.phase == .analysing {
                    Button("Annuler") { d.cancel() }.controlSize(.large)
                } else {
                    Button("Analyser") { d.analyse() }
                        .controlSize(.large)
                        .keyboardShortcut(d.phase == .empty ? KeyboardShortcut.defaultAction : KeyboardShortcut("a", modifiers: [.command, .shift]))
                        .disabled(d.link.trimmingCharacters(in: .whitespaces).isEmpty || d.phase == .downloading)
                }
            }
            if let e = d.analyseError {
                Label(e, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: Video

    private var videoCard: some View {
        HStack(alignment: .center, spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.15))
                if let img = d.thumbnail {
                    Image(nsImage: img).resizable().aspectRatio(contentMode: .fill)
                } else if d.phase == .analysing {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: d.info == nil ? "play.rectangle" : "photo")
                        .font(.system(size: 26)).foregroundStyle(.secondary)
                }
            }
            .frame(width: 160, height: 90)
            .clipShape(RoundedRectangle(cornerRadius: 8))

            VStack(alignment: .leading, spacing: 6) {
                if let info = d.info {
                    Text(info.title)
                        .font(.headline)
                        .lineLimit(2)
                        .help(info.title)
                    Text(videoDetails(info)).foregroundStyle(.secondary)
                } else if d.phase == .analysing {
                    Text("Analyse de la vidéo…").font(.headline)
                    Text("Recherche des qualités disponibles").foregroundStyle(.secondary)
                } else {
                    Text("Aucune vidéo").font(.headline).foregroundStyle(.secondary)
                    Text("Colle un lien YouTube puis clique sur « Analyser »")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.secondary.opacity(0.07)))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.secondary.opacity(0.18)))
    }

    private func videoDetails(_ info: VideoInfo) -> String {
        var parts: [String] = []
        if info.duration > 0 { parts.append(Fmt.duration(info.duration)) }
        if let h = info.heights.first { parts.append("jusqu'à " + Fmt.quality(h)) }
        if info.isLive { parts.append("en direct") }
        return parts.joined(separator: " · ")
    }

    // MARK: Options

    private var optionsDisabled: Bool { d.phase == .downloading || d.phase == .analysing }

    private var options: some View {
        Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 14) {
            GridRow {
                label("Format")
                Picker("", selection: $d.kind) {
                    ForEach(MediaKind.allCases) { k in
                        Text(k == .video ? "Vidéo" : "Son seul").tag(k)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .modifier(NoFocusRing())
                .frame(width: 260)
            }
            GridRow {
                label("Qualité")
                Picker("", selection: $d.quality) {
                    ForEach(d.qualityChoices, id: \.self) { q in Text(d.label(q)).tag(q) }
                }
                .labelsHidden()
                .frame(width: 260)
                .disabled(d.kind == .audio || d.info == nil)
            }
            GridRow {
                label("Compatibilité")
                VStack(alignment: .leading, spacing: 3) {
                    if d.kind == .audio {
                        Text("Compression .M4A")
                    } else {
                        Picker("", selection: $d.compatible) {
                            Text("Compression .MP4").tag(true)
                            Text("Brut .MKV").tag(false)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .modifier(NoFocusRing())
                        .frame(width: 300)
                        .help("Compression : .MP4 qui s'ouvre dans QuickTime, Premiere Pro et sur iPhone. Les vidéos en VP9 ou AV1 sont reconverties avec la puce du Mac, sans perte visible.\nBrut : le fichier de YouTube tel quel (.MKV, VP9 ou AV1), sans aucune reconversion. Premiere Pro ne l'ouvre pas.")
                    }
                    Text(d.kind == .audio ? "Son en AAC, s'ouvre dans tous les logiciels"
                         : d.compatible ? "S'ouvre dans tous les logiciels, reconverti si besoin"
                         : "Fichier YouTube tel quel, sans reconversion")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            GridRow {
                label("Enregistrer dans")
                HStack(spacing: 8) {
                    Image(systemName: "folder").foregroundStyle(.secondary)
                    Text(d.destinationLabel)
                        .lineLimit(1).truncationMode(.middle)
                        .help(d.destination.path)
                    Button("Changer…") { chooseDestination() }
                    if !d.isDefaultDestination {
                        Button("Bureau") { d.resetDestination() }.help("Revenir au Bureau")
                    }
                }
                .disabled(d.phase == .downloading)
            }
            GridRow {
                label("Taille")
                sizeRow
            }
        }
        .disabled(optionsDisabled)
        // Same soft halo as the bottom texts, so the size line stays readable over the crow.
        .compositingGroup()
        .shadow(color: Color(nsColor: .windowBackgroundColor), radius: 1)
        .shadow(color: Color(nsColor: .windowBackgroundColor), radius: 3)
        .shadow(color: Color(nsColor: .windowBackgroundColor), radius: 6)
    }

    @ViewBuilder private var sizeRow: some View {
        if let e = d.estimate {
            let free = d.freeSpace
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Image(systemName: d.hasRoom ? "checkmark.circle" : "exclamationmark.triangle.fill")
                        .foregroundStyle(d.hasRoom ? Color.green : Color.orange)
                    Text("Environ \(Fmt.gb(e.final))")
                    if let free { Text("· il reste \(Fmt.gb(free))").foregroundStyle(.secondary) }
                }
                if !d.hasRoom {
                    Text("Pas assez de place : il faut environ \(Fmt.gb(e.needed)) libres pendant le téléchargement")
                        .font(.caption).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                } else if e.needed > e.final * 1.05 {
                    Text("Il faut environ \(Fmt.gb(e.needed)) libres pendant la conversion")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .help("Estimation d'après les informations de YouTube")
        } else {
            Text(d.info == nil ? "Après l'analyse" : "Inconnue").foregroundStyle(.secondary)
        }
    }

    private func label(_ s: String) -> some View {
        Text(s).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
    }

    // MARK: Status

    @ViewBuilder private var statusArea: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch d.phase {
            case .downloading:
                downloadingView
            case .finished(let file):
                finishedView(file)
            case .failed(let message):
                failedView(message)
            default:
                Button { d.download() } label: {
                    Text("Télécharger").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(d.phase == .ready ? KeyboardShortcut.defaultAction : KeyboardShortcut("d", modifiers: [.command]))
                .disabled(d.phase != .ready || !d.hasRoom)
            }
        }
        .frame(height: 110, alignment: .bottom)
        .compositingGroup()
        .shadow(color: Color(nsColor: .windowBackgroundColor), radius: 1)
        .shadow(color: Color(nsColor: .windowBackgroundColor), radius: 3)
        .shadow(color: Color(nsColor: .windowBackgroundColor), radius: 6)
    }

    private var downloadingView: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(stepText).font(.headline)
                if d.progress.stages > 1 {
                    Text("étape \(d.progress.stage) sur \(d.progress.stages)").foregroundStyle(.secondary)
                }
                Spacer()
                Text("\(Int((d.progress.fraction * 100).rounded(.down))) %").monospacedDigit().foregroundStyle(.secondary)
            }
            ProgressView(value: min(max(d.progress.fraction, 0), 1))
                .animation(.linear(duration: 0.5), value: d.progress.fraction)
            HStack {
                Text(detailText).font(.callout).foregroundStyle(.secondary).monospacedDigit()
                Spacer()
                Button("Annuler") { d.cancel() }
            }
        }
    }

    private var stepText: String {
        switch d.progress.step {
        case .video: return "Téléchargement de l'image"
        case .audio: return "Téléchargement du son"
        case .convert: return d.kind == .audio ? "Préparation du .M4A" : "Conversion en .MP4"
        }
    }

    private var detailText: String {
        let p = d.progress
        if p.step == .convert {
            return [Fmt.eta(p.eta) ?? "Calcul du temps restant…", "laisse l'app ouverte"].joined(separator: " · ")
        }
        var parts: [String] = []
        if let done = p.done, let total = p.total, total > 1 {
            parts.append("\(Fmt.gb(done)) sur \(Fmt.gb(total))")
        }
        parts.append(Fmt.speed(p.speed) ?? "mesure de la vitesse…")
        if let e = Fmt.eta(p.eta) { parts.append(e) }
        return p.done == nil ? "Connexion à YouTube…" : parts.joined(separator: " · ")
    }

    private func finishedView(_ file: URL) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "checkmark.circle.fill").font(.system(size: 26)).foregroundStyle(.green)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Terminé").font(.headline)
                    Text(file.lastPathComponent).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
            }
            HStack {
                Button("Afficher dans le Finder") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
                    .keyboardShortcut(.defaultAction)
                Button("Ouvrir") { NSWorkspace.shared.open(file) }
                Spacer()
                Button("Télécharger à nouveau") { d.download() }
            }
            .controlSize(.large)
        }
    }

    private func failedView(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 22)).foregroundStyle(.orange)
                Text(message).fixedSize(horizontal: false, vertical: true).lineLimit(3)
            }
            HStack {
                Spacer()
                Button("Réessayer") { d.download() }.controlSize(.large).keyboardShortcut(.defaultAction)
            }
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 8) {
            switch d.engine {
            case .checking:
                ProgressView().controlSize(.mini)
                Text("Vérification du moteur de téléchargement…")
            case .ready(let v):
                Image(systemName: "checkmark.seal").foregroundStyle(.secondary)
                Text("Moteur à jour (\(v))")
            case .updated(let v):
                Image(systemName: "arrow.down.circle").foregroundStyle(.green)
                Text("Moteur mis à jour (\(v))")
            case .offline(let v):
                Image(systemName: "wifi.slash").foregroundStyle(.secondary)
                Text(v.map { "Mise à jour impossible, version \($0)" } ?? "Mise à jour impossible")
            case .missing:
                Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                Text("Moteur introuvable, réinstalle l'app")
            }
            Spacer()
            Button("Journal") {
                let f = Tools.logFile
                if FileManager.default.fileExists(atPath: f.path) {
                    NSWorkspace.shared.activateFileViewerSelecting([f])
                } else {
                    NSWorkspace.shared.open(f.deletingLastPathComponent().deletingLastPathComponent())
                }
            }
            .buttonStyle(.link)
            .help("Montre le journal du dernier téléchargement, à envoyer en cas de problème")
            Text("·")
            Button("Vérifier les mises à jour") { Task { await d.prepareEngine() } }
                .buttonStyle(.link)
                .disabled(d.engine == .checking || d.isBusy)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
    }

    // MARK: Crow

    private static let crowImage: NSImage? = Bundle.main.url(forResource: "crow", withExtension: "png")
        .flatMap { NSImage(contentsOf: $0) }

    // The 822 crow, placed as on Lucas's mockup: white lines in dark mode, black in light mode,
    // head and "822" under the options, body cropped by the bottom of the panel.
    // Measured on the mockup: crow width = 1.26 x panel width, origin (-0.36, +0.575) x panel width.
    @ViewBuilder private var crow: some View {
        if let img = Self.crowImage {
            GeometryReader { g in
                let w = g.size.width
                let cw = w * 1.26
                let ch = cw * img.size.height / max(img.size.width, 1)
                Image(nsImage: img)
                    .renderingMode(.template)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: cw, height: ch)
                    .foregroundStyle(Color.primary.opacity(Self.crowOpacity))
                    .offset(x: -w * 0.36, y: w * 0.575)
                    .frame(width: w, height: g.size.height, alignment: .topLeading)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    private static var crowOpacity: Double { 0.32 }

    @MainActor private func chooseDestination() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Choisir"
        panel.message = "Où enregistrer les vidéos ?"
        panel.directoryURL = d.destination
        if panel.runModal() == .OK, let url = panel.url { d.setDestination(url) }
    }
}

/// Hides the blue keyboard-focus ring around segmented controls (macOS 14+).
struct NoFocusRing: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 14.0, *) { content.focusEffectDisabled() } else { content }
    }
}
