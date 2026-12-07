import Foundation
import Observation

/// One logged purchase: one or more tickets of the same game, and what they won.
struct TicketEntry: Codable, Identifiable, Hashable {
    var id = UUID()
    var date: Date
    var gameId: String
    var gameNumber: String
    var gameName: String
    var priceCents: Int
    var quantity: Int
    /// Cash won by these tickets, in cents.
    var winningsCents: Int
    /// Free-ticket prizes won. Each is worth the ticket price; if you log the ticket you got for it, that one counts as spent.
    var freeTickets: Int
    /// Estimated value of one ticket when it was logged (from the app's data), for "expected vs actual".
    var evCentsAtPurchase: Double?
    var note: String?

    var spentCents: Int { priceCents * quantity }
    var returnedCents: Int { winningsCents + freeTickets * priceCents }
    var netCents: Int { returnedCents - spentCents }
    var isWin: Bool { returnedCents > 0 }
    var expectedReturnCents: Double? { evCentsAtPurchase.map { $0 * Double(quantity) } }
}

struct TicketSummary: Equatable {
    var entries = 0
    var tickets = 0
    var spentCents = 0
    var returnedCents = 0
    var netCents: Int { returnedCents - spentCents }
    /// Sum of expected returns for entries that have an estimate, and what was spent on those same entries.
    var expectedReturnCents: Double = 0
    var spentWithEstimateCents = 0
    var returnRate: Double? { spentCents > 0 ? Double(returnedCents) / Double(spentCents) : nil }
    var expectedNetCents: Double? { spentWithEstimateCents > 0 ? expectedReturnCents - Double(spentWithEstimateCents) : nil }

    init() {}

    init(_ list: [TicketEntry]) {
        for e in list {
            entries += 1
            tickets += e.quantity
            spentCents += e.spentCents
            returnedCents += e.returnedCents
            if let x = e.expectedReturnCents {
                expectedReturnCents += x
                spentWithEstimateCents += e.spentCents
            }
        }
    }
}

enum TicketPeriod: String, CaseIterable, Identifiable {
    case month = "This month"
    case year = "This year"
    case all = "All time"
    var id: String { rawValue }

    func contains(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> Bool {
        switch self {
        case .month: return calendar.isDate(date, equalTo: now, toGranularity: .month)
        case .year: return calendar.isDate(date, equalTo: now, toGranularity: .year)
        case .all: return true
        }
    }
}

/// The on-device ticket log (a JSON file in Application Support; never uploaded).
@MainActor
@Observable
final class TicketLog {
    private(set) var entries: [TicketEntry] = []
    /// Optional monthly spending limit in cents (0 = none).
    var monthlyLimitCents: Int {
        didSet { UserDefaults.standard.set(monthlyLimitCents, forKey: "ticketLog.monthlyLimitCents") }
    }
    private let file: URL

    init(file: URL? = nil) {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.file = file ?? dir.appendingPathComponent("ticket-log.json")
        monthlyLimitCents = UserDefaults.standard.integer(forKey: "ticketLog.monthlyLimitCents")
        if let data = try? Data(contentsOf: self.file), let list = try? Self.decoder.decode([TicketEntry].self, from: data) {
            entries = list.sorted { $0.date > $1.date }
        }
    }

    private static let encoder: JSONEncoder = { let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = [.prettyPrinted, .sortedKeys]; return e }()
    private static let decoder: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }()

    func save(_ entry: TicketEntry) {
        if let i = entries.firstIndex(where: { $0.id == entry.id }) { entries[i] = entry } else { entries.append(entry) }
        entries.sort { $0.date > $1.date }
        persist()
    }

    func delete(_ ids: Set<UUID>) {
        entries.removeAll { ids.contains($0.id) }
        persist()
    }

    func summary(_ period: TicketPeriod, now: Date = Date()) -> TicketSummary {
        TicketSummary(entries.filter { period.contains($0.date, now: now) })
    }

    /// The games logged most recently, for quick picking.
    var recentGameIds: [String] {
        var seen = Set<String>()
        return entries.compactMap { seen.insert($0.gameId).inserted ? $0.gameId : nil }.prefix(5).map { $0 }
    }

    private func persist() {
        if let data = try? Self.encoder.encode(entries) { try? data.write(to: file, options: [.atomic, .completeFileProtection]) }
    }

    /// CSV for export (Numbers, Excel, Sheets). Amounts in dollars.
    func csv() -> String {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withFullDate]
        func esc(_ s: String) -> String { s.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" }) ? "\"\(s.replacingOccurrences(of: "\"", with: "\"\""))\"" : s }
        func d(_ c: Int) -> String { String(format: "%.2f", Double(c) / 100) }
        var lines = ["date,game_number,game,price,quantity,spent,cash_won,free_tickets,returned,net,note"]
        for e in entries.sorted(by: { $0.date < $1.date }) {
            lines.append([iso.string(from: e.date), e.gameNumber, esc(e.gameName), d(e.priceCents), String(e.quantity), d(e.spentCents), d(e.winningsCents), String(e.freeTickets), d(e.returnedCents), d(e.netCents), esc(e.note ?? "")].joined(separator: ","))
        }
        return lines.joined(separator: "\n") + "\n"
    }
}

/// Finds which active game a scanned ticket belongs to, from barcode payloads and recognized text.
/// NJ's barcode layout isn't published, so this ranks guesses and the person always confirms the game.
enum TicketMatcher {
    struct Candidate: Equatable {
        let gameId: String
        let score: Int
        let reason: String
    }

    static func normalize(_ s: String) -> String {
        s.lowercased().folding(options: .diacriticInsensitive, locale: nil)
            .map { $0.isLetter || $0.isNumber ? $0 : " " }
            .reduce(into: "") { $0.append($1) }
            .split(separator: " ").joined(separator: " ")
    }

    static func match(barcodes: [String], texts: [String], games: [Game], limit: Int = 5) -> [Candidate] {
        var best: [String: Candidate] = [:]
        func offer(_ g: Game, _ score: Int, _ reason: String) {
            if (best[g.gameId]?.score ?? -1) < score { best[g.gameId] = Candidate(gameId: g.gameId, score: score, reason: reason) }
        }
        let digitStrings = barcodes.map { $0.filter(\.isNumber) }.filter { $0.count >= 4 }
        let normTexts = texts.map(normalize)
        let joined = " " + normTexts.joined(separator: " ") + " "
        for g in games {
            let padded = g.gameNumber
            for d in digitStrings {
                if d.hasPrefix(padded) { offer(g, 100, "barcode starts with game #\(padded)") }
                else if g.gameId.count >= 4, d.hasPrefix(g.gameId) { offer(g, 90, "barcode starts with game \(g.gameId)") }
                else if d.contains(padded) { offer(g, 55, "barcode contains #\(padded)") }
            }
            // Printed game number, e.g. "GAME #01972" or "01972".
            if joined.contains(" \(padded) ") { offer(g, 85, "ticket shows #\(padded)") }
            // Printed game name.
            let name = normalize(g.name)
            if name.count >= 4 {
                if normTexts.contains(name) { offer(g, 80, "ticket shows “\(g.name)”") }
                else if joined.contains(" \(name) ") { offer(g, 70, "ticket text includes “\(g.name)”") }
            }
        }
        return best.values.sorted { ($0.score, $1.gameId) > ($1.score, $0.gameId) }.prefix(limit).map { $0 }
    }
}

/// Reads prize amounts printed on a scratched ticket and keeps the ones that are real prizes in that game.
/// A scratched ticket shows many amounts (every play spot, the prize legend, the top prize), so these are
/// suggestions for the person to tap, never an automatic "you won" — only NJ's validation can say that.
enum PrizeReader {
    struct Suggestions: Equatable {
        /// Prize amounts in cents, most often seen first.
        var cash: [Double] = []
        /// "FREE" was printed and the game has a free-ticket prize.
        var freeTicket = false
    }

    /// Dollar amounts in text, in cents: "$50", "$1,000", "$5.00", "$1K", "$1 MILLION". OCR's "O" for zero is tolerated.
    static func amounts(in text: String) -> [Double] {
        let upper = text.uppercased()
        var out: [Double] = []
        let pattern = #"\$\s?([0-9O][0-9O,]*)(?:\.([0-9O]{2}))?\s?(K|M|MILLION|THOUSAND)?\b"#
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        for m in re.matches(in: upper, range: NSRange(upper.startIndex..., in: upper)) {
            guard let r = Range(m.range(at: 1), in: upper) else { continue }
            let whole = upper[r].replacingOccurrences(of: "O", with: "0").replacingOccurrences(of: ",", with: "")
            guard var dollars = Double(whole) else { continue }
            if let cr = Range(m.range(at: 2), in: upper), let cents = Double(upper[cr].replacingOccurrences(of: "O", with: "0")) { dollars += cents / 100 }
            if let sr = Range(m.range(at: 3), in: upper) {
                switch upper[sr] {
                case "K", "THOUSAND": dollars *= 1_000
                default: dollars *= 1_000_000
                }
            }
            out.append((dollars * 100).rounded())
        }
        return out
    }

    static func suggestions(texts: [String], tiers: [Tier]) -> Suggestions {
        var counts: [Double: Int] = [:]
        // A tier matches its cash value or its advertised amount (annuity prizes print the headline, e.g. "$1,000,000*").
        var lookup: [Double: Double] = [:]
        for t in tiers where t.kind != "free_ticket" {
            lookup[t.prizeCents] = t.prizeCents
            for a in amounts(in: t.description) { lookup[a] = t.prizeCents }
        }
        for text in texts {
            for a in amounts(in: text) {
                if let prize = lookup[a] { counts[prize, default: 0] += 1 }
            }
        }
        let free = tiers.contains { $0.kind == "free_ticket" } && texts.contains { $0.uppercased().contains("FREE") }
        let cash = counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.map(\.key)
        return Suggestions(cash: cash, freeTicket: free)
    }
}

/// Reads a winner-check result from a screenshot the person took (for example of the official NJ Lottery app).
/// The wording of other apps isn't known in advance, so this looks for common phrases and dollar amounts,
/// and the person always confirms before saving.
enum ResultReader {
    enum Outcome: Equatable {
        case notAWinner
        case won(cents: Double)
        case freeTicket
        case unknown
    }

    static let losingPhrases = ["not a winner", "non-winning", "non winning", "no win", "not winning", "did not win", "no prize", "sorry"]
    static let winningPhrases = ["winner", "you won", "you win", "congratulations", "prize", "winning ticket"]

    static func read(texts: [String], prizeCents: [Double] = []) -> Outcome {
        let joined = texts.joined(separator: " \n ").lowercased()
        if losingPhrases.contains(where: { joined.contains($0) }) { return .notAWinner }
        let looksLikeWin = winningPhrases.contains { joined.contains($0) }
        let amounts = texts.flatMap { PrizeReader.amounts(in: $0) }.filter { $0 > 0 }
        // Prefer amounts that are real prizes in the game; then the most frequent, then the largest.
        let candidates = prizeCents.isEmpty ? amounts : amounts.filter { prizeCents.contains($0) }
        if let best = Dictionary(grouping: candidates, by: { $0 }).max(by: { ($0.value.count, $0.key) < ($1.value.count, $1.key) })?.key, looksLikeWin || !prizeCents.isEmpty {
            return .won(cents: best)
        }
        if looksLikeWin && joined.contains("free") && joined.contains("ticket") { return .freeTicket }
        return .unknown
    }
}
