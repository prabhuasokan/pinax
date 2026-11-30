import SwiftUI
import AVFoundation
import AppKit
import UniformTypeIdentifiers

// MARK: - App

@main
struct TapeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var m = Model.shared

    var body: some Scene {
        Window("Tape", id: "main") {
            ContentView().environmentObject(m)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New") { m.reset() }.keyboardShortcut("n")
            }
            CommandGroup(replacing: .saveItem) {
                Button("Save…") { m.save() }.keyboardShortcut("s").disabled(!m.isReady)
            }
            CommandMenu("Clip") {
                Button(m.playing ? "Pause" : "Play") { m.togglePlay() }
                    .keyboardShortcut(.space, modifiers: []).disabled(!m.isReady)
                Divider()
                Button("Set Start at Playhead") { m.markIn() }
                    .keyboardShortcut("i", modifiers: []).disabled(!m.isReady)
                Button("Set End at Playhead") { m.markOut() }
                    .keyboardShortcut("o", modifiers: []).disabled(!m.isReady)
                Button("Reset Trim") { m.resetTrim() }
                    .keyboardShortcut("r").disabled(!m.isReady)
                Divider()
                Button("Back 1 Second") { m.nudge(-1) }
                    .keyboardShortcut(.leftArrow, modifiers: []).disabled(!m.isReady)
                Button("Forward 1 Second") { m.nudge(1) }
                    .keyboardShortcut(.rightArrow, modifiers: []).disabled(!m.isReady)
                Button("Back 0.1 Second") { m.nudge(-0.1) }
                    .keyboardShortcut(.leftArrow, modifiers: .option).disabled(!m.isReady)
                Button("Forward 0.1 Second") { m.nudge(0.1) }
                    .keyboardShortcut(.rightArrow, modifiers: .option).disabled(!m.isReady)
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationWillTerminate(_ notification: Notification) { Model.shared.cleanup() }
}

// MARK: - Tools

enum Tools {
    static let dirs = ["/opt/homebrew/bin", "/usr/local/bin",
                       NSHomeDirectory() + "/.local/bin", "/usr/bin", "/bin"]

    static func find(_ name: String) -> URL? {
        dirs.map { URL(fileURLWithPath: $0).appendingPathComponent(name) }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    static var env: [String: String] {
        var e = ProcessInfo.processInfo.environment
        e["PATH"] = (dirs + [e["PATH"] ?? ""]).joined(separator: ":")
        return e
    }
}

/// Splits a pipe's output into lines and delivers them on the main thread.
final class LineReader {
    private var buffer = Data()
    init(_ pipe: Pipe, _ onLine: @escaping (String) -> Void) {
        pipe.fileHandleForReading.readabilityHandler = { [self] h in
            let chunk = h.availableData
            if chunk.isEmpty { h.readabilityHandler = nil; return }
            buffer.append(chunk)
            while let nl = buffer.firstIndex(where: { $0 == 10 || $0 == 13 }) {
                let line = String(decoding: buffer[buffer.startIndex..<nl], as: UTF8.self)
                buffer.removeSubrange(buffer.startIndex...nl)
                if !line.isEmpty { DispatchQueue.main.async { onLine(line) } }
            }
        }
    }
}

// MARK: - Model

enum AudioFormat: Int, CaseIterable {
    case m4a, mp3, wav
    var label: String { ["M4A (AAC)", "MP3", "WAV"][rawValue] }
    var ext: String { ["m4a", "mp3", "wav"][rawValue] }
    var type: UTType { UTType(filenameExtension: ext) ?? .audio }
}

@MainActor
final class Model: ObservableObject {
    static let shared = Model()

    enum Phase: Equatable { case idle, loading(Double), ready }

    @Published var phase: Phase = .idle
    @Published var link = ""
    @Published var error: String?
    @Published var title = ""
    @Published var duration = 0.0
    @Published var start = 0.0
    @Published var end = 0.0
    @Published var time = 0.0
    @Published var playing = false
    @Published var samples: [Float] = []
    @Published var saving = false
    @Published var saved = false

    var isReady: Bool { phase == .ready }

    let player = AVPlayer()
    private var file: URL?
    private var process: Process?
    private var cancelled = false
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("Tape")

    init() {
        player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 60), queue: .main) { [weak self] t in
            MainActor.assumeIsolated { self?.tick(t.seconds) }
        }
        NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.playing = false
                self.seek(self.start)
            }
        }
    }

    // Playback

    private func tick(_ s: Double) {
        guard playing, s.isFinite else { return }
        time = s
        if s >= end {
            player.pause()
            playing = false
            seek(start)
        }
    }

    func seek(_ t: Double) {
        time = t
        player.seek(to: CMTime(seconds: t, preferredTimescale: 6000),
                    toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func togglePlay() {
        guard isReady else { return }
        if playing {
            player.pause()
            playing = false
        } else {
            if time < start || time >= end - 0.02 { seek(start) }
            player.play()
            playing = true
        }
    }

    func pause() {
        player.pause()
        playing = false
    }

    func markIn() { start = min(time, end - 0.1); if time < start { seek(start) } }
    func markOut() { end = max(time, start + 0.1); if time > end { seek(end) } }
    func resetTrim() { start = 0; end = duration }
    func nudge(_ d: Double) { seek(min(max(time + d, start), end)) }

    // Fetching

    func prefillFromClipboard() {
        guard link.isEmpty,
              let s = NSPasteboard.general.string(forType: .string)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
              s.count < 500, s.contains("youtu") else { return }
        link = s
    }

    func fetch() {
        let url = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty else { return }
        guard let ytdlp = Tools.find("yt-dlp"), let ffmpeg = Tools.find("ffmpeg") else {
            error = "Tape needs yt-dlp and ffmpeg — brew install yt-dlp ffmpeg"
            return
        }
        cleanup()
        error = nil
        title = ""
        cancelled = false
        phase = .loading(0)

        let dir = root.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let p = Process()
        p.executableURL = ytdlp
        p.environment = Tools.env
        p.arguments = [
            "--no-playlist", "--no-simulate", "--newline", "--progress",
            "-f", "bestaudio[ext=m4a]/bestaudio",
            "-x", "--audio-format", "m4a",
            "--ffmpeg-location", ffmpeg.deletingLastPathComponent().path,
            "--progress-template",
            "download:P %(progress.downloaded_bytes)s %(progress.total_bytes,progress.total_bytes_estimate)s",
            "--print", "video:T %(title)s",
            "--print", "after_move:F %(filepath)s",
            "-o", dir.path + "/%(id)s.%(ext)s",
            "--", url,
        ]
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err

        var path: String?
        var lastError: String?
        _ = LineReader(out) { [weak self] line in
            guard let self else { return }
            let body = String(line.dropFirst(2))
            switch line.prefix(2) {
            case "P ":
                let n = body.split(separator: " ").compactMap { Double($0) }
                if n.count == 2, n[1] > 0, case .loading = self.phase {
                    self.phase = .loading(min(n[0] / n[1], 1))
                }
            case "T ": self.title = body
            case "F ": path = body
            default: break
            }
        }
        _ = LineReader(err) { line in
            if line.hasPrefix("ERROR:") { lastError = line }
        }

        p.terminationHandler = { [weak self] proc in
            // Give the pipe readers a moment to flush their last lines.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                guard let self, self.process === proc else { return }
                self.process = nil
                if self.cancelled { return }
                if proc.terminationStatus == 0, let path, FileManager.default.fileExists(atPath: path) {
                    Task { await self.load(URL(fileURLWithPath: path)) }
                } else {
                    self.phase = .idle
                    self.error = Self.friendly(lastError)
                }
            }
        }

        do {
            try p.run()
            process = p
        } catch {
            phase = .idle
            self.error = error.localizedDescription
        }
    }

    private static func friendly(_ e: String?) -> String {
        guard var e else { return "Couldn’t get audio from that link." }
        e = e.replacingOccurrences(of: "ERROR: ", with: "")
        if let r = e.range(of: #"^\[[^\]]+\] [^:]+: "#, options: .regularExpression) { e.removeSubrange(r) }
        return e.count > 120 ? String(e.prefix(117)) + "…" : e
    }

    func cancel() {
        cancelled = true
        process?.terminate()
        process = nil
        phase = .idle
    }

    private func load(_ url: URL) async {
        let asset = AVURLAsset(url: url)
        let d = (try? await asset.load(.duration))?.seconds ?? 0
        guard d > 0 else { phase = .idle; error = "That audio couldn’t be opened."; return }
        file = url
        duration = d
        start = 0
        end = d
        time = 0
        samples = []
        player.replaceCurrentItem(with: AVPlayerItem(asset: asset))
        phase = .ready
        let s = await Task.detached(priority: .userInitiated) { await Waveform.read(url, buckets: 260, duration: d) }.value
        if file == url { samples = s }
    }

    func reset() {
        cancel()
        pause()
        player.replaceCurrentItem(with: nil)
        cleanup()
        link = ""
        error = nil
        title = ""
        samples = []
    }

    func cleanup() {
        file = nil
        try? FileManager.default.removeItem(at: root)
    }

    // Saving

    private var lastFormat: AudioFormat {
        get { AudioFormat(rawValue: UserDefaults.standard.integer(forKey: "format")) ?? .m4a }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "format") }
    }

    func save() {
        guard isReady, let src = file, !saving else { return }
        pause()
        let panel = NSSavePanel()
        let picker = FormatPicker(panel: panel, initial: lastFormat)
        panel.accessoryView = picker.view
        panel.nameFieldStringValue = (title.isEmpty ? "Clip" : title.replacingOccurrences(of: "/", with: "-")) + "." + lastFormat.ext
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false

        let done: (NSApplication.ModalResponse) -> Void = { [weak self] r in
            guard let self, r == .OK, let dst = panel.url else { return }
            self.lastFormat = picker.format
            Task { await self.export(src, to: dst, as: picker.format) }
        }
        // A free-standing panel: the window is too short to host a sheet.
        panel.begin(completionHandler: done)
    }

    private func export(_ src: URL, to dst: URL, as format: AudioFormat) async {
        guard let ffmpeg = Tools.find("ffmpeg") else { return }
        saving = true
        defer { saving = false }

        let whole = start <= 0.001 && end >= duration - 0.001
        var args = ["-y", "-v", "error"]
        if !whole { args += ["-ss", String(format: "%.3f", start), "-t", String(format: "%.3f", end - start)] }
        args += ["-i", src.path, "-vn", "-map_metadata", "-1", "-metadata", "title=\(title)"]
        switch format {
        case .m4a: args += whole ? ["-c:a", "copy"] : ["-c:a", "aac", "-b:a", "256k"]
        case .mp3: args += ["-c:a", "libmp3lame", "-q:a", "0"]
        case .wav: args += ["-c:a", "pcm_s16le"]
        }
        args.append(dst.path)

        let ok: Bool = await withCheckedContinuation { c in
            let p = Process()
            p.executableURL = ffmpeg
            p.arguments = args
            p.environment = Tools.env
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            p.terminationHandler = { c.resume(returning: $0.terminationStatus == 0) }
            do { try p.run() } catch { c.resume(returning: false) }
        }
        if ok {
            saved = true
            try? await Task.sleep(for: .seconds(1.6))
            saved = false
        } else {
            NSSound.beep()
        }
    }
}

/// The little “Format” popup that rides along in the save panel.
final class FormatPicker: NSObject {
    let view: NSView
    private let popup: NSPopUpButton
    private weak var panel: NSSavePanel?
    var format: AudioFormat { AudioFormat(rawValue: popup.indexOfSelectedItem) ?? .m4a }

    init(panel: NSSavePanel, initial: AudioFormat) {
        self.panel = panel
        popup = NSPopUpButton(frame: .zero, pullsDown: false)
        popup.addItems(withTitles: AudioFormat.allCases.map(\.label))
        popup.selectItem(at: initial.rawValue)
        let label = NSTextField(labelWithString: "Format:")
        let stack = NSStackView(views: [label, popup])
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 10, left: 20, bottom: 10, right: 20)
        view = stack
        super.init()
        popup.target = self
        popup.action = #selector(changed)
        panel.allowedContentTypes = [initial.type]
    }

    @objc private func changed() {
        guard let panel else { return }
        panel.allowedContentTypes = [format.type]
        let base = (panel.nameFieldStringValue as NSString).deletingPathExtension
        panel.nameFieldStringValue = base + "." + format.ext
    }
}

// MARK: - Waveform

enum Waveform {
    static func read(_ url: URL, buckets: Int, duration: Double) async -> [Float] {
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .audio).first,
              let reader = try? AVAssetReader(asset: asset) else { return [] }
        let rate = 8000.0
        let output = AVAssetReaderAudioMixOutput(audioTracks: [track], audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
            AVSampleRateKey: rate,
            AVNumberOfChannelsKey: 1,
        ])
        reader.add(output)
        guard reader.startReading() else { return [] }

        let per = max(1, Int(duration * rate) / buckets)
        var sums = [Float](repeating: 0, count: buckets)
        var counts = [Int](repeating: 0, count: buckets)
        var i = 0
        while let buf = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(buf) else { continue }
            let len = CMBlockBufferGetDataLength(block)
            var floats = [Float](repeating: 0, count: len / 4)
            floats.withUnsafeMutableBytes {
                _ = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: len, destination: $0.baseAddress!)
            }
            for f in floats {
                let b = min(i / per, buckets - 1)
                sums[b] += f * f
                counts[b] += 1
                i += 1
            }
        }
        var rms = zip(sums, counts).map { $1 > 0 ? sqrtf($0 / Float($1)) : 0 }
        let peak = rms.max() ?? 0
        if peak > 0 { rms = rms.map { powf($0 / peak, 0.7) } }
        return rms
    }
}

// MARK: - Views

struct ContentView: View {
    @EnvironmentObject var m: Model

    var body: some View {
        Group {
            switch m.phase {
            case .idle: LinkView()
            case .loading(let p): LoadingView(progress: p)
            case .ready: ClipView()
            }
        }
        .frame(width: 560, height: 158)
        .background(Material.ultraThin)
        .background(Color.black.opacity(0.55))
        .preferredColorScheme(.dark)
        .dropDestination(for: URL.self) { urls, _ in
            guard let u = urls.first else { return false }
            m.reset()
            m.link = u.absoluteString
            m.fetch()
            return true
        }
    }
}

struct LinkView: View {
    @EnvironmentObject var m: Model
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 10) {
            TextField("", text: $m.link, prompt: Text("Paste a YouTube link").foregroundStyle(.white.opacity(0.35)))
                .textFieldStyle(.plain)
                .font(.system(size: 17))
                .multilineTextAlignment(.center)
                .focused($focused)
                .onSubmit { m.fetch() }
            Text(m.error ?? (m.link.isEmpty ? " " : "Return"))
                .font(.system(size: 11))
                .foregroundStyle(m.error == nil ? Color.white.opacity(0.3) : Color(red: 1, green: 0.45, blue: 0.4))
                .lineLimit(2)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 44)
        .onAppear {
            m.prefillFromClipboard()
            focused = true
        }
    }
}

struct LoadingView: View {
    @EnvironmentObject var m: Model
    let progress: Double

    var body: some View {
        VStack(spacing: 14) {
            Text(m.title.isEmpty ? "Fetching…" : m.title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white.opacity(0.6))
                .lineLimit(1).truncationMode(.middle)
            ProgressView(value: progress)
                .progressViewStyle(.linear)
                .tint(.white.opacity(0.85))
                .frame(width: 220)
            Button("Cancel") { m.cancel() }
                .buttonStyle(PillButton())
                .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 40)
    }
}

struct ClipView: View {
    @EnvironmentObject var m: Model

    var body: some View {
        VStack(spacing: 12) {
            Text(m.title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white.opacity(0.6))
                .lineLimit(1).truncationMode(.middle)
                .padding(.horizontal, 60)
            TrimBar()
            HStack(spacing: 10) {
                Button { m.togglePlay() } label: {
                    Image(systemName: m.playing ? "pause.fill" : "play.fill")
                        .font(.system(size: 14))
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.white.opacity(0.9))
                Text(clock(m.time))
                    .foregroundStyle(.white.opacity(0.85))
                Spacer()
                Text(clock(m.end - m.start))
                    .foregroundStyle(.white.opacity(0.4))
                Button(m.saved ? "Saved" : "Save…") { m.save() }
                    .buttonStyle(PillButton(accent: true))
                    .disabled(m.saving)
            }
            .font(.system(size: 11, weight: .medium).monospacedDigit())
        }
        .padding(.horizontal, 18)
        .padding(.top, 14)
    }
}

func clock(_ t: Double) -> String {
    let t = max(0, t.isFinite ? t : 0)
    let whole = Int(t), tenth = Int((t - Double(whole)) * 10)
    let h = whole / 3600, mm = whole / 60 % 60, ss = whole % 60
    return h > 0 ? String(format: "%d:%02d:%02d.%d", h, mm, ss, tenth)
                 : String(format: "%d:%02d.%d", mm, ss, tenth)
}

struct PillButton: ButtonStyle {
    var accent = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration c: Configuration) -> some View {
        c.label
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(accent ? Color.black : Color.white.opacity(0.85))
            .padding(.horizontal, 12).padding(.vertical, 4)
            .background(Capsule().fill(accent ? Color.trim : Color.white.opacity(0.14)))
            .opacity(c.isPressed ? 0.7 : enabled ? 1 : 0.5)
    }
}

extension Color {
    static let trim = Color(red: 1.0, green: 0.78, blue: 0.13)
}

// MARK: - Trim bar (QuickTime-style)

struct TrimBar: View {
    @EnvironmentObject var m: Model
    @State private var drag: Target?
    private enum Target { case start, end, scrub }

    private let height: CGFloat = 48
    private let handle: CGFloat = 11
    private let border: CGFloat = 3

    var body: some View {
        GeometryReader { g in
            let w = g.size.width
            let track = w - handle * 2
            let x: (Double) -> CGFloat = { handle + CGFloat($0 / max(m.duration, 0.001)) * track }
            let t: (CGFloat) -> Double = { Double(min(max(($0 - handle) / track, 0), 1)) * m.duration }
            let sx = x(m.start), ex = x(m.end)

            ZStack(alignment: .topLeading) {
                // track
                RoundedRectangle(cornerRadius: 5)
                    .fill(Color.white.opacity(0.06))
                    .frame(width: track, height: height)
                    .offset(x: handle)
                WaveformShape(samples: m.samples)
                    .fill(Color.white.opacity(0.75))
                    .frame(width: track, height: height - border * 2 - 8)
                    .offset(x: handle, y: border + 4)
                    .animation(.easeOut(duration: 0.35), value: m.samples.count)
                // dim outside the selection
                Rectangle().fill(Color.black.opacity(0.55))
                    .frame(width: max(0, sx - handle), height: height)
                    .offset(x: handle)
                Rectangle().fill(Color.black.opacity(0.55))
                    .frame(width: max(0, w - handle - ex), height: height)
                    .offset(x: ex)
                // yellow frame + handles
                TrimFrame(handle: handle, border: border)
                    .fill(Color.trim, style: FillStyle(eoFill: true))
                    .frame(width: ex - sx + handle * 2, height: height)
                    .offset(x: sx - handle)
                grip.offset(x: sx - handle / 2 - 1, y: height / 2 - 7)
                grip.offset(x: ex + handle / 2 - 1, y: height / 2 - 7)
                // playhead
                Capsule().fill(Color.white)
                    .frame(width: 2, height: height + 6)
                    .shadow(color: .black.opacity(0.5), radius: 1)
                    .offset(x: x(m.time) - 1, y: -3)
            }
            .frame(width: w, height: height, alignment: .topLeading)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { v in
                        if drag == nil {
                            let px = v.startLocation.x
                            let nearStart = px >= sx - handle - 6 && px <= sx + 4
                            let nearEnd = px >= ex - 4 && px <= ex + handle + 6
                            if nearStart && nearEnd { drag = px < (sx + ex) / 2 ? .start : .end }
                            else if nearStart { drag = .start }
                            else if nearEnd { drag = .end }
                            else { drag = .scrub }
                            if drag != .scrub { m.pause() }
                        }
                        let now = t(v.location.x)
                        switch drag {
                        case .start:
                            m.start = max(0, min(now, m.end - 0.1))
                            m.seek(m.start)
                        case .end:
                            m.end = min(m.duration, max(now, m.start + 0.1))
                            m.seek(m.end)
                        default:
                            m.seek(min(max(now, m.start), m.end))
                        }
                    }
                    .onEnded { _ in
                        if drag == .end { m.seek(m.start) }
                        drag = nil
                    }
            )
        }
        .frame(height: height)
    }

    private var grip: some View {
        Capsule().fill(Color.black.opacity(0.45)).frame(width: 2, height: 14)
    }
}

struct TrimFrame: Shape {
    let handle: CGFloat
    let border: CGFloat
    func path(in r: CGRect) -> Path {
        var p = Path(roundedRect: r, cornerRadius: 6)
        let inner = CGRect(x: r.minX + handle, y: r.minY + border,
                           width: max(0, r.width - handle * 2), height: r.height - border * 2)
        p.addRoundedRect(in: inner, cornerSize: CGSize(width: 2, height: 2))
        return p
    }
}

struct WaveformShape: Shape {
    var samples: [Float]
    func path(in r: CGRect) -> Path {
        var p = Path()
        let mid = r.midY
        guard !samples.isEmpty else {
            p.addRect(CGRect(x: r.minX, y: mid - 0.5, width: r.width, height: 1))
            return p
        }
        let step = r.width / CGFloat(samples.count)
        let bar = max(1, step * 0.55)
        for (i, s) in samples.enumerated() {
            let h = max(1, CGFloat(s) * r.height)
            p.addRoundedRect(in: CGRect(x: r.minX + CGFloat(i) * step, y: mid - h / 2, width: bar, height: h),
                             cornerSize: CGSize(width: bar / 2, height: bar / 2))
        }
        return p
    }
}
