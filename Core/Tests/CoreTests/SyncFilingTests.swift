import Core
import Foundation
import Testing

/// Seam 50: how a sync files what's new, in order.
@Suite struct SyncFilingTests {
    typealias Filing = SyncFiling.Filing
    let checking = UUID(), card = UUID(), savings = UUID(), brokerage = UUID()
    let gifts = CategoryRules([CategoryRules.key(merchant: "Payment", incoming: true): "Gifts"])

    func txn(_ account: UUID, _ merchant: String, _ amount: Decimal, day: Int = 14, _ category: String? = nil, statement: String = "") -> Transaction {
        Transaction(
            accountID: account, day: Day(year: 2026, month: 10, day: day), amount: amount,
            merchant: merchant, statement: statement, category: category, externalID: UUID().uuidString)
    }

    func thanks(_ amount: Decimal, day: Int = 14, _ category: String? = nil) -> Transaction {
        txn(card, "Payment", amount, day: day, category, statement: "Payment Thank You-Mobile")
    }
    func autopay(_ amount: Decimal, day: Int = 15, _ category: String? = nil) -> Transaction {
        txn(checking, "Card Company", amount, day: day, category, statement: "CARD COMPANY CREDIT CRD")
    }

    func plan(
        _ transactions: [Transaction], waiting: [Transaction] = [], unlearned: [Transaction] = [], rules: CategoryRules = CategoryRules()
    ) -> [UUID: Filing] {
        SyncFiling.plan(
            for: transactions, waiting: Set(waiting.map(\.id)), unlearned: Set(unlearned.map(\.id)), rules: rules, kinds: [:],
            categories: ["Eating Out", "Groceries", "Gifts"], investing: [brokerage], since: Day(year: 2026, month: 10, day: 1))
    }

    @Test func aCardPaymentIsATransferWhateverItsMerchantsRuleSays() {
        let into = thanks(400), out = autopay(-400)
        let filed = plan([into, out], waiting: [into, out], rules: gifts)
        #expect(filed == [into.id: Filing(category: "Transfer", needsReview: false), out.id: Filing(category: "Transfer", needsReview: false)])
    }

    /// The card's side often syncs a day before the bank's.
    @Test func aPaymentGuessedWrongIsPutRightWhenItsOtherSideArrives() {
        let into = thanks(400, "Gifts"), out = autopay(-400)
        let filed = plan([into, out], waiting: [into, out])
        #expect(filed[into.id] == Filing(category: "Transfer", needsReview: false))
        #expect(filed[out.id] == Filing(category: "Transfer", needsReview: false))
    }

    @Test func aCategoryTheyConfirmedStays() {
        let into = thanks(400, "Gifts"), out = autopay(-400)
        #expect(plan([into, out], waiting: [out])[into.id] == nil)
    }

    @Test func aPaymentAloneIsLeftToAskAboutNotFiledAsSpending() {
        let into = thanks(400)
        #expect(plan([into], waiting: [into], rules: gifts).isEmpty)
    }

    /// Coincidence: groceries on another card for what a card payment came to.
    @Test func aPurchaseOfTheSameAmountIsNeverTakenForThePayment() {
        let into = thanks(50)
        let new = txn(savings, "Corner Market", -50), guessed = txn(checking, "Corner Market", -50, "Groceries")
        let filed = plan([into, new, guessed], waiting: [into, new, guessed], rules: CategoryRules(["corner market": "Groceries"]))
        #expect(filed == [new.id: Filing(category: "Groceries", needsReview: true)])
    }

    @Test func aPairWithoutTellingWordingWaitsInReview() {
        let out = txn(checking, "Zelle", -500), into = txn(savings, "Mystery Credit", 500)
        let filed = plan([out, into], waiting: [out, into])
        #expect(filed[out.id] == Filing(category: "Transfer", needsReview: true))
        #expect(filed[into.id] == Filing(category: "Transfer", needsReview: true))
    }

    @Test func aMatchedPairAlreadyFiledAsTransfersLeavesReview() {
        let into = thanks(90, "Credit Card Payment"), out = autopay(-90, "Transfer")
        let filed = plan([into, out], waiting: [into, out])
        #expect(filed[into.id] == Filing(category: "Credit Card Payment", needsReview: false))
        #expect(filed[out.id] == Filing(category: "Transfer", needsReview: false))
    }

    @Test func onlyWhatTheyConfirmedTeaches() {
        let guessed = txn(card, "Harbor Goods", -20, day: 10, "Gifts"), new = txn(card, "Harbor Goods", -30)
        #expect(plan([guessed, new], waiting: [guessed, new])[new.id] == nil)
        #expect(plan([guessed, new], waiting: [new])[new.id] == Filing(category: "Gifts", needsReview: true))
    }

    @Test func aFilingMeantForJustOneTeachesNothing() {
        let once = txn(card, "Harbor Goods", -20, day: 10, "Gifts"), new = txn(card, "Harbor Goods", -30)
        #expect(plan([once, new], waiting: [new], unlearned: [once])[new.id] == nil)
    }

    @Test func aBillPaidByAutopayFollowsItsMerchantsRule() {
        let bill = txn(card, "Acme Insurance", -120, statement: "ACME INSURANCE AUTOPAY")
        let filed = plan([bill], waiting: [bill], rules: CategoryRules(["acme insurance": "Insurance"]))
        #expect(filed[bill.id] == Filing(category: "Insurance", needsReview: true))
    }

    /// "Reinvestment Vanguard ..." is a trade; the same word on a card isn't.
    @Test func aTransferWordInANameCountsOnlyOnInvestingAccounts() {
        let trade = txn(brokerage, "Reinvestment Anchor Fund", -12), purchase = txn(card, "Anchor Tavern", -30)
        let filed = plan([trade, purchase], waiting: [trade, purchase], rules: CategoryRules(["anchor": "Transfer"]))
        #expect(filed == [trade.id: Filing(category: "Transfer", needsReview: true)])
    }

    /// A company they shop at (or work for) is also a stock they hold.
    @Test func aStoresRuleNeverFilesATradeInItsShares() {
        let shopped = txn(card, "Corner Market", -20, day: 2, "Groceries"), paid = txn(checking, "Corner Market", 900, day: 2, "Paychecks")
        let bought = txn(brokerage, "Corner Market", -400), sold = txn(brokerage, "Corner Market", 700)
        let fuel = txn(brokerage, "Shell", -50)
        let filed = SyncFiling.plan(
            for: [shopped, paid, bought, sold, fuel], waiting: [bought.id, sold.id, fuel.id],
            rules: CategoryRules(["corner market": "Groceries"]), kinds: [:], categories: ["Groceries", "Paychecks", "Gas"],
            investing: [brokerage], since: Day(year: 2026, month: 10, day: 1))
        #expect(filed.isEmpty)
    }

    @Test func whatTheyConfirmedOnABrokerageStillTeachesIt() {
        let before = txn(brokerage, "Dividend Received", 5, day: 2, "Dividends"), new = txn(brokerage, "Dividend Received", 6)
        #expect(plan([before, new], waiting: [new])[new.id] == Filing(category: "Dividends", needsReview: true))
    }

    @Test func alwaysOnABrokerageBeatsItsOlderFilings() {
        let old = (1...3).map { txn(brokerage, "Dividend Received", 5, day: $0, "Interest") }
        let chosen = txn(brokerage, "Dividend Received", 5, day: 4, "Dividends"), new = txn(brokerage, "Dividend Received", 6)
        let rules = CategoryRules([CategoryRules.key(merchant: "Dividend Received", incoming: true): "Dividends"])
        #expect(plan(old + [chosen, new], waiting: [new], rules: rules)[new.id]?.category == "Dividends")
    }

    @Test func aTradeTeachesNothingAboutTheStore() {
        let sold = txn(brokerage, "Corner Market", 700, day: 2, "Capital Gains"), refund = txn(card, "Corner Market", 15)
        #expect(plan([sold, refund], waiting: [refund])[refund.id] == nil)
    }

    /// A bill on one card for what a payment onto another came to. Either
    /// could be right, so it's asked about.
    @Test func aPairWhoseBillHasASpendingRuleWaitsInReview() {
        let bill = txn(checking, "Acme Insurance", -120, statement: "ACME INSURANCE AUTOPAY"), into = thanks(120)
        let filed = plan([bill, into], waiting: [bill, into], rules: CategoryRules(["acme insurance": "Insurance"]))
        #expect(filed[bill.id]?.needsReview == true)
        #expect(filed[into.id]?.needsReview == true)
    }
}
