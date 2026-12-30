import AppKit
import Core
import SwiftData
import SwiftUI

/// A goal's own row, to scroll to. Not the goal's bare id: its next-goal
/// suggestion and its step in another goal's chain carry that too.
struct GoalRowID: Hashable {
    let goal: UUID
}

/// Am I on pace? The Money overview's goals: the ones still being worked on,
/// each opening in place to its story, then what's been reached and retired.
struct GoalsCard: View {
    /// Brings a goal's row into view, for one opened from ⌘K.
    let reveal: (GoalRowID) -> Void
    @Environment(\.modelContext) private var context
    @Environment(\.rowDensity) private var density
    @Environment(NetWorthCache.self) private var cache
    @Environment(Navigator.self) private var navigator
    @Query(sort: \GoalRecord.createdAt) private var goalRecords: [GoalRecord]
    @Query(sort: \AccountRecord.createdAt) private var accountRecords: [AccountRecord]
    @State private var editing: Goal?
    @State private var retiring: Goal?
    @State private var photoFor: UUID?
    @State private var error: String?
    /// The goals whose details are open. Several can be, as with accounts, so
    /// opening one never moves the row under the pointer. Not remembered, so
    /// opening the screen never starts a fetch.
    @State private var opened: Set<UUID> = []
    /// Goals reached since the last visit stay in the list for this visit, so
    /// the moment isn't lost. Only ever added to: the goals reached and not yet
    /// celebrated when the screen appears, and any goal reached while it is
    /// open (`pendingCelebrations`). The list shows these rows and nothing
    /// else, never `celebrated` read live: the celebration saves that flag the
    /// moment it starts, and a live filter would drop the row mid-animation.
    /// Because the set is built with `formUnion`, it doesn't matter whether
    /// this card's `onAppear` or a row's celebration runs first; a row's own
    /// insert (see `celebrated`) is never overwritten.
    @State private var keptForVisit: Set<UUID> = []
    @State private var reachedOpen = false
    @State private var retiredOpen = false

    var body: some View {
        let goals = goalRecords.map(\.goal)
        let names = Dictionary(accountRecords.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        let drafts = goalRecords.filter { record in
            record.statusRaw == "achieved" && !record.successorDismissed
                && !goals.contains { $0.predecessorID == record.id }
        }
        let entries = listEntries(goals: goals)

        VStack(alignment: .leading, spacing: Spacing.m) {
            HStack(alignment: .firstTextBaseline) {
                Text("Goals").font(Typeface.body.weight(.semibold)).foregroundStyle(Palette.ink)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: Spacing.s)
                Button("New goal") { editing = Goal(name: "", kind: .netWorth, target: 0) }
                    .linkButton().font(Typeface.detail)
            }
            if let error {
                Label(error, systemImage: "exclamationmark.triangle.fill").font(Typeface.body).foregroundStyle(Palette.failure)
            }
            ForEach(drafts) { record in
                SuccessorDraft(
                    predecessor: record.goal,
                    accept: { accept(GoalLifecycle.successor(of: record.goal)) },
                    edit: { editing = GoalLifecycle.successor(of: record.goal) },
                    dismiss: {
                        record.successorDismissed = true
                        SaveFailures.shared.attempt { try context.save() }
                    })
            }
            if entries.isEmpty && drafts.isEmpty {
                Text("Set a goal for net worth, a group of accounts, or financial independence, and Compass tracks your pace toward it.")
                    .font(Typeface.body).foregroundStyle(Palette.inkSecondary)
            }
            if !entries.isEmpty {
                GoalList(
                    entries: entries, accountNames: names, today: cache.today, opened: opened,
                    toggle: toggle,
                    edit: { editing = $0 },
                    retire: { retiring = $0 },
                    celebrated: { id in
                        keptForVisit.insert(id)
                        goalRecords.first { $0.id == id }?.celebrated = true
                        SaveFailures.shared.attempt { try context.save() }
                    },
                    details: { details(of: $0, goals: goals, names: names) })
            }
            reached(goals: goals, names: names)
            retired(goals: goals)
        }
        .card(padding: Spacing.m)
        .sheet(item: $editing) { GoalEditor(goal: $0, accounts: accountRecords.map(\.account)) }
        .sheet(item: $retiring) { RetireSheet(goal: $0) }
        .fileImporter(
            isPresented: Binding(get: { photoFor != nil }, set: { if !$0 { photoFor = nil } }),
            allowedContentTypes: [.image]
        ) { result in
            if let id = photoFor, let url = try? result.get() { attachPhoto(url, to: id) }
            photoFor = nil
        }
        .onAppear {
            if !pendingCelebrations.isEmpty { keptForVisit.formUnion(pendingCelebrations) }
        }
        // A goal reached while the screen is open (a sync lands) is kept too, so
        // its row stays and plays the celebration. Adds only, never removes:
        // the celebration clears the flag as it starts.
        .onChange(of: pendingCelebrations) { _, pending in keptForVisit.formUnion(pending) }
        .onChange(of: navigator.goalToOpen, initial: true) { _, id in
            guard let id else { return }
            navigator.goalToOpen = nil
            show(id)
        }
    }

    // MARK: Reached and retired

    /// What's been reached, folded away except a reward still to claim.
    @ViewBuilder
    private func reached(goals: [Goal], names: [UUID: String]) -> some View {
        let events = GoalLifecycle.milestones(in: goals)
        let unclaimed = events.filter(\.hasRewardToClaim)
        let rest = events.filter { !$0.hasRewardToClaim }
        if !unclaimed.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(unclaimed) { milestone($0, goals: goals, names: names) }
            }
        }
        if !rest.isEmpty {
            DisclosureGroup(isExpanded: $reachedOpen) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(rest) { milestone($0, goals: goals, names: names) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } label: {
                Text("Reached (\(rest.filter { $0.kind == .reached }.count))").font(Typeface.body).foregroundStyle(Palette.inkSecondary)
            }
        }
    }

    /// A reached goal opens in place, unless its row is still in the list above.
    @ViewBuilder
    private func milestone(_ event: Milestone, goals: [Goal], names: [UUID: String]) -> some View {
        let opens = event.kind == .reached && !keptForVisit.contains(event.goal.id)
        let isOpen = opens && opened.contains(event.goal.id)
        VStack(alignment: .leading, spacing: 0) {
            MilestoneRow(
                event: event,
                photo: goalRecords.first { $0.id == event.goal.id }?.rewardPhoto,
                compact: density == .compact,
                isOpen: isOpen,
                action: opens ? { toggle(event.goal.id) } : nil,
                onClaim: { claim(event.goal) },
                onPhoto: { photoFor = event.goal.id })
            if isOpen {
                details(of: event.goal, goals: goals, names: names, showsHeader: true)
            }
        }
        .id(opens ? AnyHashable(GoalRowID(goal: event.goal.id)) : AnyHashable(event.id))
    }

    @ViewBuilder
    private func retired(goals: [Goal]) -> some View {
        let retired = goals.filter { if case .retired = $0.status { true } else { false } }
        if !retired.isEmpty {
            DisclosureGroup(isExpanded: $retiredOpen) {
                VStack(alignment: .leading, spacing: Spacing.s) {
                    ForEach(retired) { goal in
                        if case .retired(let reason) = goal.status {
                            Text("\(goal.name): \(reason)").font(Typeface.detail).foregroundStyle(Palette.inkSecondary)
                                .id(GoalRowID(goal: goal.id))
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, Spacing.s)
            } label: {
                Text("Retired (\(retired.count))").font(Typeface.body).foregroundStyle(Palette.inkSecondary)
            }
        }
    }

    // MARK: The list

    /// Goals reached whose celebration hasn't played yet.
    private var pendingCelebrations: Set<UUID> {
        Set(goalRecords.filter { $0.statusRaw == "achieved" && !$0.celebrated }.map(\.id))
    }

    /// Active goals in the order they need attention, then the goals reached
    /// since the last visit. Which achieved goals those are comes from
    /// `keptForVisit` alone; `celebrate` (whether the bar still has to play its
    /// once-only fill) is the only live read of `celebrated`.
    private func listEntries(goals: [Goal]) -> [GoalListEntry] {
        let active = GoalAttention.order(goals, progress: cache.goalProgress)
        let kept = goals.filter { goal in
            if case .achieved = goal.status { return keptForVisit.contains(goal.id) }
            return false
        }
        return (active + kept).map { goal in
            let record = goalRecords.first { $0.id == goal.id }
            return GoalListEntry(
                goal: goal, progress: cache.goalProgress[goal.id],
                celebrate: record.map { $0.statusRaw == "achieved" && !$0.celebrated } ?? false)
        }
    }

    // MARK: A goal's details

    private func details(of goal: Goal, goals: [Goal], names: [UUID: String], showsHeader: Bool = false) -> some View {
        GoalDetails(
            goal: goal,
            progress: cache.goalProgress[goal.id],
            goals: goals,
            accountNames: names,
            photo: goalRecords.first { $0.id == goal.id }?.rewardPhoto,
            today: cache.today,
            showsHeader: showsHeader,
            edit: { editing = goal },
            claim: { claim(goal) },
            addPhoto: { photoFor = goal.id }
        )
        .transition(.opacity)
    }

    private func toggle(_ id: UUID) {
        withAnimation(Motion.change) {
            if opened.contains(id) { opened.remove(id) } else { opened.insert(id) }
        }
    }

    /// Opens a goal chosen elsewhere, with whatever it's folded inside, and
    /// brings it into view once it's laid out.
    private func show(_ id: UUID) {
        guard let goal = goalRecords.first(where: { $0.id == id })?.goal else { return }
        switch goal.status {
        case .active: opened.insert(id)
        case .achieved:
            opened.insert(id)
            // Just reached, it's still in the list above.
            if !keptForVisit.contains(id) { reachedOpen = true }
        case .retired: retiredOpen = true
        }
        Task {
            try? await Task.sleep(for: .milliseconds(50))
            reveal(GoalRowID(goal: id))
        }
    }

    // MARK: Actions

    private func accept(_ draft: Goal) {
        error = nil
        do { try CompassStore(context: context).save(draft) } catch { self.error = error.localizedDescription }
    }

    private func attachPhoto(_ url: URL, to goalID: UUID) {
        error = nil
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        guard let image = NSImage(contentsOf: url), let data = RewardPhoto.jpeg(from: image),
            let record = goalRecords.first(where: { $0.id == goalID })
        else { error = "That file couldn't be read as a photo."; return }
        record.rewardPhoto = data
        SaveFailures.shared.attempt { try context.save() }
    }

    private func claim(_ goal: Goal) {
        var claimed = goal
        claimed.reward?.claimedOn = Day(.now, in: .current)
        // Claimed, it joins the other reached goals; open them, so it and Add
        // Photo don't vanish under the pointer.
        withAnimation(Motion.change) { reachedOpen = true }
        accept(claimed)
    }
}

private struct SuccessorDraft: View {
    let predecessor: Goal
    let accept: () -> Void
    let edit: () -> Void
    let dismiss: () -> Void
    @Environment(\.rowDensity) private var density

    var body: some View {
        let next = GoalLifecycle.successor(of: predecessor)
        let text = VStack(alignment: .leading, spacing: 2) {
            Text("You reached \(predecessor.name). Next: \(next.name)?")
                .font(Typeface.body).foregroundStyle(Palette.ink)
            Text("A suggestion only. Nothing is created until you add it.")
                .font(Typeface.detail).foregroundStyle(Palette.inkSecondary)
        }
        // One row that always fits, not two for `ViewThatFits` to choose from:
        // laying native buttons out twice cost a third of a second at launch.
        let buttons = HStack(spacing: Spacing.m) {
            Button("Dismiss", action: dismiss).linkButton()
            Button("Edit", action: edit)
            Button("Add", action: accept).buttonStyle(.borderedProminent).accessibilityLabel("Add \(next.name)")
        }
        Group {
            if density == .regular {
                HStack(alignment: .firstTextBaseline, spacing: Spacing.m) {
                    text
                    Spacer()
                    buttons
                }
            } else {
                VStack(alignment: .leading, spacing: Spacing.s) {
                    text
                    buttons
                }
            }
        }
        // Inside the Goals card, so a quiet tint rather than a card of its own.
        .padding(Spacing.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.hover, in: .rect(cornerRadius: Radius.control))
    }
}

struct RetireSheet: View {
    let goal: Goal
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var reason = ""

    var body: some View {
        Form {
            Text("Retiring keeps \(goal.name) in your history, greyed out, with the reason you give.")
                .font(Typeface.detail).foregroundStyle(Palette.inkSecondary)
            TextField("Reason", text: $reason)
        }
        .formStyle(.grouped)
        .frame(width: 380)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Retire Goal") {
                    // A failure keeps the sheet, and the reason typed, open.
                    let saved = SaveFailures.shared.attempt {
                        try CompassStore(context: context).save(GoalLifecycle.retire(goal, reason: reason))
                    }
                    if saved { dismiss() }
                }
                .disabled(reason.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }
}

enum RewardPhoto {
    /// A JPEG no larger than 1024 px on its longest side.
    static func jpeg(from image: NSImage, longestSide: CGFloat = 1024) -> Data? {
        guard let source = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let scale = min(1, longestSide / CGFloat(max(source.width, source.height)))
        let width = Int(CGFloat(source.width) * scale), height = Int(CGFloat(source.height) * scale)
        guard
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.interpolationQuality = .high
        context.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let scaled = context.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: scaled).representation(using: .jpeg, properties: [.compressionFactor: 0.8])
    }
}
