import Core
import Foundation
import Testing

/// Seam 51: one merchant whose bank wording tells several kinds of
/// transaction apart (pay, the office cafe, an online order).
@Suite struct MerchantWordingsTests {
    let checking = UUID(), card = UUID()
    let kinds: [String: CategoryKind] = ["Paychecks": .income, "Transfer": .transfer]

    func txn(_ amount: Decimal, _ statement: String, _ category: String? = nil, day: Int = 5) -> Transaction {
        Transaction(
            accountID: amount > 0 ? checking : card, day: Day(year: 2026, month: 10, day: day), amount: amount, merchant: "Acme",
            statement: statement, category: category, externalID: UUID().uuidString)
    }
    var pay: [Transaction] { [txn(2700, "ACME ASSOCS.", "Paychecks", day: 1), txn(2700, "ACME ASSOCS.", "Paychecks", day: 2)] }
    var lunches: [Transaction] { (1...5).map { txn(-14, "CAF ACME TOWER CITY", "Eating Out", day: $0) } }
    var orders: [Transaction] { [txn(-90, "ACMEXXXXXXXXXXX0000", "Shopping", day: 1), txn(-60, "Acme100000000000001", "Shopping", day: 2)] }

    func filed(_ new: Transaction, after history: [Transaction], rules: [String: String] = [:]) -> String? {
        SyncFiling.plan(
            for: history + [new], waiting: [new.id], rules: CategoryRules(rules), kinds: kinds,
            categories: ["Eating Out", "Shopping", "Paychecks"], investing: [], since: Day(year: 2026, month: 10, day: 1))[new.id]?.category
    }

    @Test func eachKindFollowsItsOwnWording() {
        let history = pay + lunches + orders
        let rules = ["acme": "Eating Out", "+acme": "Paychecks"]
        #expect(filed(txn(-17, "CAF ACME TOWER C"), after: history, rules: rules) == "Eating Out")
        #expect(filed(txn(-300, "Acme100000000000002"), after: history, rules: rules) == "Shopping")
        #expect(filed(txn(2600, "ACME ASSOCS."), after: history, rules: rules) == "Paychecks")
    }

    @Test func aPaycheckIsPayWhateverTheMerchantsRuleSays() {
        #expect(filed(txn(2600, "ACME ASSOCS."), after: pay, rules: ["+acme": "Shopping"]) == "Paychecks")
    }

    @Test func aRefundIsNeverTakenForPay() {
        #expect(filed(txn(30, "ACME REFUND 0042"), after: pay, rules: ["+acme": "Paychecks"]) == nil)
    }

    @Test func unfamiliarWordingIsAskedAboutOnlyWhenTheMerchantHasSeveralKinds() {
        #expect(filed(txn(-8, "ACME GARAGE"), after: lunches + orders, rules: ["acme": "Eating Out"]) == nil)
        #expect(filed(txn(-8, "ACME GARAGE"), after: lunches, rules: ["acme": "Eating Out"]) == "Eating Out")
    }

    @Test func oneStrayFilingDoesNotSplitAMerchant() {
        let stray = txn(-20, "ACME ANNEX", "Shopping")
        #expect(filed(txn(-8, "ACME GARAGE"), after: lunches + [stray]) == "Eating Out")
    }

    /// A delivery app names a new restaurant each time.
    @Test func newWordingThatStartsLikeKnownOnesFollowsThem() {
        let meals = (1...3).map { txn(-20, "APP *ACME PLACE\($0 == 1 ? "ONE" : $0 == 2 ? "TWO" : "TEN")", "Eating Out", day: $0) }
        let groceries = (1...2).map { txn(-60, "APP *ACME MARKET", "Shopping", day: $0) }
        #expect(filed(txn(-18, "APP *ACME NOODLES"), after: lunches + meals + groceries) == "Eating Out")
        #expect(filed(txn(30, "ACME ASSOCS REFUND"), after: pay, rules: ["+acme": "Paychecks"]) == nil)
    }

    @Test func aLargeDepositIsNeverFiledAsSpending() {
        #expect(filed(txn(1500, "ACME"), after: [], rules: ["+acme": "Shopping"]) == nil)
        #expect(filed(txn(40, "ACME"), after: [], rules: ["+acme": "Shopping"]) == "Shopping")
    }

    @Test func alwaysForOneKindBeatsItsOlderFilings() {
        let key = MerchantWordings.key(for: txn(-9, "Acme100000000000001"))
        #expect(filed(txn(-300, "Acme100000000000002"), after: lunches + orders, rules: ["acme": "Eating Out", key: "Gifts"]) == "Gifts")
        #expect(filed(txn(-17, "CAF ACME TOWER C"), after: lunches + orders, rules: ["acme": "Eating Out", key: "Gifts"]) == "Eating Out")
    }

    /// What "Always" covers: this kind, or the whole merchant.
    @Test func alwaysCoversOneKindWhenAnotherIsFiledDifferently() {
        func apart(_ new: Transaction, _ category: String, _ history: [Transaction]) -> Bool {
            MerchantWordings(for: [new], confirmed: history, stored: CategoryRules(), kinds: kinds).keepsApart(new, as: category)
        }
        #expect(apart(txn(-300, "Acme100000000000002"), "Shopping", lunches))
        #expect(apart(txn(30, "ACME REFUND"), "Shopping", pay))
        #expect(!apart(txn(-17, "CAF ACME TOWER C"), "Groceries", lunches))
        #expect(!apart(txn(-8, "ACME GARAGE"), "Eating Out", lunches))
    }

    @Test func alwaysOnADeliveryAppCoversEveryRestaurant() {
        let meals =
            (1...3).map { txn(-20, "APP *ACME THAI", "Miscellaneous", day: $0) } + (1...2).map { txn(-20, "APP *ACME BURGERS", "Miscellaneous", day: $0) }
        let new = txn(-18, "APP *ACME THAI")
        let wordings = MerchantWordings(for: [new], confirmed: meals, stored: CategoryRules(), kinds: kinds)
        #expect(!wordings.keepsApart(new, as: "Eating Out"))
    }

    @Test func aKindsOwnRuleHoldsEvenWhenTheOthersAreFew() {
        let key = MerchantWordings.key(for: txn(-9, "Acme100000000000001"))
        #expect(filed(txn(-300, "Acme100000000000002"), after: [lunches[0]], rules: ["acme": "Eating Out", key: "Shopping"]) == "Shopping")
    }

    @Test func aBillWithNewWordingIsStillAskedAboutBeforeItIsATransfer() {
        let bill = txn(-120, "ACME AUTOPAY"), history = lunches + orders
        let into = Transaction(
            accountID: checking, day: bill.day, amount: 120, merchant: "Payment", statement: "Payment Thank You-Mobile", externalID: "p")
        let filings = SyncFiling.plan(
            for: history + [bill, into], waiting: [bill.id, into.id], rules: CategoryRules(["acme": "Eating Out"]), kinds: kinds,
            categories: [], investing: [], since: Day(year: 2026, month: 10, day: 1))
        #expect(filings[bill.id]?.needsReview != false)
    }
}
