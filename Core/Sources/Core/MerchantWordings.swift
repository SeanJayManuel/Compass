import Foundation

/// One merchant name can cover several kinds of transaction: pay from an
/// employer, lunch in its cafe, an order from its store. The bank's wording
/// tells them apart, so each kind can have a category of its own.
public struct MerchantWordings: Sendable {
    public enum Answer: Hashable, Sendable {
        /// The category this kind is filed under.
        case file(String)
        /// The merchant's kinds go to different categories and this is none
        /// of them: a guess would only be one of theirs.
        case unfamiliar
        /// Too much money in to be a refund.
        case largeDeposit
        /// Nothing to add to the merchant's rule.
        case merchant
    }

    /// A larger deposit is never filed as spending, only asked about.
    public static let largestRefund: Decimal = 1000

    private struct Tally: Sendable {
        var counts: [String: (count: Int, latest: Day)] = [:]
        var total = 0
    }

    private let tallies: [String: [String: Tally]]
    private let stored: [String: String]
    private let storedWordings: [String: [String: String]]
    private let kinds: [String: CategoryKind]

    /// Reads only the merchants in `transactions`. `confirmed` are the
    /// everyday accounts' confirmed filings.
    public init(for transactions: [Transaction], confirmed: [Transaction], stored: CategoryRules, kinds: [String: CategoryKind]) {
        let keys = Set(transactions.map(CategoryRules.key(for:)))
        // Each name is keyed once; most merchants aren't asked about.
        var asked: [String: Bool] = [:]
        var tallies: [String: [String: Tally]] = [:]
        for transaction in confirmed where !transaction.isSplit {
            guard let category = transaction.category else { continue }
            let isAsked =
                asked[transaction.merchant]
                ?? [false, true].contains { keys.contains(CategoryRules.key(merchant: transaction.merchant, incoming: $0)) }
            asked[transaction.merchant] = isAsked
            guard isAsked else { continue }
            let key = CategoryRules.key(for: transaction), wording = Self.wording(transaction.statement)
            guard keys.contains(key), !wording.isEmpty else { continue }
            var tally = tallies[key]?[wording] ?? Tally()
            let current = tally.counts[category] ?? (0, transaction.day)
            tally.counts[category] = (current.count + 1, max(current.latest, transaction.day))
            tally.total += 1
            tallies[key, default: [:]][wording] = tally
        }
        self.tallies = tallies
        self.kinds = kinds
        self.stored = stored.all
        storedWordings = stored.all.reduce(into: [:]) { result, rule in
            guard let (merchant, wording) = Self.parts(ofKey: rule.key) else { return }
            result[merchant, default: [:]][wording] = rule.value
        }
    }

    /// The bank's text down to what kind of transaction it is: its first three
    /// words, without order and store numbers ("ACMEXXXXXXX0000" is "acme").
    /// Later words are often a city, cut short differently by each bank.
    public static func wording(_ statement: String) -> String {
        statement.lowercased().split { !$0.isLetter && !$0.isNumber }
            .compactMap { word -> Substring? in
                guard let digit = word.firstIndex(where: \.isNumber) else { return word }
                var letters = word[..<digit]
                while letters.last == "x" { letters.removeLast() }
                return letters.count >= 4 ? letters : nil
            }
            .prefix(3).joined(separator: " ")
    }

    /// The rule key for one kind of a merchant's transactions. No merchant's
    /// key has a "|".
    public static func key(for transaction: Transaction) -> String {
        CategoryRules.key(for: transaction) + "|" + wording(transaction.statement)
    }

    /// The merchant's key and the wording of a key made by `key(for:)`; nil
    /// for a whole merchant's.
    public static func parts(ofKey key: String) -> (merchant: String, wording: String)? {
        guard let bar = key.firstIndex(of: "|") else { return nil }
        return (String(key[..<bar]), String(key[key.index(after: bar)...]))
    }

    /// What to do with a transaction whose merchant's rule is `rule`.
    public func answer(for transaction: Transaction, rule: String?) -> Answer {
        let key = CategoryRules.key(for: transaction), wording = Self.wording(transaction.statement)
        let incoming = transaction.amount > 0
        var answer = Answer.merchant
        if !wording.isEmpty {
            let own = category(of: wording, merchant: key)
            if let ruled = storedWordings[key]?[wording] {
                answer = .file(ruled)
            } else if isMixed(key) {
                answer = (own ?? (incoming || isKnown(wording, merchant: key) ? nil : alike(wording, merchant: key))).map(Answer.file) ?? .unfamiliar
            } else if incoming, let own, isEstablished(wording, merchant: key), kind(own) == .income {
                answer = .file(own)
            } else if incoming, let rule, kind(rule) == .income, tallies[key]?[wording] == nil, !established(key).isEmpty {
                // Pay has a wording of its own; a refund isn't pay.
                answer = .unfamiliar
            }
        }
        let result: String? = if case .file(let category) = answer { category } else { answer == .merchant ? rule : nil }
        if let result, isTooLarge(transaction, for: result) { return .largeDeposit }
        return answer
    }

    public func isTooLarge(_ transaction: Transaction, for category: String) -> Bool {
        transaction.amount > Self.largestRefund && kind(category) == .spending
    }

    /// Whether filing this under `category` always should cover only its kind,
    /// because the merchant's other kinds go elsewhere.
    public func keepsApart(_ transaction: Transaction, as category: String) -> Bool {
        let key = CategoryRules.key(for: transaction), wording = Self.wording(transaction.statement)
        guard !wording.isEmpty else { return false }
        return isMixed(key)
            || established(key).contains {
                $0 != wording && self.category(of: $0, merchant: key) != category
                    && (transaction.amount > 0 || !Self.startAlike($0, wording))
            }
    }

    private static func startAlike(_ a: String, _ b: String) -> Bool {
        let start = a.split(separator: " ").prefix(2)
        return start.count == 2 && start == b.split(separator: " ").prefix(2)
    }

    private func isKnown(_ wording: String, merchant key: String) -> Bool { tallies[key]?[wording] != nil }

    /// Where the merchant's wordings starting with the same two words were
    /// filed most ("dd doordash" and a restaurant). Not for money in, where
    /// an employer's refund can start like its pay.
    private func alike(_ wording: String, merchant key: String) -> String? {
        var counts: [String: Int] = [:]
        for (other, tally) in tallies[key, default: [:]] where Self.startAlike(other, wording) {
            guard let category = category(of: other, merchant: key) else { continue }
            counts[category, default: 0] += tally.total
        }
        return counts.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key
    }

    private func kind(_ category: String) -> CategoryKind { kinds[category] ?? CategoryKind.guess(category) }

    /// Filed at least twice, so one stray doesn't make a kind, or by a rule of
    /// its own. Transfers are each their own occasion and make none.
    private func isEstablished(_ wording: String, merchant key: String) -> Bool {
        guard category(of: wording, merchant: key) != nil else { return false }
        return storedWordings[key]?[wording] != nil || (tallies[key]?[wording]?.total ?? 0) >= 2
    }

    private func established(_ key: String) -> [String] {
        Set(tallies[key, default: [:]].keys).union(storedWordings[key, default: [:]].keys).filter { isEstablished($0, merchant: key) }
    }

    private func isMixed(_ key: String) -> Bool {
        Set(established(key).compactMap { category(of: $0, merchant: key) }).count > 1
    }

    /// Its own rule; the merchant's, once something worded this way was filed
    /// by it; else where it was filed most, a tie going to the latest.
    private func category(of wording: String, merchant key: String) -> String? {
        if let own = storedWordings[key]?[wording] { return own }
        guard let counts = tallies[key]?[wording]?.counts else { return nil }
        if let rule = stored[key], counts[rule] != nil { return rule }
        let most = counts.max { ($0.value.count, $0.value.latest, $1.key) < ($1.value.count, $1.value.latest, $0.key) }?.key
        return most.flatMap { kind($0) == .transfer ? nil : $0 }
    }
}
