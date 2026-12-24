import CoreSpotlight
import Foundation
import MeekerCore
import UniformTypeIdentifiers

private actor SpotlightIndexWorker {
    private var indexedRecords: [SpotlightIndexRecord] = []
    private var sessionCache: [String: SpotlightSessionCacheEntry] = [:]
    private var hasSyncedBaseline = false
    private var minAllowedGeneration: UInt64 = 0

    func apply(sessions: [MeekerSession], actionItems: [ActionItem], generation: UInt64) async {
        guard !Task.isCancelled, generation >= minAllowedGeneration else { return }
        let built = SpotlightIndexBuilder.buildRecordsIncremental(
            sessions: sessions,
            actionItems: actionItems,
            enabled: true,
            sessionCache: sessionCache
        )
        let current = built.records
        guard !Task.isCancelled, generation >= minAllowedGeneration else { return }

        let index = CSSearchableIndex.default()
        if !hasSyncedBaseline {
            let domains = [
                SpotlightIndexRecord.Domain.session.rawValue,
                SpotlightIndexRecord.Domain.project.rawValue,
                SpotlightIndexRecord.Domain.action.rawValue
            ]
            try? await index.deleteSearchableItems(withDomainIdentifiers: domains)
            guard !Task.isCancelled, generation >= minAllowedGeneration else { return }
            if !current.isEmpty {
                try? await index.indexSearchableItems(current.map(Self.searchableItem(for:)))
            }
            guard generation >= minAllowedGeneration else { return }
            indexedRecords = current
            sessionCache = built.updatedSessionCache
            hasSyncedBaseline = true
            return
        }

        let diff = SpotlightIndexDiff.compute(previous: indexedRecords, current: current)
        guard !diff.isEmpty else {
            if generation >= minAllowedGeneration {
                sessionCache = built.updatedSessionCache
            }
            return
        }
        if !diff.removedIDs.isEmpty {
            try? await index.deleteSearchableItems(withIdentifiers: diff.removedIDs)
        }
        guard !Task.isCancelled, generation >= minAllowedGeneration else { return }
        if !diff.upserted.isEmpty {
            try? await index.indexSearchableItems(diff.upserted.map(Self.searchableItem(for:)))
        }
        guard generation >= minAllowedGeneration else { return }
        indexedRecords = current
        sessionCache = built.updatedSessionCache
    }

    func remove(uniqueIdentifier: String) async {
        indexedRecords.removeAll { $0.id == uniqueIdentifier }
        if let rawSessionId = SpotlightIndexRecord.rawSessionId(fromUniqueIdentifier: uniqueIdentifier) {
            sessionCache.removeValue(forKey: rawSessionId)
        }
        try? await CSSearchableIndex.default().deleteSearchableItems(withIdentifiers: [uniqueIdentifier])
    }

    func purgeAll(upToGeneration generation: UInt64) async {
        if generation > minAllowedGeneration {
            minAllowedGeneration = generation
        }
        indexedRecords = []
        sessionCache = [:]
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
    private var workerChain: Task<Void, Never>?
    private var generation: UInt64 = 0
    private var purgeGate = SpotlightPurgeGate()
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
            if newValue {
                purgeGate.noteEnabled()
            } else {
                purgeAll()
            }
        }
    }

    func scheduleSync(sessions: [MeekerSession], actionItems: [ActionItem]) {
        guard CSSearchableIndex.isIndexingAvailable() else { return }
        guard isEnabled else {
            if purgeGate.shouldPurgeOnDisabledSync() {
                purgeAll()
            }
            return
        }
        purgeGate.noteEnabled()

        let worker = self.worker
        let syncGeneration = self.generation
        let previousChain = self.workerChain
        syncTask?.cancel()
        let nextTask = Task.detached(priority: .utility) {
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            await previousChain?.value
            guard !Task.isCancelled else { return }
            await worker.apply(sessions: sessions, actionItems: actionItems, generation: syncGeneration)
        }
        syncTask = nextTask
        workerChain = nextTask
    }

    func removeItem(domain: SpotlightIndexRecord.Domain, rawId: String) {
        guard CSSearchableIndex.isIndexingAvailable() else { return }
        let uniqueId = SpotlightIndexRecord.uniqueIdentifier(for: domain, rawId: rawId)
        let worker = self.worker
        let previousChain = self.workerChain
        workerChain = Task.detached(priority: .utility) {
            await previousChain?.value
            await worker.remove(uniqueIdentifier: uniqueId)
        }
    }

    func purgeAll() {
        purgeGate.notePurged()
        generation &+= 1
        let purgeGeneration = generation
        syncTask?.cancel()
        syncTask = nil
        guard CSSearchableIndex.isIndexingAvailable() else { return }
        let worker = self.worker
        let previousChain = self.workerChain
        workerChain = Task.detached(priority: .utility) {
            await previousChain?.value
            await worker.purgeAll(upToGeneration: purgeGeneration)
        }
    }
}
