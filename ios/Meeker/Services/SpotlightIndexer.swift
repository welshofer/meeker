import CoreSpotlight
import Foundation
import MeekerCore
import UniformTypeIdentifiers

private actor SpotlightIndexWorker {
    private var indexedRecords: [SpotlightIndexRecord] = []
    private var hasSyncedBaseline = false

    func apply(sessions: [MeekerSession], actionItems: [ActionItem]) async {
        guard !Task.isCancelled else { return }
        let current = SpotlightIndexBuilder.buildRecords(
            sessions: sessions,
            actionItems: actionItems,
            enabled: true
        )
        guard !Task.isCancelled else { return }

        let index = CSSearchableIndex.default()
        if !hasSyncedBaseline {
            let domains = [
                SpotlightIndexRecord.Domain.session.rawValue,
                SpotlightIndexRecord.Domain.project.rawValue,
                SpotlightIndexRecord.Domain.action.rawValue
            ]
            try? await index.deleteSearchableItems(withDomainIdentifiers: domains)
            guard !Task.isCancelled else { return }
            if !current.isEmpty {
                try? await index.indexSearchableItems(current.map(Self.searchableItem(for:)))
            }
            indexedRecords = current
            hasSyncedBaseline = true
            return
        }

        let diff = SpotlightIndexDiff.compute(previous: indexedRecords, current: current)
        guard !diff.isEmpty else { return }
        if !diff.removedIDs.isEmpty {
            try? await index.deleteSearchableItems(withIdentifiers: diff.removedIDs)
        }
        guard !Task.isCancelled else { return }
        if !diff.upserted.isEmpty {
            try? await index.indexSearchableItems(diff.upserted.map(Self.searchableItem(for:)))
        }
        indexedRecords = current
    }

    func remove(uniqueIdentifier: String) async {
        indexedRecords.removeAll { $0.id == uniqueIdentifier }
        try? await CSSearchableIndex.default().deleteSearchableItems(withIdentifiers: [uniqueIdentifier])
    }

    func purgeAll() async {
        indexedRecords = []
        hasSyncedBaseline = false
        try? await CSSearchableIndex.default().deleteAllSearchableItems()
    }

    private static func searchableItem(for record: SpotlightIndexRecord) -> CSSearchableItem {
        let attrs = CSSearchableItemAttributeSet(contentType: .text)
        attrs.title = record.title
        attrs.contentDescription = record.snippet
        attrs.keywords = record.keywords
        attrs.contentModificationDate = record.contentModificationDate
        return CSSearchableItem(
            uniqueIdentifier: record.id,
            domainIdentifier: record.domain.rawValue,
            attributeSet: attrs
        )
    }
}

/// Indexes Meeker conversations, Projects, and open Action Items into Apple's system-wide
/// CoreSpotlight (`CSSearchableIndex`) on iPhone, iPad, and Mac with privacy controls.
@MainActor
final class SpotlightIndexer {
    static let shared = SpotlightIndexer()
    static let preferenceKey = "meeker.apple.spotlightIndexingEnabled"

    private var syncTask: Task<Void, Never>?
    private let worker = SpotlightIndexWorker()

    var isEnabled: Bool {
        get {
            if UserDefaults.standard.object(forKey: Self.preferenceKey) == nil {
                return true
            }
            return UserDefaults.standard.bool(forKey: Self.preferenceKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.preferenceKey)
            if !newValue {
                purgeAll()
            }
        }
    }

    func scheduleSync(sessions: [MeekerSession], actionItems: [ActionItem]) {
        guard CSSearchableIndex.isIndexingAvailable() else { return }
        guard isEnabled else {
            purgeAll()
            return
        }

        let worker = self.worker
        syncTask?.cancel()
        syncTask = Task.detached(priority: .utility) {
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            await worker.apply(sessions: sessions, actionItems: actionItems)
        }
    }

    func removeItem(domain: SpotlightIndexRecord.Domain, rawId: String) {
        guard CSSearchableIndex.isIndexingAvailable() else { return }
        let uniqueId = SpotlightIndexRecord.uniqueIdentifier(for: domain, rawId: rawId)
        let worker = self.worker
        Task.detached(priority: .utility) {
            await worker.remove(uniqueIdentifier: uniqueId)
        }
    }

    func purgeAll() {
        syncTask?.cancel()
        syncTask = nil
        guard CSSearchableIndex.isIndexingAvailable() else { return }
        let worker = self.worker
        Task.detached(priority: .utility) {
            await worker.purgeAll()
        }
    }
}
