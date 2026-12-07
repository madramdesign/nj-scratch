import PhotosUI
import SwiftUI

/// "My Tickets": log scratched tickets (scan or pick the game, then tap the prize) and see spending vs winnings.
struct MyTicketsView: View {
    @Environment(TicketLog.self) private var log
    @Environment(DataStore.self) private var store
    @State private var period: TicketPeriod = .month
    @State private var editing: TicketEntry?
    @State private var newEntry: NewEntryRequest?
    @State private var pickingGame = false
    @State private var scanning = false
    @State private var showingLimit = false

    private var grouped: [(day: Date, entries: [TicketEntry])] {
        let cal = Calendar.current
        return Dictionary(grouping: log.entries.filter { period.contains($0.date) }) { cal.startOfDay(for: $0.date) }
            .map { ($0.key, $0.value) }.sorted { $0.day > $1.day }
    }

    var body: some View {
        List {
            Section {
                Picker("Period", selection: $period) {
                    ForEach(TicketPeriod.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                SummaryCard(summary: log.summary(period))
                if period == .month, log.monthlyLimitCents > 0 {
                    LimitBar(spent: log.summary(.month).spentCents, limit: log.monthlyLimitCents)
                }
            }

            Section {
                HStack(spacing: 12) {
                    Button { scanning = true } label: {
                        Label("Scan ticket", systemImage: "camera.viewfinder").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    Button { pickingGame = true } label: {
                        Label("Add", systemImage: "plus").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
                .controlSize(.large)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            }

            if grouped.isEmpty {
                EmptyState(title: "No tickets logged", message: "Scan a ticket or tap Add after you scratch it. Everything stays on this device.", systemImage: "ticket")
            }
            ForEach(grouped, id: \.day) { group in
                Section(group.day.formatted(date: .complete, time: .omitted)) {
                    ForEach(group.entries) { e in
                        Button { editing = e } label: { EntryRow(entry: e) }
                            .buttonStyle(.plain)
                    }
                    .onDelete { offsets in log.delete(Set(offsets.map { group.entries[$0].id })) }
                }
            }

            Section {
                GamblerHelpLink()
            } footer: {
                Text("Your log stays on this device and is included in your device backups. Free-ticket prizes count as the ticket’s price; if you log the ticket you got for it, that one counts as spent.")
            }
        }
        .navigationTitle("My Tickets")
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Menu {
                    Button("Monthly spending limit…", systemImage: "gauge.with.dots.needle.33percent") { showingLimit = true }
                    if !log.entries.isEmpty {
                        ShareLink(item: CSVExport(text: log.csv()), preview: SharePreview("NJ Scratch tickets.csv")) {
                            Label("Export CSV", systemImage: "square.and.arrow.up")
                        }
                    }
                } label: {
                    Label("More", systemImage: "ellipsis.circle")
                }
            }
        }
        .sheet(item: $editing) { e in
            NavigationStack { TicketEditor(entry: e, game: store.game(e.gameId)) }
        }
        .sheet(item: $newEntry) { req in
            NavigationStack { TicketEditor(entry: TicketEditor.newEntry(for: req.game), game: req.game, isNew: true, scannedTexts: req.texts) }
        }
        .sheet(isPresented: $pickingGame) {
            NavigationStack {
                GamePickerView { g in
                    pickingGame = false
                    Task { @MainActor in newEntry = NewEntryRequest(game: g, texts: []) }
                }
            }
        }
        .fullScreenCover(isPresented: $scanning) {
            TicketScanView { g, texts in
                scanning = false
                Task { @MainActor in newEntry = NewEntryRequest(game: g, texts: texts) }
            }
        }
        .alert("Monthly spending limit", isPresented: $showingLimit) {
            LimitEditor()
        } message: {
            Text("Get a reminder on this screen when your logged spending for the month reaches this amount. Enter 0 to turn it off.")
        }
    }
}

private struct SummaryCard: View {
    let summary: TicketSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Net").font(.caption).foregroundStyle(.secondary)
                    Text(signedMoney(summary.netCents))
                        .font(.largeTitle.bold()).monospacedDigit()
                        .foregroundStyle(summary.netCents < 0 ? .red : summary.netCents > 0 ? .green : .primary)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text("\(summary.tickets) ticket\(summary.tickets == 1 ? "" : "s")").font(.subheadline.weight(.semibold))
                    Text(summary.returnRate.map { "\(Format.pct($0, digits: 0)) back" } ?? "—").font(.caption).foregroundStyle(.secondary)
                }
            }
            HStack {
                StatPill(label: "Spent", value: Format.money(Double(summary.spentCents), decimals: true))
                StatPill(label: "Won", value: Format.money(Double(summary.returnedCents), decimals: true))
            }
            if let expected = summary.expectedNetCents {
                Text("At the time you bought them, these tickets were expected to return about \(Format.money(abs(expected), decimals: true)) \(expected < 0 ? "less than" : "more than") they cost (est.). Results vary a lot over a few tickets.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }

    private func signedMoney(_ cents: Int) -> String {
        (cents < 0 ? "−" : cents > 0 ? "+" : "") + Format.money(Double(abs(cents)), decimals: true)
    }
}

private struct StatPill: View {
    let label: String
    let value: String
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.headline).monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
    }
}

private struct LimitBar: View {
    let spent: Int
    let limit: Int
    var body: some View {
        let ratio = Double(spent) / Double(limit)
        VStack(alignment: .leading, spacing: 6) {
            ProgressView(value: min(ratio, 1)).tint(ratio >= 1 ? .red : ratio >= 0.8 ? .orange : .accentColor)
            Text(ratio >= 1
                 ? "You’ve reached your \(Format.money(Double(limit))) limit for this month (\(Format.money(Double(spent), decimals: true)) spent). Consider taking a break until next month."
                 : "\(Format.money(Double(spent), decimals: true)) of your \(Format.money(Double(limit))) monthly limit")
                .font(.footnote)
                .foregroundStyle(ratio >= 1 ? .red : .secondary)
        }
    }
}

private struct LimitEditor: View {
    @Environment(TicketLog.self) private var log
    @State private var text = ""
    var body: some View {
        TextField("Dollars per month", text: $text)
            .keyboardType(.numberPad)
            .onAppear { text = log.monthlyLimitCents > 0 ? String(log.monthlyLimitCents / 100) : "" }
        Button("Save") { log.monthlyLimitCents = max(0, Int(text.filter(\.isNumber)) ?? 0) * 100 }
        Button("Cancel", role: .cancel) {}
    }
}

private struct EntryRow: View {
    let entry: TicketEntry
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: entry.isWin ? "checkmark.seal.fill" : "xmark.circle")
                .foregroundStyle(entry.isWin ? .green : .secondary)
                .font(.title3)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.gameName).font(.headline).lineLimit(1)
                Text("\(entry.quantity) × \(Format.money(entry.priceCents)) · #\(entry.gameNumber)")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(entry.isWin ? "Won \(Format.money(Double(entry.returnedCents), decimals: true))" : "No win")
                    .font(.subheadline.weight(.semibold))
                Text((entry.netCents < 0 ? "−" : "+") + Format.money(Double(abs(entry.netCents)), decimals: true))
                    .font(.caption).monospacedDigit()
                    .foregroundStyle(entry.netCents < 0 ? .red : .green)
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// A new log entry to open, with any text read from a scanned ticket.
struct NewEntryRequest: Identifiable {
    let id = UUID()
    let game: Game
    let texts: [String]
}

/// CSV file for the share sheet.
struct CSVExport: Transferable {
    let text: String
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .commaSeparatedText) { csv in
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("NJ Scratch tickets.csv")
            try csv.text.write(to: url, atomically: true, encoding: .utf8)
            return SentTransferredFile(url)
        }
    }
}

/// Pick a game: recently logged first, then all active games, searchable by name or number.
struct GamePickerView: View {
    @Environment(DataStore.self) private var store
    @Environment(TicketLog.self) private var log
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    let onPick: (Game) -> Void

    private var filtered: [Game] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased().replacingOccurrences(of: "#", with: "")
        let all = store.games.sorted { ($0.priceCents, $0.name) < ($1.priceCents, $1.name) }
        guard !q.isEmpty else { return all }
        return all.filter { $0.name.lowercased().contains(q) || $0.gameNumber.contains(q) || $0.gameId == q }
    }

    var body: some View {
        List {
            let recent = log.recentGameIds.compactMap(store.game)
            if search.isEmpty, !recent.isEmpty {
                Section("Recent") { ForEach(recent) { row($0) } }
            }
            Section(search.isEmpty ? "All active games" : "Results") {
                ForEach(filtered) { row($0) }
            }
        }
        .navigationTitle("Which game?")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Name or game number")
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
    }

    private func row(_ g: Game) -> some View {
        Button { onPick(g) } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(g.name).foregroundStyle(.primary)
                    Text("#\(g.gameNumber) · top \(g.topPrize.label)").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Text(Format.money(g.priceCents)).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
            }
        }
        .tint(.primary)
    }
}

/// Add or edit one log entry. The prize buttons come from the game's official prize table.
struct TicketEditor: View {
    @Environment(TicketLog.self) private var log
    @Environment(DataStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State var entry: TicketEntry
    let game: Game?
    var isNew = false
    /// Text read from a scanned ticket, if any: used to suggest the prize.
    var scannedTexts: [String] = []
    @State private var tiers: [Tier] = []
    @State private var customDollars = ""
    @State private var changingGame = false
    @State private var confirmDelete = false
    @State private var resultPhoto: PhotosPickerItem?
    @State private var readingResult = false
    @State private var resultMessage: String?
    @Environment(\.openURL) private var openURL

    /// The official NJ Lottery app's App Store page (shows "Open" if it's installed).
    static let officialAppURL = URL(string: "https://apps.apple.com/us/app/new-jersey-lottery/id493036278")!

    static func newEntry(for g: Game) -> TicketEntry {
        TicketEntry(date: Date(), gameId: g.gameId, gameNumber: g.gameNumber, gameName: g.name, priceCents: g.priceCents,
                    quantity: 1, winningsCents: 0, freeTickets: 0, evCentsAtPurchase: g.currentEvCents)
    }

    /// Reads a result screenshot and pre-fills the prize; the person checks it and taps Save.
    private func readResult(_ item: PhotosPickerItem) async {
        readingResult = true
        defer { readingResult = false; resultPhoto = nil }
        guard let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data)?.cgImage else {
            resultMessage = "Couldn’t open that image."
            return
        }
        let texts = await TicketImageReader.read(image).texts
        switch ResultReader.read(texts: texts, prizeCents: cashPrizes) {
        case .notAWinner:
            entry.winningsCents = 0
            entry.freeTickets = 0
            customDollars = ""
            resultMessage = "Read “not a winner”. Set to No win. Check it and tap Save."
        case .won(let cents):
            entry.winningsCents = Int(cents)
            entry.freeTickets = 0
            customDollars = ""
            resultMessage = "Read a \(Format.money(cents)) prize. Check it and tap Save."
        case .freeTicket:
            entry.winningsCents = 0
            entry.freeTickets = 1
            customDollars = ""
            resultMessage = "Read a free-ticket prize. Check it and tap Save."
        case .unknown:
            resultMessage = "Couldn’t find a result in that screenshot. Pick the prize below."
        }
    }

    /// Distinct prize amounts, smallest first; free tickets shown separately.
    private var cashPrizes: [Double] {
        Array(Set(tiers.filter { $0.kind != "free_ticket" }.map(\.prizeCents))).sorted()
    }
    private var hasFreeTicketTier: Bool { tiers.contains { $0.kind == "free_ticket" } }
    private var suggestions: PrizeReader.Suggestions { PrizeReader.suggestions(texts: scannedTexts, tiers: tiers) }

    var body: some View {
        Form {
            Section {
                Button { changingGame = true } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.gameName).font(.headline).foregroundStyle(.primary)
                            Text("#\(entry.gameNumber) · \(Format.money(entry.priceCents)) ticket").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text("Change").font(.subheadline)
                    }
                }
                Stepper("Tickets: \(entry.quantity)", value: $entry.quantity, in: 1...100)
                DatePicker("Date", selection: $entry.date, displayedComponents: [.date])
            }

            Section {
                Button {
                    openURL(Self.officialAppURL)
                } label: {
                    Label("Check with the official NJ Lottery app", systemImage: "checkmark.shield")
                }
                PhotosPicker(selection: $resultPhoto, matching: .images) {
                    Label(readingResult ? "Reading screenshot…" : "Read result from screenshot", systemImage: "text.viewfinder")
                }
                .disabled(readingResult)
                if let resultMessage {
                    Text(resultMessage).font(.footnote).foregroundStyle(.secondary)
                }
            } header: {
                Text("Check if it won")
            } footer: {
                Text("Scan the ticket in the official app, take a screenshot of the result, then tap ◀ NJ Scratch at the top left to come back and read it here. The screenshot is read on this device and not kept.")
            }
            .onChange(of: resultPhoto) { _, item in
                guard let item else { return }
                Task { await readResult(item) }
            }

            if !scannedTexts.isEmpty, !tiers.isEmpty {
                Section {
                    let s = suggestions
                    if s.cash.isEmpty && !s.freeTicket {
                        Text("No prize amounts for this game were read from the ticket. Pick it below.").font(.footnote).foregroundStyle(.secondary)
                    } else {
                        FlowLayout(spacing: 8) {
                            ForEach(s.cash, id: \.self) { cents in
                                Button {
                                    entry.winningsCents = Int(cents)
                                    entry.freeTickets = 0
                                    customDollars = ""
                                } label: {
                                    ScannedChip(title: Format.money(cents), systemImage: entry.winningsCents == Int(cents) && entry.freeTickets == 0 ? "checkmark.circle.fill" : "text.viewfinder")
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Won \(Format.money(cents)), read from the ticket")
                            }
                            if s.freeTicket {
                                Button {
                                    entry.winningsCents = 0
                                    entry.freeTickets = 1
                                    customDollars = ""
                                } label: {
                                    ScannedChip(title: "Free ticket", systemImage: entry.freeTickets == 1 && entry.winningsCents == 0 ? "checkmark.circle.fill" : "ticket")
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                } header: {
                    Text("Read from your ticket")
                } footer: {
                    Text("Amounts on the ticket that are prizes in this game, most often seen first. A ticket shows many amounts, so tap the one you actually won. Only the NJ Lottery’s validation can confirm a win.")
                }
            }

            Section {
                Button {
                    entry.winningsCents = 0
                    entry.freeTickets = 0
                    customDollars = ""
                } label: {
                    Label("No win", systemImage: entry.returnedCents == 0 ? "checkmark.circle.fill" : "circle")
                }
                if hasFreeTicketTier || tiers.isEmpty {
                    Button { entry.freeTickets += 1 } label: {
                        Label("Free ticket\(entry.freeTickets > 0 ? " × \(entry.freeTickets)" : "")", systemImage: "ticket")
                    }
                }
                if tiers.isEmpty {
                    Text("Loading prize amounts…").font(.footnote).foregroundStyle(.secondary)
                } else {
                    PrizeChips(amounts: cashPrizes) { cents in
                        entry.winningsCents += Int(cents)
                        customDollars = ""
                    }
                }
                HStack {
                    Text("Other amount $")
                    TextField("0", text: $customDollars)
                        .keyboardType(.decimalPad)
                        .onChange(of: customDollars) { _, v in
                            if let d = Double(v.replacingOccurrences(of: ",", with: "")) { entry.winningsCents = Int((d * 100).rounded()) }
                        }
                }
            } header: {
                Text("What did \(entry.quantity == 1 ? "it" : "they") win?")
            } footer: {
                Text("Tap a prize to add it; tap again for each additional prize. “No win” clears it.")
            }

            Section {
                StatRow(label: "Spent", value: Format.money(Double(entry.spentCents), decimals: true))
                StatRow(label: "Won", value: Format.money(Double(entry.returnedCents), decimals: true),
                        detail: entry.freeTickets > 0 ? "includes \(entry.freeTickets) free ticket\(entry.freeTickets == 1 ? "" : "s") at \(Format.money(entry.priceCents)) each" : nil)
                StatRow(label: "Net", value: (entry.netCents < 0 ? "−" : "+") + Format.money(Double(abs(entry.netCents)), decimals: true))
                TextField("Note (optional), e.g. store", text: Binding(get: { entry.note ?? "" }, set: { entry.note = $0.isEmpty ? nil : $0 }))
            }

            if !isNew {
                Section {
                    Button("Delete entry", role: .destructive) { confirmDelete = true }
                }
            }
        }
        .navigationTitle(isNew ? "Log ticket" : "Edit entry")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { log.save(entry); dismiss() }.bold()
            }
        }
        .confirmationDialog("Delete this entry?", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive) { log.delete([entry.id]); dismiss() }
        }
        .sheet(isPresented: $changingGame) {
            NavigationStack {
                GamePickerView { g in
                    entry.gameId = g.gameId
                    entry.gameNumber = g.gameNumber
                    entry.gameName = g.name
                    entry.priceCents = g.priceCents
                    entry.evCentsAtPurchase = g.currentEvCents
                    entry.winningsCents = 0
                    entry.freeTickets = 0
                    changingGame = false
                }
            }
        }
        .task(id: entry.gameId) {
            tiers = []
            tiers = (try? await store.detail(entry.gameId).game?.tiers) ?? []
        }
    }
}

/// A chip for an amount read from the ticket: icon and text on one line, sized to its content.
private struct ScannedChip: View {
    let title: String
    let systemImage: String
    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: systemImage).imageScale(.small)
            Text(title)
        }
        .font(.subheadline.weight(.semibold))
        .lineLimit(1)
        .fixedSize()
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(Color.accentColor.opacity(0.25), in: Capsule())
    }
}

/// Prize amounts as tappable chips in a wrapping layout.
private struct PrizeChips: View {
    let amounts: [Double]
    let onTap: (Double) -> Void

    var body: some View {
        FlowLayout(spacing: 8) {
            ForEach(amounts, id: \.self) { cents in
                Button { onTap(cents) } label: {
                    Text(Format.moneyCompact(cents))
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(Color.accentColor.opacity(0.15), in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Add \(Format.money(cents)) prize")
            }
        }
        .padding(.vertical, 4)
    }
}

/// Minimal wrapping layout for chips.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, maxX: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width { x = 0; y += rowHeight + spacing; rowHeight = 0 }
            x += size.width + spacing
            maxX = max(maxX, x - spacing)
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: min(maxX, width), height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowHeight: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX { x = bounds.minX; y += rowHeight + spacing; rowHeight = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
