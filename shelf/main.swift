// Shelf — a tiny window showing your last 10 screenshots. Drag them anywhere.
import SwiftUI
import AppKit
import ImageIO
import CoreServices

// MARK: - Model

struct Shot: Identifiable, Equatable {
    let url: URL
    let date: Date
    var id: URL { url }
}

@MainActor
final class ShotStore: ObservableObject {
    @Published var shots: [Shot] = []
    let folder: URL
    private var source: DispatchSourceFileSystemObject?
    private var pending: DispatchWorkItem?

    static let limit = 10
    static let exts: Set<String> = ["png", "jpg", "jpeg", "heic", "tiff"]

    init() {
        folder = ShotStore.screenshotFolder()
        reload()
        watch()
    }

    /// Where macOS saves screenshots (falls back to Desktop).
    static func screenshotFolder() -> URL {
        let raw = UserDefaults(suiteName: "com.apple.screencapture")?.string(forKey: "location")
        let path = (raw.map { ($0 as NSString).expandingTildeInPath }) ?? ""
        var isDir: ObjCBool = false
        if !path.isEmpty, FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue {
            return URL(fileURLWithPath: path)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop")
    }

    static func isScreenshot(_ url: URL) -> Bool {
        let name = url.lastPathComponent
        if name.hasPrefix("Screenshot") || name.hasPrefix("Screen Shot") || name.hasPrefix("CleanShot") { return true }
        if let item = MDItemCreateWithURL(nil, url as CFURL),
           let flag = MDItemCopyAttribute(item, "kMDItemIsScreenCapture" as CFString) as? Bool {
            return flag
        }
        return false
    }

    func reload() {
        let keys: [URLResourceKey] = [.creationDateKey, .isRegularFileKey]
        let items = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? []
        let found = items
            .filter { ShotStore.exts.contains($0.pathExtension.lowercased()) && ShotStore.isScreenshot($0) }
            .compactMap { url -> Shot? in
                let v = try? url.resourceValues(forKeys: Set(keys))
                guard v?.isRegularFile == true else { return nil }
                return Shot(url: url, date: v?.creationDate ?? .distantPast)
            }
            .sorted { $0.date > $1.date }
            .prefix(ShotStore.limit)
        let next = Array(found)
        if next != shots { withAnimation(.easeOut(duration: 0.2)) { shots = next } }
    }

    /// Watch the folder and refresh (debounced) whenever it changes.
    private func watch() {
        let fd = open(folder.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
        src.setEventHandler { [weak self] in
            guard let self else { return }
            self.pending?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.reload() }
            self.pending = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
        }
        src.setCancelHandler { close(fd) }
        src.resume()
        source = src
    }
}

// MARK: - Thumbnails

enum Thumbs {
    static let cache = NSCache<NSString, NSImage>()

    static func load(_ url: URL, maxPixel: Int = 480) async -> NSImage? {
        let key = "\(maxPixel)|\(url.path)" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        return await Task.detached(priority: .userInitiated) {
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            let opts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            ]
            guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
            let img = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            cache.setObject(img, forKey: key)
            return img
        }.value
    }
}

// MARK: - Views

struct Tile: View {
    let shot: Shot
    var onTap: () -> Void = {}
    @State private var image: NSImage?
    @State private var hover = false

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(0.5))
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
                    .clipped()
            }
        }
        .aspectRatio(16.0 / 10.0, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.white.opacity(hover ? 0.5 : 0.08), lineWidth: 1))
        .scaleEffect(hover ? 1.02 : 1)
        .animation(.easeOut(duration: 0.12), value: hover)
        .onHover { hover = $0 }
        .help(shot.url.lastPathComponent)
        .onDrag { NSItemProvider(contentsOf: shot.url) ?? NSItemProvider() } preview: {
            if let image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fit).frame(width: 160)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            }
        }
        .onTapGesture { onTap() }
        .contextMenu {
            Button("Open") { NSWorkspace.shared.open(shot.url) }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([shot.url]) }
            Button("Copy") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.writeObjects([shot.url as NSURL])
            }
        }
        .task(id: shot.url) { image = await Thumbs.load(shot.url) }
    }
}

/// The enlarged view of one screenshot. Click it to go back; drag it out like a tile.
struct ZoomView: View {
    let shot: Shot
    let close: () -> Void
    @State private var image: NSImage?
    @State private var thumb: NSImage?

    var body: some View {
        VStack(spacing: 8) {
            ZStack {
                if let img = image ?? thumb {
                    Image(nsImage: img)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .shadow(color: .black.opacity(0.25), radius: 8, y: 2)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .onTapGesture { close() }
            .onDrag { NSItemProvider(contentsOf: shot.url) ?? NSItemProvider() }

            HStack(spacing: 10) {
                Button(action: close) { Image(systemName: "chevron.left") }
                    .help("Back")
                Text(shot.date, format: .dateTime.month(.abbreviated).day().hour().minute())
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Spacer()
                Button { NSWorkspace.shared.activateFileViewerSelecting([shot.url]) } label: {
                    Image(systemName: "folder")
                }.help("Show in Finder")
                Button { NSWorkspace.shared.open(shot.url) } label: {
                    Image(systemName: "arrow.up.forward.square")
                }.help("Open")
            }
            .buttonStyle(.plain)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.secondary)
            .padding(.trailing, 30) // clear the quit button
        }
        .padding(12)
        .onExitCommand { close() }
        .task(id: shot.url) {
            thumb = await Thumbs.load(shot.url)               // instant, already cached
            image = await Thumbs.load(shot.url, maxPixel: 2400) // sharp
        }
    }
}

struct ShelfView: View {
    @ObservedObject var store: ShotStore
    @State private var zoomed: Shot?

    private func setZoom(_ s: Shot?) {
        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { zoomed = s }
    }

    var body: some View {
        Group {
            if let zoomed {
                ZoomView(shot: zoomed) { setZoom(nil) }
                    .transition(.scale(scale: 0.6).combined(with: .opacity))
            } else if store.shots.isEmpty {
                Text("No screenshots yet")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(store.shots) { s in Tile(shot: s) { setZoom(s) } }
                    }
                    .padding(10)
                }
                .scrollIndicators(.never)
                .transition(.opacity)
            }
        }
        .frame(width: zoomed == nil ? 240 : 640, height: zoomed == nil ? 520 : 460)
        .overlay(alignment: .bottomTrailing) {
            Button { NSApp.terminate(nil) } label: {
                Image(systemName: "power").font(.system(size: 10, weight: .semibold))
                    .padding(6).background(.ultraThinMaterial, in: Circle())
            }
            .buttonStyle(.plain).foregroundStyle(.secondary).padding(8)
            .help("Quit Shelf")
        }
        .onAppear { zoomed = nil; store.reload() }
    }
}

struct VisualEffect: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .hudWindow
        v.blendingMode = .behindWindow
        v.state = .active
        return v
    }
    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

// MARK: - App

@main
struct ShelfApp: App {
    @StateObject private var store = ShotStore()

    var body: some Scene {
        MenuBarExtra("Shelf", systemImage: "photo.stack") {
            ShelfView(store: store)
        }
        .menuBarExtraStyle(.window)
    }
}
