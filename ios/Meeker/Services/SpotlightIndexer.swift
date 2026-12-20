import CoreSpotlight
import Foundation
import MeekerCore
import UniformTypeIdentifiers

/// Indexes Meeker conversations, Projects, and open Action Items into Apple's system-wide
/// CoreSpotlight (`CSSearchableIndex`) on iPhone, iPad, and Mac with privacy controls.
@MainActor
final class SpotlightIndexer {
    static let shared = SpotlightIndexer()
    static let preferenceKey = "meeker.apple.spotlightIndexingEnabled"

    private var syncTask: Task<Void, Never>?
    private var lastIndexedFingerprint: Int = 0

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

        let records = SpotlightIndexBuilder.buildRecords(
            sessions: sessions,
            actionItems: actionItems,
            enabled: true
        )
        var hasher = Hasher()
        for rec in records {
            hasher.combine(rec.id)
            hasher.combine(rec.title)
            hasher.combine(rec.snippet)
        }
        let fingerprint = hasher.finalize()
        guard fingerprint != lastIndexedFingerprint else { return }
        lastIndexedFingerprint = fingerprint

        syncTask?.cancel()
        syncTask = Task.detached(priority: .utility) {
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            let searchableItems = records.map { record -> CSSearchableItem in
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
            let index = CSSearchableIndex.default()
            let domains = [
                SpotlightIndexRecord.Domain.session.rawValue,
                SpotlightIndexRecord.Domain.project.rawValue,
                SpotlightIndexRecord.Domain.action.rawValue
            ]
            try? await index.deleteSearchableItems(withDomainIdentifiers: domains)
            guard !Task.isCancelled, !searchableItems.isEmpty else { return }
            try? await index.indexSearchableItems(searchableItems)
        }
    }

    func removeItem(domain: SpotlightIndexRecord.Domain, rawId: String) {
        guard CSSearchableIndex.isIndexingAvailable() else { return }
        let uniqueId = SpotlightIndexRecord.uniqueIdentifier(for: domain, rawId: rawId)
        lastIndexedFingerprint = 0
        Task.detached(priority: .utility) {
            try? await CSSearchableIndex.default().deleteSearchableItems(withIdentifiers: [uniqueId])
        }
    }

    func purgeAll() {
        syncTask?.cancel()
        syncTask = nil
        lastIndexedFingerprint = 0
        guard CSSearchableIndex.isIndexingAvailable() else { return }
        Task.detached(priority: .utility) {
            try? await CSSearchableIndex.default().deleteAllSearchableItems()
        }
    }
}
