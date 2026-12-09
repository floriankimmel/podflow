import SwiftUI
import UniformTypeIdentifiers

struct NewEpisodeView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    private enum Picking {
        case video, transcript
    }

    @State private var number = ""
    @State private var title = ""
    @State private var type: EpisodeType = .zencastr
    @State private var video: URL?
    @State private var transcript: URL?
    // Two separate states on purpose: on dismiss, SwiftUI sets `isPresented` to false *before*
    // it calls the completion handler. Deriving the binding from `picking` cleared it too early,
    // so the handler found no kind and dropped the chosen file.
    @State private var picking: Picking = .video
    @State private var importerShown = false
    @State private var error: String?
    @State private var creating = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Neue Episode").font(.title2.weight(.semibold))

            Form {
                TextField("Nummer", text: $number)
                TextField("Titel", text: $title)
                Picker("Art der Folge", selection: $type) {
                    ForEach(EpisodeType.allCases) { Text($0.label).tag($0) }
                }
                Text(type.hint).font(.caption).foregroundStyle(.secondary)

                fileRow(label: "Fertiges Video", url: video) { pick(.video) }
                if type == .zencastr {
                    fileRow(label: "Transkript aus Zencastr", url: transcript) { pick(.transcript) }
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)

            if let error {
                Text(error).font(.callout).foregroundStyle(.red)
            }

            HStack {
                Spacer()
                Button("Abbrechen") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Anlegen") { create() }
                    .buttonStyle(GlassButtonStyle(prominent: true))
                    .keyboardShortcut(.defaultAction)
                    .disabled(creating)
            }
        }
        .padding(20)
        .frame(width: 520)
        .onAppear { if number.isEmpty { number = model.nextEpisodeNumber } }
        .fileImporter(
            isPresented: $importerShown,
            allowedContentTypes: picking == .video ? [.movie, .video, .mpeg4Movie, .quickTimeMovie] : [.plainText, .text, .data]
        ) { result in
            switch result {
            case .success(let url):
                switch picking {
                case .video: video = url
                case .transcript: transcript = url
                }
            case .failure(let failure):
                error = failure.localizedDescription
            }
        }
    }

    private func pick(_ kind: Picking) {
        picking = kind
        importerShown = true
    }

    private func fileRow(label: String, url: URL?, pick: @escaping () -> Void) -> some View {
        LabeledContent(label) {
            HStack {
                Text(url?.lastPathComponent ?? "Keine Datei gewählt")
                    .foregroundStyle(url == nil ? .secondary : .primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Button("Auswählen …", action: pick)
            }
        }
    }

    private func create() {
        creating = true
        error = nil
        Task {
            defer { creating = false }
            let scopedTranscript = transcript?.startAccessingSecurityScopedResource() ?? false
            defer { if scopedTranscript { transcript?.stopAccessingSecurityScopedResource() } }
            do {
                try await model.createEpisode(
                    number: number, title: title, type: type,
                    video: video, transcript: type == .zencastr ? transcript : nil)
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
