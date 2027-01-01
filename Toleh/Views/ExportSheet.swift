import SwiftUI
import TolehCore
import TolehMedia
import UniformTypeIdentifiers

struct ExportSheet: View {
    let editor: Editor
    @Environment(\.dismiss) private var dismiss
    @AppStorage("exportShort") private var short = 1080
    @AppStorage("exportCodec") private var codec = ExportSettings.Codec.h265.rawValue
    @State private var phase = Phase.asking
    @State private var job: Task<Void, Never>?

    private enum Phase: Equatable {
        case asking, working(Double, URL), done(URL), failed(String)
        var isWorking: Bool { if case .working = self { true } else { false } }
    }

    private var settings: ExportSettings { ExportSettings(short: short, codec: .init(rawValue: codec) ?? .h265) }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            switch phase {
            case .asking: asking
            case .working(let p, let url):
                Text("Exporting “\(url.lastPathComponent)”").font(.headline)
                ProgressView(value: p)
                HStack {
                    Text("\(Int(p * 100))%").monospacedDigit().foregroundStyle(.secondary)
                    Spacer()
                    Button("Cancel", role: .cancel) { job?.cancel() }.keyboardShortcut(.cancelAction)
                }
            case .done(let url):
                Label("Your video is ready", systemImage: "checkmark.circle.fill").font(.headline).foregroundStyle(.primary, Tone.accent)
                Text(url.lastPathComponent).foregroundStyle(.secondary)
                HStack {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                    ShareLink(item: url)
                    Spacer()
                    Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
                }
            case .failed(let why):
                Label("The export didn’t work", systemImage: "exclamationmark.triangle.fill").font(.headline)
                Text(why).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Spacer()
                    Button("Close", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                    Button("Try Again") { phase = .asking }.keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(22)
        .frame(width: 400)
        .interactiveDismissDisabled(phase.isWorking)
    }

    @ViewBuilder private var asking: some View {
        let s = editor.project.shape.size(short: short), rate = Exporter.frameRate(editor.project, editor.sources)
        Text("Export Video").font(.headline)
        Form {
            Picker("Size", selection: $short) {
                Text("Full HD").tag(1080)
                Text("2.7K").tag(1440)
                Text("4K").tag(2160)
            }
            Picker("Format", selection: $codec) {
                Text("H.265, smaller file").tag(ExportSettings.Codec.h265.rawValue)
                Text("H.264, plays anywhere").tag(ExportSettings.Codec.h264.rawValue)
            }
            LabeledContent("Result") {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(String(s.width)) × \(String(s.height)), \(rate.formatted(.number.precision(.fractionLength(0...2)))) frames a second")
                    Text("\(Clock.text(editor.project.duration)), about \(settings.bytes(for: editor.project, frameRate: rate).formatted(.byteCount(style: .file)))")
                }
                .foregroundStyle(.secondary)
            }
        }
        if editor.isSongMissing, let name = editor.project.music?.song.name {
            Label { Text("The file of “\(name)” can’t be found, so there will be no music.").fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Tone.accent) }.foregroundStyle(.secondary)
        }
        HStack {
            Spacer()
            Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
            Button("Export…", action: start).keyboardShortcut(.defaultAction)
        }
    }

    private func start() {
        let p = NSSavePanel()
        p.allowedContentTypes = [.mpeg4Movie]
        p.nameFieldStringValue = "\(editor.finishedName).mp4"
        guard p.runModal() == .OK, let url = p.url else { return }
        export(to: url)
    }

    private func export(to url: URL) {
        phase = .working(0, url)
        let (project, sources, tune, settings) = (editor.project, editor.sources, editor.tune, settings)
        // Keeps the Mac awake, and working at full speed with the window hidden.
        let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Exporting a video")
        job = Task {
            defer { ProcessInfo.processInfo.endActivity(activity) }
            do {
                try await Exporter.export(project, sources, settings, with: tune, to: url) { p in Task { @MainActor in if phase.isWorking { phase = .working(p, url) } } }
                phase = .done(url)
                if !NSApp.isActive { NSApp.requestUserAttention(.informationalRequest) }
            } catch is CancellationError {
                phase = .asking
            } catch {
                phase = .failed(Problem(error).title + " " + Problem(error).text)
            }
        }
    }
}
