import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The mandatory review between generation and publishing: edit shownotes and
/// social posts, copy the SEO parts that are entered by hand, read the
/// fact-check, then pick images and release date and publish.
struct ReviewView: View {
    let episode: Episode

    @EnvironmentObject var model: AppModel

    enum Tab: String, CaseIterable, Identifiable {
        case shownotes = "Shownotes"
        case social = "Social Media"
        case seo = "SEO"
        case factcheck = "Faktencheck"
        case publish = "Veröffentlichen"
        var id: String { rawValue }
    }

    @StateObject private var session: ReviewSession
    @State private var tab: Tab
    // Two separate states on purpose: on dismiss, SwiftUI sets `isPresented` to false *before*
    // it calls the completion handler. Deriving the binding from the slot cleared it too early,
    // so the handler found no slot and dropped the chosen image.
    @State private var pickingImage: EpisodeStore.ImageSlot = .cover
    @State private var importerShown = false

    init(episode: Episode, folder: URL, store: EpisodeStore, releaseTime: String, tab: Tab = .shownotes) {
        self.episode = episode
        _tab = State(initialValue: tab)
        _session = StateObject(wrappedValue: ReviewSession(folder: folder, store: store, releaseTime: releaseTime))
    }

    private var phase: EpisodePhase { episode.phase }
    private var running: Bool { model.isRunning(episode) }
    private var editable: Bool { session.isEditable }
    private var runStatus: ReviewSession.RunStatus {
        ReviewSession.RunStatus(phase: phase, isRunning: running, anyRunActive: model.activeRun != nil)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("Bereich", selection: $tab) {
                ForEach(Tab.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            Group {
                switch tab {
                case .shownotes: shownotesTab
                case .social: socialTab
                case .seo: seoTab
                case .factcheck: factcheckTab
                case .publish: publishTab
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .padding(16)
        .glassPanel()
        .onAppear { session.runStatus = runStatus }
        .onChange(of: runStatus) { session.runStatus = runStatus }
        .fileImporter(
            isPresented: $importerShown,
            allowedContentTypes: [.png, .jpeg]
        ) { result in
            switch result {
            case .success(let url):
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                session.pickImage(url, as: pickingImage)
            case .failure(let failure):
                session.imagePickFailed(failure)
            }
        }
    }

    // MARK: Tabs

    private var shownotesTab: some View {
        VStack(alignment: .leading, spacing: 8) {
            Group {
                if editable {
                    TextEditor(text: $session.draft.shownotes)
                        .scrollContentBackground(.hidden)
                } else {
                    // A disabled TextEditor does not scroll, so published shownotes are plain text.
                    ScrollView {
                        Text(session.draft.shownotes)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                            .padding(.horizontal, 5)
                    }
                }
            }
            .font(.body.monospaced())
            .padding(8)
            .background(.background.opacity(0.6), in: RoundedRectangle(cornerRadius: 10))
            HStack {
                Text(editable ? "Änderungen werden automatisch gespeichert." : "Nach dem Veröffentlichen nicht mehr änderbar.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                CopyButton(text: session.draft.shownotes)
            }
        }
    }

    private var socialTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if session.draft.posts.isEmpty { emptyHint("Noch keine Social-Media-Texte vorhanden.") }
                ForEach($session.draft.posts) { $post in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(post.platform).font(.headline)
                            Spacer()
                            Text("\(post.text.count) Zeichen").font(.caption).foregroundStyle(.secondary)
                            CopyButton(text: post.text)
                        }
                        TextEditor(text: $post.text)
                            .disabled(!session.canEditPosts)
                            .font(.body)
                            .scrollContentBackground(.hidden)
                            .frame(minHeight: 110)
                            .padding(6)
                            .background(.background.opacity(0.6), in: RoundedRectangle(cornerRadius: 10))
                    }
                    .padding(12)
                    .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 12))
                }
            }
        }
    }

    private var seoTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text("Alle Texte werden beim Veröffentlichen automatisch in WordPress (Yoast) und bei YouTube eingetragen.")
                    .font(.callout).foregroundStyle(.secondary)
                if session.draft.seo.isEmpty { emptyHint("Noch keine SEO-Texte vorhanden.") }
                ForEach(session.draft.seo) { section in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(section.label).font(.headline)
                            Spacer()
                            CopyButton(text: section.text)
                        }
                        Text(section.text)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(12)
                    .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 12))
                }
            }
        }
    }

    private var factcheckTab: some View {
        ScrollView {
            if session.draft.factcheck.isEmpty {
                emptyHint("Kein Faktencheck-Bericht vorhanden.")
            } else {
                Text(session.draft.factcheck)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var publishTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                switch phase {
                case .scheduled, .live:
                    if phase == .live {
                        Label("Die Episode ist online.", systemImage: "checkmark.circle.fill")
                            .font(.title3.weight(.semibold)).foregroundStyle(.green)
                    } else {
                        Label("Die Episode ist geplant und geht zum gewählten Termin online.", systemImage: "calendar.badge.checkmark")
                            .font(.title3.weight(.semibold)).foregroundStyle(.green)
                    }
                    if let url = episode.state?.youtubeURL, let link = URL(string: url) {
                        Link("Video auf YouTube öffnen", destination: link)
                    }
                    Text("Die Social-Media-Texte findest du im Reiter „Social Media“ zum Kopieren.")
                        .foregroundStyle(.secondary)
                    Divider()
                    publishedImages
                default:
                    imageRows
                    imageRow(title: "YouTube-Thumbnail (optional)", hint: "16:9, höchstens 2 MB. Ohne Thumbnail zeigt YouTube das Cover.", file: session.draft.youtubeThumbnailFile, slot: .youtubeThumbnail, warning: session.youtubeThumbnailWarning)
                    DatePicker("Erscheint am", selection: $session.releaseDate, displayedComponents: [.date, .hourAndMinute])
                        .frame(maxWidth: 360)
                        .disabled(running)

                    if running {
                        HStack(spacing: 10) {
                            ProgressView().controlSize(.small)
                            Text("Wird veröffentlicht …").font(.headline)
                        }
                        RunLogView(lines: model.runLog).frame(minHeight: 160)
                    } else {
                        VStack(alignment: .leading, spacing: 6) {
                            Button(phase == .publishing ? "Veröffentlichung fortsetzen" : "Veröffentlichen") { publish() }
                                .buttonStyle(GlassButtonStyle(prominent: true))
                                .disabled(!session.canPublish)
                            Text(session.publishHint).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                if let saveError = session.saveError {
                    Text(saveError).font(.caption).foregroundStyle(.red)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private var imageRows: some View {
        imageRow(title: "Cover", hint: "Erscheint in den Podcast-Apps und beim YouTube-Video.", file: session.draft.coverFile, slot: .cover)
        imageRow(title: "Beitragsbild für die Website", hint: "Das Bild über dem Beitrag in WordPress.", file: session.draft.featuredFile, slot: .featured)
        if session.draft.hasImages {
            Button("Bilder tauschen", systemImage: "arrow.up.arrow.down") { session.swapImages() }
                .disabled(!session.canSwapImages)
                .help("Cover und Beitragsbild vertauschen")
        }
    }

    /// Replacing the images after publishing.
    @ViewBuilder
    private var publishedImages: some View {
        imageRows
        if running {
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text("Bilder werden aktualisiert …").font(.headline)
            }
            RunLogView(lines: model.runLog).frame(minHeight: 120)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Button("Bilder aktualisieren") { updateImages() }
                    .buttonStyle(GlassButtonStyle(prominent: true))
                    .disabled(!session.canUpdateImages)
                Text("Erst damit gehen geänderte Bilder online. Ersetzt Cover und Beitragsbild auf der Website, Texte und Termin bleiben gleich. Podcast-Apps zeigen das alte Cover eventuell noch eine Weile.")
                    .font(.caption).foregroundStyle(.secondary)
                if session.youtubeShowsCover {
                    Label("YouTube zeigt weiter das bisherige Cover. Das Thumbnail bitte in YouTube Studio ändern.", systemImage: "info.circle")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func imageRow(title: String, hint: String, file: String?, slot: EpisodeStore.ImageSlot, warning: String? = nil) -> some View {
        HStack(spacing: 12) {
            Group {
                if let file, let image = NSImage(contentsOf: session.folder.appendingPathComponent(file)) {
                    Image(nsImage: image).resizable().scaledToFill()
                } else {
                    Image(systemName: "photo").font(.title2).foregroundStyle(.secondary)
                }
            }
            .frame(width: 72, height: 72)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
            .clipShape(RoundedRectangle(cornerRadius: 10))

            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(hint).font(.caption).foregroundStyle(.secondary)
                if let warning {
                    Label(warning, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                }
                Button(file == nil ? "Bild auswählen …" : "Anderes Bild wählen …") {
                    pickingImage = slot
                    importerShown = true
                }
                .disabled(running)
            }
        }
    }

    private func emptyHint(_ text: String) -> some View {
        Text(text).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
    }

    private func updateImages() {
        guard session.canUpdateImages, let cover = session.draft.coverFile, let featured = session.draft.featuredFile else { return }
        Task { await model.updateImages(episode, coverFile: cover, featuredFile: featured) }
    }

    private func publish() {
        guard let review = session.publishDecisions() else { return }
        Task { await model.startPublish(episode, review: review) }
    }
}

struct CopyButton: View {
    let text: String
    @State private var copied = false

    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            copied = true
            Task {
                try? await Task.sleep(for: .seconds(1.5))
                copied = false
            }
        } label: {
            Label(copied ? "Kopiert" : "Kopieren", systemImage: copied ? "checkmark" : "doc.on.doc")
        }
        .disabled(text.isEmpty)
    }
}
