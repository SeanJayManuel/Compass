import Core
import SwiftData
import SwiftUI

/// Where am I? As the Workbench draft, card for card:
/// net worth with asset allocation beside it, the Accounts by class,
/// flexible left this month, then the goals.
struct MoneyOverview: View {
    @Environment(NetWorthCache.self) private var cache
    @Query(sort: \GoalRecord.createdAt) private var goalRecords: [GoalRecord]
    @AppStorage("netWorth.range") private var range = TimeRange.oneYear
    @State private var today = Day(.now, in: .current)
    @State private var scrollActivity = ScrollActivity()
    @State private var position = ScrollPosition(edge: .top)
    /// Wide enough for allocation to sit beside net worth rather than under it.
    @State private var wide = true
    /// Whether the goals are built. They sit below the fold, so they wait
    /// until they're scrolled to or asked for, then stay.
    @State private var showsGoals = false
    @Environment(Navigator.self) private var navigator
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    #if DEBUG
        @State private var openedDebugGoal = false
    #endif

    var body: some View {
        let breakdown = cache.breakdown
        let series = breakdown.map(\.netWorth)
        let visible = NetWorthSeries.trim(series, to: range, endingOn: cache.today)

        ScrollViewReader { scroller in
            ScrollView {
                VStack(alignment: .leading, spacing: Spacing.l) {
                    SyncMessages()

                    let netWorth = ScrubbableNetWorth(
                        series: series, visible: visible, markers: markers(on: visible),
                        visibleBreakdown: trimmedBreakdown(breakdown),
                        accessible: breakdown.last?.accessible, today: cache.today, range: $range,
                        chartHeight: 200,
                        target: nextNetWorthGoal(above: series.last?.total)
                    )
                    .card(padding: Spacing.m)
                    Group {
                        if wide {
                            HStack(alignment: .top, spacing: Spacing.m) {
                                netWorth
                                if let latest = breakdown.last {
                                    AssetAllocation(latest: latest, fillsHeight: true)
                                        .frame(width: 300 * TextSize.current.scale)
                                }
                            }
                            .fixedSize(horizontal: false, vertical: true)
                        } else {
                            netWorth
                            if let latest = breakdown.last { AssetAllocation(latest: latest) }
                        }
                    }

                    AccountsBreakdown(today: today)

                    FlexibleRow(today: today)

                    if showsGoals {
                        GoalsCard { id in withAnimation(Motion.change) { scroller.scrollTo(id, anchor: .top) } }
                    } else {
                        // About a card's height, so the scroll bar barely moves.
                        Color.clear.frame(height: 400 * TextSize.current.scale)
                            .onScrollVisibilityChange(threshold: 0.01) { if $0 { showsGoals = true } }
                    }
                }
                .screenColumn()
                .environment(\.scrollActivity, scrollActivity)
                .onGeometryChange(for: Bool.self) {
                    $0.size.width >= 900 * TextSize.current.scale
                } action: {
                    wide = $0
                }
            }
            .onScrollPhaseChange { _, phase in
                scrollActivity.phaseChanged(to: phase)
            }
            .scrollPosition($position)
            #if DEBUG
                .task { await scrollTest() }
            #endif
            .background(Palette.canvas)
            // VoiceOver moves through what's there, not by scrolling.
            .onChange(of: voiceOver || navigator.goalToOpen != nil, initial: true) { _, needed in if needed { showsGoals = true } }
            #if DEBUG
                .onChange(of: goalRecords.count, initial: true) { _, _ in openDebugGoalIfRequested() }
            #endif
            .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
                today = Day(.now, in: .current)
            }
        }
    }

    #if DEBUG
        /// `--open-goal "<name>"` opens that goal, so a snapshot can render it.
        private func openDebugGoalIfRequested() {
            guard !openedDebugGoal, let name = DebugSupport.openGoalName,
                let record = goalRecords.first(where: { $0.name == name })
            else { return }
            openedDebugGoal = true
            navigator.goalToOpen = record.id
        }

        /// `--scroll-test`: three seconds down, three back up, until quit.
        private func scrollTest() async {
            guard DebugSupport.scrollTest else { return }
            try? await Task.sleep(for: .seconds(3))
            while !Task.isCancelled {
                withAnimation(.linear(duration: 3)) { position.scrollTo(edge: .bottom) }
                try? await Task.sleep(for: .seconds(3.5))
                withAnimation(.linear(duration: 3)) { position.scrollTo(edge: .top) }
                try? await Task.sleep(for: .seconds(3.5))
            }
        }
    #endif

    /// The smallest active net worth goal still above today's total.
    private func nextNetWorthGoal(above total: Decimal?) -> (name: String, value: Decimal)? {
        guard let total else { return nil }
        return goalRecords.map(\.goal)
            .filter { goal in
                if case .netWorth = goal.kind, case .active = goal.status { return goal.target > total }
                return false
            }
            .min { $0.target < $1.target }
            .map { ($0.name, $0.target) }
    }

    private func trimmedBreakdown(_ breakdown: [DailyBreakdown]) -> [DailyBreakdown] {
        guard let start = range.start(endingOn: cache.today) else { return breakdown }
        return breakdown.filter { $0.day >= start }
    }

    /// Reached goals, as small marks on the net worth line.
    private func markers(on series: [DailyTotal]) -> [GoalMarker] {
        let byDay = Dictionary(series.map { ($0.day, $0.total) }, uniquingKeysWith: { first, _ in first })
        return goalRecords.compactMap { record in
            guard case .achieved(let day, _) = record.goal.status, let total = byDay[day] else { return nil }
            return GoalMarker(id: record.id, name: record.name, day: day, total: total)
        }
    }
}

/// A glance card's title and the way into its screen. Shared with the life overview.
struct GlanceHeader: View {
    let title: String
    let link: String
    let action: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            // The draft's card title: body size, semibold.
            Text(title).font(Typeface.body.weight(.semibold)).foregroundStyle(Palette.ink)
            Spacer(minLength: Spacing.s)
            Button(action: action) {
                HStack(spacing: Spacing.xs) {
                    Text(link)
                    Image(systemName: "chevron.right").font(AccountsSmallType.icon).accessibilityHidden(true)
                }
            }
            .linkButton().font(Typeface.detail)
        }
    }
}

/// The flexible amount left this month, as Spending leads with it, in one
/// slim row: the figure, then the meter with the pace in words under it.
private struct FlexibleRow: View {
    let today: Day
    @Environment(Navigator.self) private var navigator
    @Query private var budgetRecords: [BudgetRecord]
    @Query private var payRecords: [PayProfileRecord]
    @Query private var kindRecords: [CategoryKindRecord]
    @Query private var records: [TransactionRecord]
    @Environment(\.modelContext) private var context
    @Environment(PayCache.self) private var pay
    @Environment(\.rowDensity) private var density
    /// The month's plan as Spending shows it (pay-planned income, flexible as
    /// what's left), read when the budget, pay settings or paychecks change,
    /// not on every draw. Nil until the paychecks are in.
    @State private var plan: BudgetPlan?

    init(today: Day) {
        self.today = today
        let month = Month(today)
        // Last month too, so a transfer whose other side landed before the 1st still pairs.
        let first = month.adding(-1).firstDay.ordinal, last = month.adding(1).firstDay.ordinal
        var descriptor = FetchDescriptor<TransactionRecord>(predicate: #Predicate { $0.dayOrdinal >= first && $0.dayOrdinal < last })
        // Reading each stored field costs time; flexible spending and pairing
        // transfers need only these.
        // `withNotes` reads the rest; fetched here, not faulted in one by one.
        descriptor.propertiesToFetch = [
            \.id, \.accountID, \.dayOrdinal, \.amount, \.category, \.reimbursable, \.reimbursableAmount,
            \.paidFromGoal, \.paidFromGoalAmount, \.note, \.oneOff, \.splitsData
        ]
        _records = Query(descriptor)
    }

    var body: some View {
        let month = Month(today)
        let title = Text("Flexible left in \(month.monthName)").font(Typeface.body.weight(.semibold)).foregroundStyle(Palette.ink)
            .accessibilityAddTraits(.isHeader)
        Group {
            if let plan, plan.flexibleBudget > 0 {
                let pace = FlexBudget.month(month, today: today, transactions: transactions, kinds: kinds, plan: plan)
                let meter = VStack(alignment: .leading, spacing: Spacing.xs) {
                    PaceMeter(
                        spent: pace.flexibleSpent, budget: pace.flexibleBudget, expected: pace.expectedSoFar,
                        tone: pace.standing.tone, showsPace: pace.daysLeft > 0, thickness: 6)
                    Text(pace.paceInWords)
                        .font(Typeface.detail)
                        .foregroundStyle(pace.standing.tone == .neutral ? Palette.inkSecondary : pace.standing.tone.color)
                }
                if density == .regular {
                    HStack(alignment: .center, spacing: Spacing.xl) {
                        VStack(alignment: .leading, spacing: Spacing.xs) {
                            title
                            figure(pace)
                        }
                        .fixedSize()
                        meter
                    }
                } else {
                    VStack(alignment: .leading, spacing: Spacing.s) {
                        title
                        figure(pace)
                        meter
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: Spacing.xs) {
                    title
                    // The paychecks aren't read yet (just after launch): say so, not "no budget".
                    Text(plan == nil ? "Measuring…" : "No flexible budget yet. Set one up in Spending to see what's left each month.")
                        .font(Typeface.body).foregroundStyle(Palette.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .card(padding: Spacing.m)
        .contentShape(.rect)
        .onTapGesture { navigator.screen = .spending }
        .accessibilityAddTraits(.isButton)
        // A new paycheck moves planned income, and so the flexible budget.
        .task(
            id: PlanInputs(
                budget: budgetRecords.first?.planData, pay: payRecords.first?.profileData, paychecks: pay.version,
                kinds: kinds, month: Month(today))
        ) {
            guard let paychecks = pay.paychecks(forProfile: payRecords.first?.profileData) else { return }
            plan = (try? CompassStore(context: context).budgetPlan(for: Month(today), paychecks: paychecks)) ?? BudgetPlan(flexibleBudget: 0)
        }
    }

    private func figure(_ pace: FlexBudgetMonth) -> some View {
        let left = pace.flexibleRemaining
        return HStack(alignment: .firstTextBaseline, spacing: Spacing.s) {
            Text(left >= 0 ? left.wholeDollars : "\((-left).wholeDollars) over")
                .font(Typeface.section).monospacedDigit()
                .foregroundStyle(left >= 0 ? Palette.ink : Palette.failure)
            Text("of \(pace.flexibleBudget.wholeDollars)")
                .font(Typeface.detail).foregroundStyle(Palette.inkSecondary)
        }
        .privateAmount()
    }

    private var kinds: [String: CategoryKind] {
        Dictionary(
            kindRecords.compactMap { record in CategoryKind(rawValue: record.kindRaw).map { (record.category, $0) } },
            uniquingKeysWith: { first, _ in first })
    }

    /// Built field by field: `record.transaction` would read every field back
    /// in. Matched transfers read as filed, as on Spending's budget.
    private var transactions: [Core.Transaction] {
        TransferMatch.asFiled(
            records.map { record in
                record.withNotes(
                    Core.Transaction(
                        id: record.id, accountID: record.accountID, day: Day(ordinal: record.dayOrdinal),
                        amount: record.amount, merchant: "", category: record.category, externalID: ""))
            }, kinds: kinds)
    }
}

/// What the overview's plan is read from: the budget, pay settings and this month's transactions.
private struct PlanInputs: Hashable {
    var budget: Data?
    var pay: Data?
    var paychecks: Int
    var kinds: [String: CategoryKind]
    var month: Month
}
