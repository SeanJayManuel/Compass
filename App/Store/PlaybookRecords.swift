import Core
import Foundation
import SwiftData

// The Playbook was removed on Dec 29, 2026. Its records stay in the store and
// the backups so what was saved isn't dropped by a migration. To delete them
// for good, take both out of `CompassStore.models` and name them in `retired`.

/// A Playbook entry, stored as JSON beside its id like habits.
@Model
final class PlaybookEntryRecord {
    @Attribute(.unique) var id: UUID
    var entryData: Data
    var createdAt: Date

    init(_ entry: PlaybookEntry) {
        id = entry.id
        entryData = (try? JSONEncoder().encode(entry)) ?? Data()
        createdAt = .now
    }

    var entry: PlaybookEntry? { try? JSONDecoder().decode(PlaybookEntry.self, from: entryData) }
}

/// The sizes kept beside them. One row.
@Model
final class PlaybookSizesRecord {
    var sizesData: Data

    init(_ sizes: PlaybookSizes) {
        sizesData = (try? JSONEncoder().encode(sizes)) ?? Data()
    }

    var sizes: PlaybookSizes? { try? JSONDecoder().decode(PlaybookSizes.self, from: sizesData) }
}
