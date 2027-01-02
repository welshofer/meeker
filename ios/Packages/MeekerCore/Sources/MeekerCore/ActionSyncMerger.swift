import Foundation

public enum TaskSortOrder: String, CaseIterable, Hashable, Sendable, Identifiable {
    case smart = "Smart"
    case dueDate = "Due Date"
    case newest = "Newest"

    public var id: String { rawValue }

    public var iconName: String {
        switch self {
        case .smart: return "sparkles"
        case .dueDate: return "calendar"
        case .newest: return "clock"
        }
    }
}

public struct TagCount: Hashable, Sendable, Identifiable {
    public var id: String { tag }
    public let tag: String
    public let count: Int

    public init(tag: String, count: Int) {
        self.tag = tag
        self.count = count
    }
}

public struct SyncedSessionReconciliation: Sendable, Equatable {
    public let merged: [ActionItem]
    public let mutationsToPush: [ActionItem]
    public let appleItemsToRemove: [ActionItem]
    public let appleItemsToUpdate: [ActionItem]

    public init(
        merged: [ActionItem],
        mutationsToPush: [ActionItem],
        appleItemsToRemove: [ActionItem],
        appleItemsToUpdate: [ActionItem]
    ) {
        self.merged = merged
        self.mutationsToPush = mutationsToPush
        self.appleItemsToRemove = appleItemsToRemove
        self.appleItemsToUpdate = appleItemsToUpdate
    }
}

public struct DivergentActionPush: Sendable, Equatable {
    public let itemId: String
    public let kind: CloudMutationKind

    public init(itemId: String, kind: CloudMutationKind) {
        self.itemId = itemId
        self.kind = kind
    }
}

public struct InteractiveIntentReconciliation: Sendable, Equatable {
    public let actionItems: [ActionItem]
    public let pendingMutations: [PendingCloudMutation]
    public let didRemoveMutation: Bool
    public let didUpdateItem: Bool
    public let shouldBumpLastLocalMutation: Bool

    public var didChangeState: Bool {
        didRemoveMutation || didUpdateItem
    }

    public init(
        actionItems: [ActionItem],
        pendingMutations: [PendingCloudMutation],
        didRemoveMutation: Bool,
        didUpdateItem: Bool,
        shouldBumpLastLocalMutation: Bool
    ) {
        self.actionItems = actionItems
        self.pendingMutations = pendingMutations
        self.didRemoveMutation = didRemoveMutation
        self.didUpdateItem = didUpdateItem
        self.shouldBumpLastLocalMutation = shouldBumpLastLocalMutation
    }
}

/// Deterministic bidirectional reconciliation between local App Group state and Cloud Run / Firestore.
public enum ActionSyncMerger {
    /// Merges remote Firestore action items with local items while preserving local-only EventKit links,
    /// pinned flags, unsynced offline creations, and queued offline mutations (dismissals, undos, edits).
    ///
    /// When `authoritativeRemote` is `true`, Firestore (`remote`) is treated as the single authoritative
    /// source of truth: any local item absent from `remote` is pruned unless it has a pending `.create`
    /// mutation or belongs to an in-flight `protectedSessionIds` capture session. This eliminates ghost
    /// tasks from prior anonymous UIDs, starter demo seeds, or hard-deleted cloud items.
    public static func mergeActions(
        local: [ActionItem],
        remote: [ActionItem],
        pendingMutations: [PendingCloudMutation] = [],
        authoritativeRemote: Bool = false,
        protectedSessionIds: Set<String> = []
    ) -> [ActionItem] {
        var pendingCreateIds = Set<String>()
        var pendingApproveIds = Set<String>()
        var pendingCompleteIds = Set<String>()
        var pendingUncompleteIds = Set<String>()
        var pendingDismissIds = Set<String>()
        var pendingUndoIds = Set<String>()
        var pendingUpdateIds = Set<String>()
        for mutation in pendingMutations {
            switch mutation.kind {
            case .create:
                pendingCreateIds.insert(mutation.itemId)
            case .approve:
                pendingApproveIds.insert(mutation.itemId)
            case .complete:
                pendingCompleteIds.insert(mutation.itemId)
            case .uncomplete:
                pendingUncompleteIds.insert(mutation.itemId)
            case .dismiss:
                pendingDismissIds.insert(mutation.itemId)
            case .undo:
                pendingUndoIds.insert(mutation.itemId)
            case .update:
                pendingUpdateIds.insert(mutation.itemId)
            }
        }

        // Index local dismissed tombstones by sessionId BEFORE pruning so legacy split-brain server
        // duplicates (different UUIDs for an already-deleted item in the same session) never resurrect!
        let localDismissedBySession: [String: [ActionItem]] = Dictionary(
            grouping: local.filter { $0.status == .dismissed },
            by: \.sessionId
        )

        let remoteIds = Set(remote.map(\.id))
        var byId: [String: ActionItem] = [:]
        for item in local {
            if authoritativeRemote {
                let keepLocalOnly = remoteIds.contains(item.id)
                    || pendingCreateIds.contains(item.id)
                    || protectedSessionIds.contains(item.sessionId)
                guard keepLocalOnly else { continue }
            }
            byId[item.id] = item
        }

        for remoteItem in remote {
            guard let existing = byId[remoteItem.id] else {
                if pendingDismissIds.contains(remoteItem.id) {
                    var tomb = remoteItem
                    tomb.status = .dismissed
                    tomb.externalId = nil
                    tomb.appleEventId = nil
                    tomb.condensedAnswer = nil
                    tomb.detailedAnswer = nil
                    tomb.sources = nil
                    tomb.clearResearchArtifacts()
                    byId[remoteItem.id] = tomb
                } else if pendingUndoIds.contains(remoteItem.id) {
                    var tomb = remoteItem
                    tomb.status = .undone
                    tomb.externalId = nil
                    tomb.appleEventId = nil
                    byId[remoteItem.id] = tomb
                } else if remoteItem.status != .dismissed,
                          !(remoteItem.kind == .searchQuery && (
                              remoteItem.id.hasPrefix("act_proj_")
                              || remoteItem.id.hasPrefix("act_manual_")
                              || remoteItem.id.hasPrefix("act_live_")
                          )),
                          let sessionTombstones = localDismissedBySession[remoteItem.sessionId],
                          sessionTombstones.contains(where: { PlanMerger.isSameItem($0, remoteItem) }) {
                    // Semantic tombstone match within the same session: adopt the server ID as dismissed
                    // so the caller can push PATCH status=dismissed and kill the server duplicate permanently.
                    var tomb = remoteItem
                    tomb.status = .dismissed
                    tomb.externalId = nil
                    tomb.appleEventId = nil
                    tomb.condensedAnswer = nil
                    tomb.detailedAnswer = nil
                    tomb.sources = nil
                    tomb.clearResearchArtifacts()
                    byId[remoteItem.id] = tomb
                } else {
                    byId[remoteItem.id] = remoteItem
                }
                continue
            }

            // Monotonic terminal tombstone: once deleted/dismissed on either side, NEVER resurrect
            // regardless of clock skew, millisecond truncation, or in-flight server completions.
            if existing.status == .dismissed || pendingDismissIds.contains(remoteItem.id) {
                var preserved = existing
                preserved.status = .dismissed
                preserved.externalId = nil
                preserved.appleEventId = nil
                preserved.condensedAnswer = nil
                preserved.detailedAnswer = nil
                preserved.sources = nil
                preserved.clearResearchArtifacts()
                byId[remoteItem.id] = preserved
                continue
            }
            if remoteItem.status == .dismissed {
                var tomb = remoteItem
                tomb.status = .dismissed
                tomb.externalId = nil
                tomb.appleEventId = nil
                tomb.condensedAnswer = nil
                tomb.detailedAnswer = nil
                tomb.sources = nil
                tomb.clearResearchArtifacts()
                byId[remoteItem.id] = tomb
                continue
            }
            if pendingUndoIds.contains(remoteItem.id) {
                var preserved = existing
                preserved.status = .undone
                preserved.externalId = nil
                byId[remoteItem.id] = preserved
                continue
            }
            if pendingCompleteIds.contains(remoteItem.id) || pendingUncompleteIds.contains(remoteItem.id) || pendingApproveIds.contains(remoteItem.id) {
                var preserved = existing
                if preserved.externalId == nil { preserved.externalId = remoteItem.externalId }
                if preserved.condensedAnswer == nil { preserved.condensedAnswer = remoteItem.condensedAnswer }
                if preserved.detailedAnswer == nil { preserved.detailedAnswer = remoteItem.detailedAnswer }
                if preserved.sources == nil { preserved.sources = remoteItem.sources }
                preserveMissingArtifacts(into: &preserved, from: remoteItem)
                byId[remoteItem.id] = preserved
                continue
            }

            let remoteIsNewer = isNewer(remoteItem.updatedAt, than: existing.updatedAt)

            // Preserve locally edited fields while an .update mutation is still queued.
            if pendingUpdateIds.contains(remoteItem.id) {
                var merged = remoteIsNewer ? remoteItem : existing
                merged.title = existing.title
                merged.notes = existing.notes
                merged.start = existing.start
                merged.end = existing.end
                merged.allDay = existing.allDay
                merged.timeZone = existing.timeZone
                merged.dueDate = existing.dueDate
                merged.priority = existing.priority
                merged.tags = existing.tags
                merged.pinned = existing.pinned
                merged.recurrence = existing.recurrence
                merged.suggestedReminderListId = existing.suggestedReminderListId
                merged.requestedArtifact = existing.requestedArtifact
                merged.conflictWarning = existing.conflictWarning
                if merged.appleEventId == nil { merged.appleEventId = existing.appleEventId }
                if merged.externalId == nil { merged.externalId = remoteItem.externalId }
                if merged.condensedAnswer == nil { merged.condensedAnswer = remoteItem.condensedAnswer }
                if merged.detailedAnswer == nil { merged.detailedAnswer = remoteItem.detailedAnswer }
                if merged.sources == nil { merged.sources = remoteItem.sources }
                if merged.whitePaperId == nil { merged.whitePaperId = remoteItem.whitePaperId }
                if merged.whitePaperStatus == nil { merged.whitePaperStatus = remoteItem.whitePaperStatus }
                if merged.whitePaperStage == nil { merged.whitePaperStage = remoteItem.whitePaperStage }
                if merged.whitePaperProgress == nil { merged.whitePaperProgress = remoteItem.whitePaperProgress }
                if merged.whitePaperFigureCount == nil { merged.whitePaperFigureCount = remoteItem.whitePaperFigureCount }
                if merged.whitePaperWordCount == nil { merged.whitePaperWordCount = remoteItem.whitePaperWordCount }
                preserveMissingArtifacts(into: &merged, from: remoteItem)
                preserveMissingArtifacts(into: &merged, from: existing)
                byId[remoteItem.id] = merged
                continue
            }

            if remoteIsNewer {
                var merged = remoteItem
                if merged.status != .dismissed && merged.status != .undone {
                    if merged.appleEventId == nil { merged.appleEventId = existing.appleEventId }
                    preserveMissingArtifacts(into: &merged, from: existing)
                }
                if merged.pinned == nil { merged.pinned = existing.pinned }
                byId[remoteItem.id] = merged
            } else {
                var merged = existing
                if existing.status != .dismissed && existing.status != .undone {
                    if merged.externalId == nil { merged.externalId = remoteItem.externalId }
                    if merged.condensedAnswer == nil { merged.condensedAnswer = remoteItem.condensedAnswer }
                    if merged.detailedAnswer == nil { merged.detailedAnswer = remoteItem.detailedAnswer }
                    if merged.sources == nil { merged.sources = remoteItem.sources }
                    if merged.whitePaperId == nil { merged.whitePaperId = remoteItem.whitePaperId }
                    if merged.whitePaperStatus == nil { merged.whitePaperStatus = remoteItem.whitePaperStatus }
                    if merged.whitePaperStage == nil { merged.whitePaperStage = remoteItem.whitePaperStage }
                    if merged.whitePaperProgress == nil { merged.whitePaperProgress = remoteItem.whitePaperProgress }
                    if merged.whitePaperFigureCount == nil { merged.whitePaperFigureCount = remoteItem.whitePaperFigureCount }
                    if merged.whitePaperWordCount == nil { merged.whitePaperWordCount = remoteItem.whitePaperWordCount }
                    preserveMissingArtifacts(into: &merged, from: remoteItem)
                }
                byId[remoteItem.id] = merged
            }
        }

        return byId.values
            .map { (item: $0, updated: DateFormatting.parseISO($0.updatedAt)) }
            .sorted { lhs, rhs in
                if lhs.item.updatedAt != rhs.item.updatedAt {
                    if let l = lhs.updated, let r = rhs.updated {
                        if l != r { return l > r }
                    } else {
                        return lhs.item.updatedAt > rhs.item.updatedAt
                    }
                }
                return lhs.item.id < rhs.item.id
            }
            .map(\.item)
    }

    /// Reconciles an in-flight interactive AppIntent server response against current local `actionItems`
    /// and `pendingMutations`, fencing out superseded mutations, terminal tombstones, mismatched
    /// item/user responses, and concurrent local edits/completions.
    ///
    /// - When `expectedMutationId` is provided (e.g., `ToggleTaskCompletionIntent` or
    ///   `ToggleAppleReminderCompletionIntent`), the response is skipped if that mutation ID is no longer
    ///   queued (superseded by a reopen, dismiss, undo, or already drained).
    /// - When `expectedMutationId` is `nil` (e.g., `ApproveActionIntent`), the response is reconciled
    ///   without removing a queued mutation, never reverts a locally `.completed` item back to
    ///   `.created`/`.scheduled`/`.pending`, and only signals an update when the local item changes.
    public static func reconcileIntentServerResponse(
        serverItem: ActionItem?,
        into actionItems: [ActionItem],
        pendingMutations: [PendingCloudMutation],
        expectedItemId: String,
        activeUserId: String,
        expectedMutationId: String? = nil
    ) -> InteractiveIntentReconciliation {
        var nextPendingMutations = pendingMutations
        var didRemoveMutation = false

        if let expectedMutationId {
            guard !expectedMutationId.isEmpty,
                  nextPendingMutations.contains(where: {
                      $0.id == expectedMutationId && $0.itemId == expectedItemId
                  }) else {
                return InteractiveIntentReconciliation(
                    actionItems: actionItems,
                    pendingMutations: pendingMutations,
                    didRemoveMutation: false,
                    didUpdateItem: false,
                    shouldBumpLastLocalMutation: false
                )
            }
            nextPendingMutations.removeAll { $0.id == expectedMutationId }
            didRemoveMutation = true
        }

        guard let serverItem else {
            return InteractiveIntentReconciliation(
                actionItems: actionItems,
                pendingMutations: nextPendingMutations,
                didRemoveMutation: didRemoveMutation,
                didUpdateItem: false,
                shouldBumpLastLocalMutation: didRemoveMutation
            )
        }

        guard !expectedItemId.isEmpty,
              !activeUserId.isEmpty,
              serverItem.id == expectedItemId,
              serverItem.userId == activeUserId else {
            return InteractiveIntentReconciliation(
                actionItems: actionItems,
                pendingMutations: nextPendingMutations,
                didRemoveMutation: didRemoveMutation,
                didUpdateItem: false,
                shouldBumpLastLocalMutation: false
            )
        }

        guard let idx = actionItems.firstIndex(where: { $0.id == expectedItemId }) else {
            return InteractiveIntentReconciliation(
                actionItems: actionItems,
                pendingMutations: nextPendingMutations,
                didRemoveMutation: didRemoveMutation,
                didUpdateItem: false,
                shouldBumpLastLocalMutation: false
            )
        }

        let existing = actionItems[idx]
        let hasTerminalLocalState =
            existing.status == .dismissed
            || existing.status == .undone
            || nextPendingMutations.contains(where: {
                $0.itemId == expectedItemId && ($0.kind == .dismiss || $0.kind == .undo)
            })
        if hasTerminalLocalState {
            return InteractiveIntentReconciliation(
                actionItems: actionItems,
                pendingMutations: nextPendingMutations,
                didRemoveMutation: didRemoveMutation,
                didUpdateItem: false,
                shouldBumpLastLocalMutation: false
            )
        }

        var effectivePendingMutations = nextPendingMutations
        if expectedMutationId == nil,
           existing.status == .completed,
           serverItem.status != .completed,
           serverItem.status != .dismissed,
           serverItem.status != .undone,
           !effectivePendingMutations.contains(where: { $0.itemId == expectedItemId && $0.kind == .complete }) {
            effectivePendingMutations.append(PendingCloudMutation(itemId: expectedItemId, kind: .complete))
        }

        let merged = mergeActions(
            local: [existing],
            remote: [serverItem],
            pendingMutations: effectivePendingMutations
        ).first ?? existing

        let didUpdateItem = merged != existing
        var nextActionItems = actionItems
        if didUpdateItem {
            nextActionItems[idx] = merged
        }

        return InteractiveIntentReconciliation(
            actionItems: nextActionItems,
            pendingMutations: nextPendingMutations,
            didRemoveMutation: didRemoveMutation,
            didUpdateItem: didUpdateItem,
            shouldBumpLastLocalMutation: didRemoveMutation || didUpdateItem
        )
    }

    /// Identifies items whose reconciled local state holds a newer terminal transition (`.dismissed`,
    /// `.completed`, `.undone`) that Firestore has not received yet, so the caller can push them
    /// immediately and eliminate silent client/backend divergence.
    public static func computeDivergentMutationsToPush(
        merged: [ActionItem],
        remote: [ActionItem]
    ) -> [DivergentActionPush] {
        let mergedById = Dictionary(merged.map { ($0.id, $0) }, uniquingKeysWith: { first, second in
            isNewer(second.updatedAt, than: first.updatedAt) ? second : first
        })
        var pushes: [DivergentActionPush] = []
        for remoteItem in remote {
            guard let localItem = mergedById[remoteItem.id], localItem.status != remoteItem.status else { continue }
            if localItem.status == .dismissed && remoteItem.status != .dismissed {
                pushes.append(DivergentActionPush(itemId: remoteItem.id, kind: .dismiss))
            } else if localItem.status == .undone && remoteItem.status != .undone && remoteItem.status != .dismissed {
                pushes.append(DivergentActionPush(itemId: remoteItem.id, kind: .undo))
            } else if localItem.status == .completed && remoteItem.status != .completed && remoteItem.status != .dismissed && localItem.kind == .task {
                pushes.append(DivergentActionPush(itemId: remoteItem.id, kind: .complete))
            }
        }
        return pushes
    }

    /// Reconciles the authoritative `synced` frame from Cloud Run against local items for the same session.
    /// Eliminates split-brain local/server UUIDs, propagates local dismissals/edits to the real Firestore ID,
    /// drops server-pruned pending items, and flags EventKit items that need removal or in-place updates.
    public static func reconcileSyncedSessionItems(
        serverItems: [ActionItem],
        localSessionItems: [ActionItem]
    ) -> SyncedSessionReconciliation {
        var claimedLocalIndices = Set<Int>()
        var serverToLocalIndex: [Int: Int] = [:]

        // Pass 1: exact ID matches first so existing Firestore IDs pair deterministically.
        for (sIdx, serverItem) in serverItems.enumerated() {
            if let lIdx = localSessionItems.indices.first(where: { !claimedLocalIndices.contains($0) && localSessionItems[$0].id == serverItem.id }) {
                serverToLocalIndex[sIdx] = lIdx
                claimedLocalIndices.insert(lIdx)
            }
        }

        // Pass 2: semantic identity matching via PlanMerger.isSameItem for provisional plan-frame items.
        // Never collapse distinct research projects with identical prompt text onto an existing/settled/manual project.
        for (sIdx, serverItem) in serverItems.enumerated() where serverToLocalIndex[sIdx] == nil {
            if serverItem.kind == .searchQuery && isDurableResearchProjectIdentity(serverItem) {
                continue
            }
            let candidates = localSessionItems.indices.filter { idx in
                guard !claimedLocalIndices.contains(idx) else { return false }
                let local = localSessionItems[idx]
                if serverItem.kind == .searchQuery || local.kind == .searchQuery {
                    let isProvisionalLocalStatus =
                        local.status == .pending
                        || local.status == .dismissed
                        || local.status == .undone
                    if isDurableResearchProjectIdentity(local) || !isProvisionalLocalStatus {
                        return false
                    }
                }
                return PlanMerger.isSameItem(local, serverItem)
            }
            if let chosen = candidates.first(where: { localSessionItems[$0].status.isSettled }) ?? candidates.first {
                serverToLocalIndex[sIdx] = chosen
                claimedLocalIndices.insert(chosen)
            }
        }

        var mergedItems: [ActionItem] = []
        var mutationsToPush: [ActionItem] = []
        var appleItemsToRemove: [ActionItem] = []
        var appleItemsToUpdate: [ActionItem] = []

        for (sIdx, serverItem) in serverItems.enumerated() {
            var merged = serverItem
            if let lIdx = serverToLocalIndex[sIdx] {
                let local = localSessionItems[lIdx]
                if merged.appleEventId == nil { merged.appleEventId = local.appleEventId }
                if merged.pinned == nil { merged.pinned = local.pinned }
                if merged.priority == nil { merged.priority = local.priority }
                if merged.tags == nil { merged.tags = local.tags }
                if merged.recurrence == nil { merged.recurrence = local.recurrence }
                if merged.status != .dismissed
                    && merged.status != .undone
                    && local.status != .dismissed
                    && local.status != .undone {
                    preserveMissingArtifacts(into: &merged, from: local)
                }

                let localDiffers =
                    local.title != serverItem.title ||
                    local.notes != serverItem.notes ||
                    local.start != serverItem.start ||
                    local.end != serverItem.end ||
                    local.dueDate != serverItem.dueDate ||
                    local.allDay != serverItem.allDay ||
                    local.timeZone != serverItem.timeZone ||
                    local.priority != serverItem.priority ||
                    local.tags != serverItem.tags ||
                    local.pinned != serverItem.pinned ||
                    local.recurrence != serverItem.recurrence ||
                    local.conflictWarning != serverItem.conflictWarning

                let localDismissedOverridesServer =
                    local.status == .dismissed && serverItem.status != .dismissed
                let localUndoneOverridesServer =
                    local.status == .undone && serverItem.status != .dismissed && serverItem.status != .undone

                if localDismissedOverridesServer || localUndoneOverridesServer {
                    merged.status = local.status
                    merged.externalId = nil
                    if local.appleEventId != nil {
                        appleItemsToRemove.append(local)
                    }
                    merged.appleEventId = nil
                    if merged.status == .dismissed {
                        clearDismissedState(on: &merged)
                    }
                    if isNewer(local.updatedAt, than: serverItem.updatedAt) {
                        merged.updatedAt = local.updatedAt
                    }
                    mutationsToPush.append(merged)
                } else if serverItem.status == .dismissed || serverItem.status == .undone {
                    if local.appleEventId != nil {
                        appleItemsToRemove.append(local)
                    }
                    merged.appleEventId = nil
                    merged.externalId = nil
                    if merged.status == .dismissed {
                        clearDismissedState(on: &merged)
                    }
                } else if local.status == .completed && serverItem.status != .completed {
                    merged.status = .completed
                    if isNewer(local.updatedAt, than: serverItem.updatedAt) {
                        merged.updatedAt = local.updatedAt
                        if localDiffers {
                            applyLocalEditableFields(from: local, into: &merged)
                        }
                    }
                    mutationsToPush.append(merged)
                } else if isNewer(local.updatedAt, than: serverItem.updatedAt) && localDiffers {
                    applyLocalEditableFields(from: local, into: &merged)
                    merged.updatedAt = local.updatedAt
                    mutationsToPush.append(merged)
                } else {
                    let serverRefined =
                        merged.title != local.title ||
                        merged.notes != local.notes ||
                        merged.start != local.start ||
                        merged.end != local.end ||
                        merged.dueDate != local.dueDate ||
                        merged.allDay != local.allDay ||
                        merged.timeZone != local.timeZone ||
                        merged.recurrence != local.recurrence
                    if serverRefined,
                       merged.appleEventId != nil,
                       (merged.status == .scheduled || merged.status == .created) {
                        appleItemsToUpdate.append(merged)
                    }
                }
            } else if merged.status == .dismissed {
                clearDismissedState(on: &merged)
            }

            if !mergedItems.contains(where: { $0.id == merged.id }) {
                mergedItems.append(merged)
            }
        }

        for (idx, local) in localSessionItems.enumerated() where !claimedLocalIndices.contains(idx) {
            switch local.status {
            case .pending, .failed:
                // Server pruned this pending/failed item after transcript edit — drop it.
                continue
            case .dismissed, .undone:
                // Keep as local tombstone without duplicating an item already reconciled.
                let alreadyMerged = mergedItems.contains { existing in
                    existing.id == local.id || (local.kind != .searchQuery && PlanMerger.isSameItem(existing, local))
                }
                if !alreadyMerged {
                    mergedItems.append(local)
                }
            case .created, .scheduled, .completed:
                if !mergedItems.contains(where: { $0.id == local.id }) {
                    mergedItems.append(local)
                }
            }
        }

        return SyncedSessionReconciliation(
            merged: mergedItems,
            mutationsToPush: mutationsToPush,
            appleItemsToRemove: appleItemsToRemove,
            appleItemsToUpdate: appleItemsToUpdate
        )
    }

    /// Merges remote sessions with local sessions by session ID, keeping the newer updatedAt copy.
    /// When `authoritativeRemote` is `true`, prunes stale local/cross-UID/demo sessions absent from
    /// Firestore unless their ID is in `protectedSessionIds` (e.g. an unsaved active draft).
    public static func mergeSessions(
        local: [MeekerSession],
        remote: [MeekerSession],
        authoritativeRemote: Bool = false,
        protectedSessionIds: Set<String> = []
    ) -> [MeekerSession] {
        let remoteIds = Set(remote.map(\.id))
        var byId: [String: MeekerSession] = [:]
        for sess in local {
            if authoritativeRemote && !remoteIds.contains(sess.id) && !protectedSessionIds.contains(sess.id) && sess.pendingMemorySync != true {
                continue
            }
            byId[sess.id] = sess
        }

        for remoteSess in remote {
            guard let existing = byId[remoteSess.id] else {
                byId[remoteSess.id] = remoteSess
                continue
            }
            if existing.pendingMemorySync == true { continue }
            if let oldEdit = existing.memoryEditedAt, let edit = remoteSess.memoryEditedAt,
               isNewer(oldEdit, than: edit) { continue }
            let corrected: Bool = {
                switch (remoteSess.memoryEditedAt, existing.memoryEditedAt) {
                case (let r?, let e?): return isNewer(r, than: e)
                case (_?, nil): return true
                default: return false
                }
            }()
            if corrected || isNewer(remoteSess.updatedAt, than: existing.updatedAt) {
                var updated = remoteSess
                updated.composerDraft = existing.composerDraft
                if !corrected { updated.captureAnswers = existing.captureAnswers }
                byId[remoteSess.id] = updated
            }
        }

        return byId.values
            .map { (session: $0, updated: DateFormatting.parseISO($0.updatedAt)) }
            .sorted { lhs, rhs in
                if lhs.session.updatedAt != rhs.session.updatedAt {
                    if let l = lhs.updated, let r = rhs.updated {
                        if l != r { return l > r }
                    } else {
                        return lhs.session.updatedAt > rhs.session.updatedAt
                    }
                }
                return lhs.session.id < rhs.session.id
            }
            .map(\.session)
    }

    /// Case-insensitive multi-field search filter for Today Inbox action items (including #tags).
    public static func filterActions(_ items: [ActionItem], query: String) -> [ActionItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return items }
        let terms = trimmed.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        return items.filter { item in
            let tagsText = (item.tags ?? []).map { "#\($0) \($0)" }.joined(separator: " ")
            var artifactKeywords: [String] = []
            if item.hasCompletedGoogleSlides || item.isGeneratingGoogleSlides {
                artifactKeywords.append("slides presentation deck")
            }
            if item.hasCompletedGoogleSheet || item.isGeneratingGoogleSheet {
                artifactKeywords.append("sheet sheets spreadsheet table")
            }
            if item.hasCompletedInfographic || item.isGeneratingInfographic {
                artifactKeywords.append("infographic poster visual chart")
            }
            if item.hasCompletedVideo || item.isGeneratingVideo {
                artifactKeywords.append("video overview explainer cinematic mp4")
            }
            if item.hasCompletedParallaxStory || item.isGeneratingParallaxStory {
                artifactKeywords.append("parallax story 2.5d")
            }
            if item.hasCompletedGoogleDoc {
                artifactKeywords.append("docs doc google")
            }
            if item.hasCompletedFullAudio || item.isGeneratingFullAudio {
                artifactKeywords.append("audio audiobook podcast")
                if item.fullAudioFormat == .immersive { artifactKeywords.append("immersive") }
            }
            if (item.userSourceCount ?? 0) > 0 {
                artifactKeywords.append("source pdf url youtube imported")
            }
            let haystack = [
                item.title,
                item.notes,
                item.sourceText ?? "",
                item.condensedAnswer ?? "",
                item.dueDate ?? "",
                tagsText,
                artifactKeywords.joined(separator: " "),
            ].joined(separator: " ").lowercased()
            return terms.allSatisfy { haystack.contains($0) }
        }
    }

    /// Aggregates normalized #tags across items ranked by frequency then alphabetically.
    public static func extractActiveTags(from items: [ActionItem], limit: Int = 12) -> [TagCount] {
        var counts: [String: Int] = [:]
        for item in items {
            var seenInItem: Set<String> = []
            for raw in item.tags ?? [] {
                let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "#"))
                    .lowercased()
                guard !normalized.isEmpty, seenInItem.insert(normalized).inserted else { continue }
                counts[normalized, default: 0] += 1
            }
        }
        return counts
            .map { TagCount(tag: $0.key, count: $0.value) }
            .sorted { lhs, rhs in
                if lhs.count != rhs.count { return lhs.count > rhs.count }
                return lhs.tag < rhs.tag
            }
            .prefix(max(0, limit))
            .map { $0 }
    }

    /// Sorts open tasks deterministically by Smart (pin -> priority -> due date), Due Date, or Newest.
    public static func sortTasks(_ tasks: [ActionItem], by order: TaskSortOrder) -> [ActionItem] {
        if order == .newest {
            return tasks.map { item in
                (item: item, updated: DateFormatting.parseISO(item.updatedAt) ?? .distantPast,
                 created: DateFormatting.parseISO(item.createdAt) ?? .distantPast)
            }.sorted { lhs, rhs in
                if lhs.updated != rhs.updated { return lhs.updated > rhs.updated }
                return lhs.created > rhs.created
            }.map(\.item)
        }
        return tasksByDeadline(tasks, smart: order == .smart).map(\.item)
    }

    // Parse each deadline once. Widget timelines also use these instants to filter each entry.
    static func tasksByDeadline(_ tasks: [ActionItem], smart: Bool) -> [(item: ActionItem, due: Date?)] {
        tasks.map { item in
            let due = item.dueDate.flatMap(DateFormatting.parseReminderDeadline)
            let updated = smart ? DateFormatting.parseISO(item.updatedAt) : nil
            return (item: item, due: due, updated: updated ?? Date.distantPast)
        }.sorted { lhs, rhs in
            let a = lhs.item, b = rhs.item
            if smart {
                if (a.pinned == true) != (b.pinned == true) { return a.pinned == true }
                if a.effectivePriority != b.effectivePriority { return a.effectivePriority > b.effectivePriority }
            }
            if lhs.due != rhs.due {
                guard let left = lhs.due else { return false }
                guard let right = rhs.due else { return true }
                return left < right
            }
            if smart { return lhs.updated > rhs.updated }
            if a.effectivePriority != b.effectivePriority { return a.effectivePriority > b.effectivePriority }
            return a.title.localizedCaseInsensitiveCompare(b.title) == .orderedAscending
        }.map { (item: $0.item, due: $0.due) }
    }

    /// Use the same comparisons for filtering and for ranges in the displayed text.
    public static let archiveSearchOptions: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]

    public static func filterSessions(_ sessions: [MeekerSession], query: String) -> [MeekerSession] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return sessions }
        let terms = trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
        return sessions.filter { session in
            let haystack = [
                session.title,
                session.memoryTranscript,
                session.shareableSummary,
                session.ideasSummary,
            ].joined(separator: " ")
            return terms.allSatisfy { haystack.range(of: $0, options: archiveSearchOptions) != nil }
        }
    }

    /// Deterministic offline/local equivalent of Cloud Run's /api/memory/stats archive analytics.
    public static func computeLocalMemoryStats(
        sessions: [MeekerSession],
        actionItems: [ActionItem],
        memoryBankConfigured: Bool = false
    ) -> MemoryStatsResponse {
        var totalWords = 0
        var rawTokens = 0
        var compactedTokens = 0

        for s in sessions {
            let raw = s.memoryTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
            let summary = s.shareableSummary.trimmingCharacters(in: .whitespacesAndNewlines)
            totalWords += MarkdownExporter.wordCount(raw)
            let rawTok = TokenMetrics.estimateTokens(raw)
            let compTok = summary.isEmpty ? rawTok : TokenMetrics.estimateTokens(summary)
            rawTokens += rawTok
            compactedTokens += min(rawTok, compTok)
        }

        let savedTokens = max(0, rawTokens - compactedTokens)
        let avgPercent = rawTokens > 0
            ? min(99.9, (Double(savedTokens) / Double(rawTokens) * 1000.0).rounded() / 10.0)
            : 0
        let openActions = actionItems.filter {
            $0.status != .completed && $0.status != .dismissed && $0.status != .undone
        }.count

        return MemoryStatsResponse(
            sessionCount: sessions.count,
            totalWords: totalWords,
            rawTokensEstimate: rawTokens,
            compactedTokensEstimate: compactedTokens,
            savedTokensEstimate: savedTokens,
            avgCompactionPercent: avgPercent,
            openActionsCount: openActions,
            memoryBankConfigured: memoryBankConfigured
        )
    }

    private static func isDurableResearchProjectIdentity(_ item: ActionItem) -> Bool {
        item.id.hasPrefix("act_manual_")
            || item.id.hasPrefix("act_proj_")
            || item.id.hasPrefix("act_live_")
            || item.whitePaperId != nil
            || item.isAnyBackgroundJobActive
    }

    private static func clearDismissedState(on item: inout ActionItem) {
        item.externalId = nil
        item.appleEventId = nil
        item.condensedAnswer = nil
        item.detailedAnswer = nil
        item.sources = nil
        item.clearResearchArtifacts()
    }

    private static func preserveMissingArtifacts(into target: inout ActionItem, from fallback: ActionItem) {
        if target.googleDocUrl == nil { target.googleDocUrl = fallback.googleDocUrl }
        if target.googleSlidesUrl == nil { target.googleSlidesUrl = fallback.googleSlidesUrl }
        if target.googleSlidesStatus == nil { target.googleSlidesStatus = fallback.googleSlidesStatus }
        if target.googleSlidesProgress == nil { target.googleSlidesProgress = fallback.googleSlidesProgress }
        if target.googleSlidesCount == nil { target.googleSlidesCount = fallback.googleSlidesCount }
        if target.googleSheetUrl == nil { target.googleSheetUrl = fallback.googleSheetUrl }
        if target.googleSheetStatus == nil { target.googleSheetStatus = fallback.googleSheetStatus }
        if target.googleSheetProgress == nil { target.googleSheetProgress = fallback.googleSheetProgress }
        if target.googleSheetTabCount == nil { target.googleSheetTabCount = fallback.googleSheetTabCount }
        if target.infographicStatus == nil { target.infographicStatus = fallback.infographicStatus }
        if target.infographicProgress == nil { target.infographicProgress = fallback.infographicProgress }
        if target.infographicOrientation == nil { target.infographicOrientation = fallback.infographicOrientation }
        if target.infographicDriveUrl == nil { target.infographicDriveUrl = fallback.infographicDriveUrl }
        if target.videoStatus == nil { target.videoStatus = fallback.videoStatus }
        if target.videoProgress == nil { target.videoProgress = fallback.videoProgress }
        if target.videoMode == nil { target.videoMode = fallback.videoMode }
        if target.videoDurationSeconds == nil { target.videoDurationSeconds = fallback.videoDurationSeconds }
        if target.videoDriveUrl == nil { target.videoDriveUrl = fallback.videoDriveUrl }
        if target.videoVariantCount == nil { target.videoVariantCount = fallback.videoVariantCount }
        if target.parallaxStoryStatus == nil { target.parallaxStoryStatus = fallback.parallaxStoryStatus }
        if target.parallaxStoryCount == nil { target.parallaxStoryCount = fallback.parallaxStoryCount }
        if target.tutorialStatus == nil { target.tutorialStatus = fallback.tutorialStatus }
        if target.tutorialProgress == nil { target.tutorialProgress = fallback.tutorialProgress }
        if target.tutorialCount == nil { target.tutorialCount = fallback.tutorialCount }
        if target.tutorialProblemCount == nil { target.tutorialProblemCount = fallback.tutorialProblemCount }
        if target.tutorialDriveUrl == nil { target.tutorialDriveUrl = fallback.tutorialDriveUrl }
        if target.userSourceCount == nil { target.userSourceCount = fallback.userSourceCount }
        if target.fullAudioStatus == nil { target.fullAudioStatus = fallback.fullAudioStatus }
        if target.fullAudioProgress == nil { target.fullAudioProgress = fallback.fullAudioProgress }
        if target.fullAudioDurationSeconds == nil { target.fullAudioDurationSeconds = fallback.fullAudioDurationSeconds }
        if target.fullAudioFormat == nil { target.fullAudioFormat = fallback.fullAudioFormat }
        if target.audioVariantCount == nil { target.audioVariantCount = fallback.audioVariantCount }
        if target.suggestedReminderListId == nil { target.suggestedReminderListId = fallback.suggestedReminderListId }
        if target.suggestedReminderListName == nil { target.suggestedReminderListName = fallback.suggestedReminderListName }
        if target.requestedArtifact == nil { target.requestedArtifact = fallback.requestedArtifact }
        if target.requestedSlideCount == nil { target.requestedSlideCount = fallback.requestedSlideCount }
        if target.requestedInfographicOrientation == nil { target.requestedInfographicOrientation = fallback.requestedInfographicOrientation }
        if target.deliverableAudience == nil { target.deliverableAudience = fallback.deliverableAudience }
        if target.deliverableInstructions == nil { target.deliverableInstructions = fallback.deliverableInstructions }
    }

    private static func applyLocalEditableFields(from local: ActionItem, into merged: inout ActionItem) {
        merged.title = local.title
        merged.notes = local.notes
        merged.start = local.start
        merged.end = local.end
        merged.allDay = local.allDay
        merged.timeZone = local.timeZone
        merged.dueDate = local.dueDate
        merged.priority = local.priority
        merged.tags = local.tags
        merged.pinned = local.pinned
        merged.recurrence = local.recurrence
        merged.conflictWarning = local.conflictWarning
    }

    private static func isNewer(_ lhsISO: String, than rhsISO: String) -> Bool {
        if let lhs = DateFormatting.parseISO(lhsISO), let rhs = DateFormatting.parseISO(rhsISO) {
            return lhs > rhs
        }
        return lhsISO > rhsISO
    }
}

/// Deterministic merger for cloud-synced `UserPreferences` across both pull sync and live SSE
/// `.preferencesUpdate` events, enforcing monotonic `updatedAt` ordering while preserving
/// device-specific Apple integration settings.
public enum PreferencesSyncMerger {
    public struct MergeResult: Equatable, Sendable {
        public let preferences: UserPreferences
        public let didApply: Bool
        public let briefingScheduleChanged: Bool
        public let hapticsChanged: Bool

        public init(
            preferences: UserPreferences,
            didApply: Bool,
            briefingScheduleChanged: Bool,
            hapticsChanged: Bool
        ) {
            self.preferences = preferences
            self.didApply = didApply
            self.briefingScheduleChanged = briefingScheduleChanged
            self.hapticsChanged = hapticsChanged
        }
    }

    public static func merge(
        local: UserPreferences,
        remote: UserPreferences,
        localUntouched: Bool
    ) -> MergeResult {
        let localDate = DateFormatting.parseISO(local.updatedAt) ?? .distantPast
        let remoteDate = DateFormatting.parseISO(remote.updatedAt) ?? .distantPast
        guard localUntouched || remoteDate > localDate else {
            return MergeResult(
                preferences: local,
                didApply: false,
                briefingScheduleChanged: false,
                hapticsChanged: false
            )
        }

        var next = local
        next.autonomyMode = remote.autonomyMode
        next.allowUncertain = remote.allowUncertain
        next.enableDiarization = remote.enableDiarization
        next.maxSpeakers = remote.maxSpeakers
        next.enableHaptics = remote.enableHaptics
        next.enableCompletionNotifications = remote.enableCompletionNotifications
        next.morningBriefingEnabled = remote.morningBriefingEnabled
        next.morningBriefingHour = remote.morningBriefingHour
        next.morningBriefingMinute = remote.morningBriefingMinute
        next.brandKit = remote.brandKit
        next.voiceName = remote.voiceName
        next.liveThinkingLevel = remote.liveThinkingLevel
        next.reportStyle = remote.reportStyle
        next.editorialVoice = remote.editorialVoice
        next.defaultInfographicOrientation = remote.defaultInfographicOrientation
        next.defaultInfographicThemeId = remote.defaultInfographicThemeId
        next.defaultSlidesThemeId = remote.defaultSlidesThemeId
        next.defaultDocThemeId = remote.defaultDocThemeId
        next.defaultVideoThemeId = remote.defaultVideoThemeId
        next.defaultVideoMode = remote.defaultVideoMode
        next.defaultVideoAspectRatio = remote.defaultVideoAspectRatio
        next.defaultVideoBurnCaptions = remote.defaultVideoBurnCaptions
        next.defaultTutorialLearnerName = remote.defaultTutorialLearnerName
        next.defaultTutorialCoachingMode = remote.defaultTutorialCoachingMode
        next.defaultTutorialThemeId = remote.defaultTutorialThemeId
        if !remote.updatedAt.isEmpty {
            next.updatedAt = remote.updatedAt
        }

        let briefingChanged =
            next.morningBriefingEnabled != local.morningBriefingEnabled
            || next.morningBriefingHour != local.morningBriefingHour
            || next.morningBriefingMinute != local.morningBriefingMinute
        let hapticsChanged = next.enableHaptics != local.enableHaptics

        return MergeResult(
            preferences: next,
            didApply: true,
            briefingScheduleChanged: briefingChanged,
            hapticsChanged: hapticsChanged
        )
    }
}
