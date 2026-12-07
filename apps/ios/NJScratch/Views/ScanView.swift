import PhotosUI
import SwiftUI
import Vision
import VisionKit

/// Scan a scratch-off ticket (barcode and/or printed game name or number) to pick its game.
/// Everything runs on the device; no image is stored or sent anywhere.
struct TicketScanView: View {
    @Environment(DataStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    /// The chosen game and the text read from the ticket (used to suggest the prize).
    let onPick: (Game, [String]) -> Void

    @State private var barcodes: [String] = []
    @State private var texts: [String] = []
    @State private var photo: PhotosPickerItem?
    @State private var readingPhoto = false
    @State private var picking = false

    private var liveAvailable: Bool { DataScannerViewController.isSupported && DataScannerViewController.isAvailable }

    private var candidates: [(game: Game, candidate: TicketMatcher.Candidate)] {
        TicketMatcher.match(barcodes: barcodes, texts: texts, games: store.games)
            .compactMap { c in store.game(c.gameId).map { ($0, c) } }
    }

    var body: some View {
        NavigationStack {
            ZStack(alignment: .bottom) {
                if liveAvailable {
                    LiveScanner { newBarcodes, newTexts in
                        // Keep a short rolling window so the guess follows what the camera sees now.
                        barcodes = Array((newBarcodes + barcodes).prefix(12))
                        texts = Array((newTexts + texts).prefix(60))
                    }
                    .ignoresSafeArea()
                } else {
                    ContentUnavailableView {
                        Label("Live scanning isn’t available", systemImage: "camera")
                    } description: {
                        Text("Choose a photo of the ticket instead, or pick the game from the list.")
                    }
                }
                resultPanel
            }
            .navigationTitle("Scan ticket")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    PhotosPicker(selection: $photo, matching: .images) { Label("Photo", systemImage: "photo") }
                }
            }
            .onChange(of: photo) { _, item in
                guard let item else { return }
                Task { await read(item) }
            }
            .sheet(isPresented: $picking) {
                NavigationStack {
                    GamePickerView { g in
                        picking = false
                        onPick(g, texts)
                    }
                }
            }
        }
    }

    private var resultPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            if readingPhoto {
                ProgressView("Reading photo…")
            } else if let best = candidates.first {
                Text("Is this the game?").font(.caption).foregroundStyle(.secondary)
                Button { onPick(best.game, texts) } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(best.game.name).font(.headline)
                            Text("\(Format.money(best.game.priceCents)) · #\(best.game.gameNumber) · \(best.candidate.reason)")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text("Use").bold()
                    }
                    .padding(12)
                    .background(.tint.opacity(0.15), in: RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)
                ForEach(candidates.dropFirst().prefix(2), id: \.game.gameId) { c in
                    Button { onPick(c.game, texts) } label: {
                        Text("\(c.game.name) (\(Format.money(c.game.priceCents)), #\(c.game.gameNumber))").font(.subheadline)
                    }
                }
            } else {
                Text(liveAvailable ? "Point the camera at the barcode or at the game name and number printed on the ticket." : "No ticket read yet.")
                    .font(.subheadline)
            }
            Button("Pick the game from the list instead") { picking = true }
                .font(.subheadline)
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
        .padding()
    }

    private func read(_ item: PhotosPickerItem) async {
        readingPhoto = true
        defer { readingPhoto = false; photo = nil }
        guard let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data)?.cgImage else { return }
        let found = await TicketImageReader.read(image)
        barcodes = found.barcodes
        texts = found.texts
    }
}

/// Reads barcodes and text from a still image with Vision.
enum TicketImageReader {
    static func read(_ image: CGImage) async -> (barcodes: [String], texts: [String]) {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                let barcodeRequest = VNDetectBarcodesRequest()
                let textRequest = VNRecognizeTextRequest()
                textRequest.recognitionLevel = .accurate
                textRequest.usesLanguageCorrection = false
                let handler = VNImageRequestHandler(cgImage: image)
                try? handler.perform([barcodeRequest, textRequest])
                let barcodes = (barcodeRequest.results ?? []).compactMap(\.payloadStringValue)
                let texts = (textRequest.results ?? []).compactMap { $0.topCandidates(1).first?.string }
                cont.resume(returning: (barcodes, texts))
            }
        }
    }
}

/// VisionKit's live scanner, reporting recognized barcodes and text lines.
private struct LiveScanner: UIViewControllerRepresentable {
    let onRecognized: ([String], [String]) -> Void

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let vc = DataScannerViewController(
            recognizedDataTypes: [.barcode(), .text()],
            qualityLevel: .accurate,
            recognizesMultipleItems: true,
            isHighFrameRateTrackingEnabled: false,
            isHighlightingEnabled: true
        )
        vc.delegate = context.coordinator
        try? vc.startScanning()
        return vc
    }

    func updateUIViewController(_ vc: DataScannerViewController, context: Context) {}

    static func dismantleUIViewController(_ vc: DataScannerViewController, coordinator: Coordinator) {
        vc.stopScanning()
    }

    func makeCoordinator() -> Coordinator { Coordinator(onRecognized: onRecognized) }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let onRecognized: ([String], [String]) -> Void
        init(onRecognized: @escaping ([String], [String]) -> Void) { self.onRecognized = onRecognized }

        private func report(_ items: [RecognizedItem]) {
            var barcodes: [String] = [], texts: [String] = []
            for item in items {
                switch item {
                case .barcode(let b): if let p = b.payloadStringValue { barcodes.append(p) }
                case .text(let t): texts.append(t.transcript)
                @unknown default: break
                }
            }
            if !barcodes.isEmpty || !texts.isEmpty {
                DispatchQueue.main.async { self.onRecognized(barcodes, texts) }
            }
        }

        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) { report(allItems) }
        func dataScanner(_ dataScanner: DataScannerViewController, didUpdate updatedItems: [RecognizedItem], allItems: [RecognizedItem]) { report(allItems) }
    }
}
