import Foundation

/// How a sync files what's new. Transfers between their own accounts come
/// first, so no rule or guess can hide one; then each merchant's own rule;
/// then pairs only their amounts and days give away; then guesses. All but a
/// certain transfer wait in Review, and a category they confirmed never moves.
public enum SyncFiling {
    public struct Filing: Hashable, Sendable {
        public let category: String
        /// Whether it waits in Review.
        public let needsReview: Bool

        public init(category: String, needsReview: Bool) {
            self.category = category
            self.needsReview = needsReview
        }
    }

    /// What to change, by transaction. `waiting` are the ones in Review, whose
    /// categories are still guesses: they teach nothing, and can turn out to be
    /// a transfer when the other side arrives. `unlearned` were filed as "just
    /// this one". `since` is the first day the sync asked for; pairs are filed
    /// from a pair's length before it, and unfiled ones from any day.
    public static func plan(
        for transactions: [Transaction], waiting: Set<UUID>, unlearned: Set<UUID> = [], rules stored: CategoryRules,
        kinds: [String: CategoryKind], categories: Set<String>, investing: Set<UUID>, since: Day
    ) -> [UUID: Filing] {
        let names = categories.union(stored.all.values).union(transactions.compactMap(\.category))
        let transfers = names.filter { (kinds[$0] ?? CategoryKind.guess($0)) == .transfer }
        func isTransfer(_ transaction: Transaction) -> Bool { transaction.category.map(transfers.contains) ?? false }
        var filings: [UUID: Filing] = [:]

        let confirmed = transactions.filter { !waiting.contains($0.id) && !unlearned.contains($0.id) }
        let everyday = learned(stored, from: confirmed, transfers: transfers, investing: investing, onInvesting: false)
        let trading = learned(stored, from: confirmed, transfers: transfers, investing: investing, onInvesting: true)
        func rules(for transaction: Transaction) -> CategoryRules { investing.contains(transaction.accountID) ? trading : everyday }
        // Pay, a cafe and a store can share a merchant's name on everyday accounts.
        let wordings = MerchantWordings(
            for: transactions.filter { ($0.category == nil || waiting.contains($0.id)) && !investing.contains($0.accountID) },
            confirmed: confirmed.filter { !investing.contains($0.accountID) }, stored: stored, kinds: kinds)
        /// Its rule's category, and whether it may be guessed at without one.
        func ruling(_ transaction: Transaction) -> (category: String?, mayGuess: Bool) {
            let rule = rules(for: transaction).category(for: transaction.merchant, incoming: transaction.amount > 0)
            guard !investing.contains(transaction.accountID) else { return (rule, true) }
            return switch wordings.answer(for: transaction, rule: rule) {
            case .file(let category): (category, true)
            case .merchant: (rule, true)
            case .unfamiliar, .largeDeposit: (nil, false)
            }
        }
        func isSpending(_ category: String) -> Bool { (kinds[category] ?? CategoryKind.guess(category)) == .spending }

        // Read well before `since`, so a side already filed there meets its
        // own partner rather than being taken by something new.
        let span = TransferMatch.maxCalendarDays(forBusinessDays: TransferMatch.dayTolerance)
        let recent = transactions.filter { $0.day.ordinal >= since.ordinal - 3 * span }
        let fileFrom = since.ordinal - span

        // 1. Certain transfers: both sides are worded like one.
        let sides = Set(recent.filter(TransferMatch.readsAsSide).map(\.id))
        let filed = recent.filter(isTransfer)
        let open = recent.filter { !isTransfer($0) && !$0.isSplit && ($0.category == nil || waiting.contains($0.id)) }
        var used = Set<UUID>()
        var certain = TransferMatch.match(filed, used: &used) { sides.contains($0.id) && sides.contains($1.id) }
        _ = TransferMatch.match(filed.filter { !used.contains($0.id) }, used: &used)
        certain += TransferMatch.match((filed + open).filter { sides.contains($0.id) && !used.contains($0.id) }, used: &used)
        let certainIDs = Set(certain.flatMap { [$0.outgoing, $0.incoming] })
        // A bill with a spending rule may only cost what a payment came to.
        let bills = Set(
            recent.filter { $0.amount < 0 && (ruling($0).category ?? rules(for: $0).category(for: $0.merchant)).map(isSpending) ?? false }.map(\.id))
        let asked = Set(certain.filter { bills.contains($0.outgoing) }.flatMap { [$0.outgoing, $0.incoming] })
        for transaction in recent where certainIDs.contains(transaction.id) && transaction.day.ordinal >= fileFrom {
            guard transaction.category == nil || waiting.contains(transaction.id) else { continue }
            filings[transaction.id] = Filing(
                category: isTransfer(transaction) ? transaction.category ?? TransferMatch.category : TransferMatch.category,
                needsReview: asked.contains(transaction.id))
        }

        // 2. The merchant's own rule, or its rule for this kind of transaction.
        for transaction in transactions where transaction.category == nil && filings[transaction.id] == nil {
            guard let category = ruling(transaction).category else { continue }
            // A payment onto a card isn't a refund, whatever was picked once.
            if transaction.amount > 0, TransferMatch.suggestsTransfer(transaction),
                isSpending(category)
            {
                continue
            }
            filings[transaction.id] = Filing(category: category, needsReview: true)
        }

        // 3. The same amount out of one account and into another, worded any way.
        let left = recent.compactMap { transaction -> Transaction? in
            guard !used.contains(transaction.id) else { return nil }
            var now = transaction
            now.category = filings[transaction.id]?.category ?? transaction.category
            return now.category == nil || isTransfer(now) ? now : nil
        }
        let likely = TransferMatch.match(left, used: &used) { $0.category == nil || $1.category == nil }
        let likelyIDs = Set(likely.flatMap { [$0.outgoing, $0.incoming] })
        for transaction in left where transaction.category == nil && likelyIDs.contains(transaction.id) && transaction.day.ordinal >= fileFrom {
            filings[transaction.id] = Filing(category: TransferMatch.category, needsReview: true)
        }

        // 4. A guess, except for what Review asks about as a one-sided transfer.
        for transaction in transactions where transaction.category == nil && filings[transaction.id] == nil {
            let trade = investing.contains(transaction.accountID)
            guard !TransferMatch.suggestsTransfer(transaction), ruling(transaction).mayGuess,
                // No common words for a trade: Shell there is a stock.
                let guess = CategoryGuess.category(
                    for: transaction, rules: rules(for: transaction), categories: trade ? [] : categories, skipping: trade ? [] : transfers),
                trade || !wordings.isTooLarge(transaction, for: guess)
            else { continue }
            filings[transaction.id] = Filing(category: guess, needsReview: true)
        }
        return filings
    }

    /// The rules for an account: the stored ones, with other merchants
    /// learning from `confirmed`. Investing and everyday accounts learn apart,
    /// since a store's rule would file a trade in its shares as spending or
    /// pay. An investing account takes a stored rule only for a transfer, or
    /// one something there was filed by.
    public static func learned(
        _ stored: CategoryRules, from confirmed: [Transaction], transfers: Set<String>, investing: Set<UUID>, onInvesting: Bool
    ) -> CategoryRules {
        let there = confirmed.filter { investing.contains($0.accountID) == onInvesting }
        guard onInvesting else { return stored.filling(from: there, skipping: transfers) }
        let used = there.reduce(into: [String: Set<String>]()) { used, transaction in
            if let category = transaction.category { used[CategoryRules.key(for: transaction), default: []].insert(category) }
        }
        return CategoryRules(stored.all.filter { transfers.contains($0.value) || used[$0.key]?.contains($0.value) == true })
            .filling(from: there, skipping: transfers)
    }
}
