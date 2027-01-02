import Foundation
import Testing
@testable import MeekerCore

@Suite("Timed Practice Exam & Auto-Graded Diagnostics")
struct PracticeExamTests {
    @Test("PracticeExamVariant metadata, unifiedArtifacts, and ActionItem hydration")
    func variantAndUnifiedDescriptor() {
        #expect(PeerArtifactKind.practiceExam.rawValue == "practice_exam")
        #expect(RequestedArtifactKind.practiceExam.rawValue == "practice_exam")
        #expect(PeerArtifactKind.practiceExam.displayName == "Practice Exam")
        #expect(PeerArtifactKind.practiceExam.shortLabel == "Exam")

        let variant = PracticeExamVariant(
            id: "ex_chem1",
            title: "CHEM 110 Midterm Practice",
            subtitle: "Stoichiometry & Acid-Base",
            mode: "midterm",
            subject: "chemistry",
            questionCount: 12,
            timeLimitMinutes: 45,
            totalPoints: 120,
            passingPercent: 75,
            attemptCount: 2,
            lastScorePercent: 84,
            bestScorePercent: 91,
            specAssetId: "exam-spec-ex_chem1",
            packetAssetId: "exam-packet-ex_chem1",
            answerKeyAssetId: "exam-key-ex_chem1",
            htmlAssetId: "exam-html-ex_chem1",
            thumbnailAssetId: "exam-thumb-ex_chem1"
        )
        #expect(variant.parsedMode == .midterm)

        let report = WhitePaperReport(
            id: "wp_chem",
            userId: "u1",
            actionItemId: "act_chem",
            query: "CHEM 110 Midterm",
            title: "CHEM 110 Midterm",
            abstract: "Exam prep",
            markdown: "## Acid-Base\nStrong acids",
            sources: [],
            assets: [],
            style: .academic,
            status: .completed,
            stageLabel: "Complete",
            progressPercent: 100,
            wordCount: 40,
            estimatedReadMinutes: 1,
            practiceExamStatus: "completed",
            practiceExamQuestionCount: 12,
            practiceExamActiveVariantId: "ex_chem1",
            practiceExamVariants: [variant]
        )
        #expect(report.hasPracticeExam)
        #expect(!report.isPracticeExamRunning)
        #expect(report.activePracticeExamVariant?.id == "ex_chem1")

        let desc = report.unifiedArtifacts().first { $0.kind == .practiceExam }
        #expect(desc != nil)
        #expect(desc?.badge == "Best 91%")

        var item = ActionItem(kind: .searchQuery, title: "CHEM 110")
        item.applyArtifactMetadata(from: report)
        #expect(item.hasCompletedPracticeExam)
        #expect(item.practiceExamCount == 1)
        #expect(item.practiceExamQuestionCount == 12)
    }

    @Test("CaptureAttachmentIntent & ProjectFormat detect practice exam requests")
    func intentParsing() {
        let plan = CaptureAttachmentIntent.parse("Turn these lecture notes into a timed practice exam")
        #expect(plan.artifact == .practiceExam)
        #expect(plan.requestedArtifactKind == .practiceExam)

        let midterm = CaptureAttachmentIntent.parse("Build a mock exam for my midterm next week")
        #expect(midterm.artifact == .practiceExam)

        let pf = ProjectFormat("create a practice exam from this report")
        #expect(pf.target == .practiceExam)
    }

    @Test("PracticeExamTimerState ticks to 0:00, triggers independent submitNonce, and completes cleanly")
    func timerExpiryTriggersAutoSubmitAndCompletes() {
        var state = PracticeExamTimerState(timeLimitMinutes: 1)
        #expect(state.remainingSeconds == 60)
        #expect(state.elapsedSeconds == 0)
        #expect(state.isRunning)
        #expect(!state.isSubmitting)
        #expect(!state.isCompleted)
        #expect(state.submitNonce == 0)
        #expect(!state.lastSubmitFailedAtExpiry)

        for second in 1..<60 {
            let expired = state.tick()
            #expect(!expired)
            #expect(state.remainingSeconds == 60 - second)
            #expect(state.elapsedSeconds == second)
            #expect(state.isRunning)
            #expect(state.submitNonce == 0)
        }

        // Final second transitions to 0:00 and signals auto-submit without cancelling an external submit task.
        let shouldAutoSubmit = state.tick()
        #expect(shouldAutoSubmit)
        #expect(state.remainingSeconds == 0)
        #expect(state.elapsedSeconds == 60)
        #expect(!state.isRunning)
        #expect(!state.isSubmitting)
        #expect(!state.isCompleted)
        #expect(state.submitNonce == 0)

        // Extra ticks while stopped at 0:00 are ignored.
        let extraTick = state.tick()
        #expect(!extraTick)
        #expect(state.elapsedSeconds == 60)

        // Decoupled submission triggers via submitNonce.
        let started = state.beginSubmission()
        #expect(started)
        #expect(!state.isRunning)
        #expect(state.isSubmitting)
        #expect(!state.isCompleted)
        #expect(!state.lastSubmitFailedAtExpiry)
        #expect(state.submitNonce == 1)

        // Completion marks exam finished and unlocks no further submits.
        let completed = state.completeSubmission(nonce: 1)
        #expect(completed)
        #expect(!state.isRunning)
        #expect(!state.isSubmitting)
        #expect(state.isCompleted)
        #expect(!state.lastSubmitFailedAtExpiry)
        #expect(state.submitNonce == 1)
        #expect(!state.canSubmit)
    }

    @Test("PracticeExamTimerState resumes countdown on manual submission failure when time remains")
    func manualSubmissionFailureResumesTimerWhenTimeRemains() {
        var state = PracticeExamTimerState(
            remainingSeconds: 120,
            elapsedSeconds: 45,
            isRunning: true
        )

        let started = state.beginSubmission()
        #expect(started)
        #expect(!state.isRunning)
        #expect(state.isSubmitting)
        #expect(state.submitNonce == 1)
        #expect(!state.lastSubmitFailedAtExpiry)

        // Timer ticks are suppressed while submitting.
        let tickWhileSubmitting = state.tick()
        #expect(!tickWhileSubmitting)
        #expect(state.remainingSeconds == 120)
        #expect(state.elapsedSeconds == 45)

        // Non-cancellation failure restores isRunning = true without losing elapsed/remaining time.
        let failed = state.failSubmission()
        #expect(failed)
        #expect(!state.isSubmitting)
        #expect(state.isRunning)
        #expect(!state.isCompleted)
        #expect(!state.lastSubmitFailedAtExpiry)
        #expect(state.remainingSeconds == 120)
        #expect(state.elapsedSeconds == 45)
        #expect(state.submitNonce == 1)

        // Countdown continues ticking normally after recovery.
        let resumedTick = state.tick()
        #expect(!resumedTick)
        #expect(state.remainingSeconds == 119)
        #expect(state.elapsedSeconds == 46)
    }

    @Test("PracticeExamTimerState marks retryable failure at 0:00 and allows subsequent retry")
    func expirySubmissionFailureEnablesRetry() {
        var state = PracticeExamTimerState(remainingSeconds: 1, elapsedSeconds: 59, isRunning: true)
        let expired = state.tick()
        #expect(expired)
        #expect(state.remainingSeconds == 0)
        #expect(!state.isRunning)

        let startedFirst = state.beginSubmission()
        #expect(startedFirst)
        #expect(state.submitNonce == 1)
        #expect(state.isSubmitting)

        // Non-cancellation failure at 0:00 keeps timer stopped and flags lastSubmitFailedAtExpiry.
        let failedAtExpiry = state.failSubmission(nonce: 1)
        #expect(failedAtExpiry)
        #expect(!state.isSubmitting)
        #expect(!state.isRunning)
        #expect(!state.isCompleted)
        #expect(state.lastSubmitFailedAtExpiry)
        #expect(state.submitNonce == 1)

        // Retry Submit / Grade Exam starts a new submission and clears the stale expiry failure flag.
        let startedRetry = state.beginSubmission()
        #expect(startedRetry)
        #expect(state.isSubmitting)
        #expect(!state.isRunning)
        #expect(!state.lastSubmitFailedAtExpiry)
        #expect(state.submitNonce == 2)

        let completedRetry = state.completeSubmission(nonce: 2)
        #expect(completedRetry)
        #expect(state.isCompleted)
        #expect(!state.isSubmitting)
        #expect(!state.lastSubmitFailedAtExpiry)
    }

    @Test("PracticeExamTimerState suppresses duplicate and post-completion submissions")
    func duplicateAndPostCompletionSubmissionsAreGuarded() {
        var state = PracticeExamTimerState(remainingSeconds: 1, isRunning: true)
        let expired = state.tick()
        #expect(expired)

        // First submission wins (e.g. expiry auto-submit).
        let firstStarted = state.beginSubmission()
        #expect(firstStarted)
        #expect(state.submitNonce == 1)

        // Concurrent second submission (e.g. manual Submit & Grade tap) is rejected without bumping nonce.
        let duplicateStarted = state.beginSubmission()
        #expect(!duplicateStarted)
        #expect(state.submitNonce == 1)
        #expect(state.isSubmitting)

        // Completing blocks all further submissions.
        let completed = state.completeSubmission()
        #expect(completed)
        let afterCompletionStarted = state.beginSubmission()
        #expect(!afterCompletionStarted)
        #expect(state.submitNonce == 1)

        // View Last Diagnostic (`markCompleted`) also blocks submissions and invalidates in-flight results.
        var diagnosticState = PracticeExamTimerState(remainingSeconds: 300, isRunning: true)
        let diagnosticSubmitStarted = diagnosticState.beginSubmission()
        #expect(diagnosticSubmitStarted)
        let inFlightNonce = diagnosticState.submitNonce
        #expect(inFlightNonce == 1)

        diagnosticState.markCompleted()
        #expect(diagnosticState.isCompleted)
        #expect(!diagnosticState.isRunning)
        #expect(!diagnosticState.isSubmitting)
        #expect(!diagnosticState.lastSubmitFailedAtExpiry)
        let afterMarkCompletedStarted = diagnosticState.beginSubmission()
        #expect(!afterMarkCompletedStarted)
        #expect(diagnosticState.submitNonce == 1)
        // Late response or failure from the in-flight submit cannot overwrite the chosen diagnostic.
        let staleComplete = diagnosticState.completeSubmission(nonce: inFlightNonce)
        let staleFail = diagnosticState.failSubmission(nonce: inFlightNonce)
        #expect(!staleComplete)
        #expect(!staleFail)
    }

    @Test("PracticeExamTimerState clears retry state on retake and rejects stale submission nonces")
    func retakeClearsRetryStateAndRejectsStaleNonces() {
        var state = PracticeExamTimerState(remainingSeconds: 1, isRunning: true)
        let expired = state.tick()
        #expect(expired)
        let firstStarted = state.beginSubmission()
        #expect(firstStarted)
        let firstNonce = state.submitNonce
        #expect(firstNonce == 1)
        let firstFailed = state.failSubmission(nonce: firstNonce)
        #expect(firstFailed)
        #expect(state.lastSubmitFailedAtExpiry)

        // Retake resets clock, clears expiry retry state, and keeps submitNonce monotonic.
        state.reset(timeLimitMinutes: 2)
        #expect(state.remainingSeconds == 120)
        #expect(state.elapsedSeconds == 0)
        #expect(state.isRunning)
        #expect(!state.isSubmitting)
        #expect(!state.isCompleted)
        #expect(!state.lastSubmitFailedAtExpiry)
        #expect(state.submitNonce == 1)

        // New submission gets a strictly greater nonce; stale nonce cannot complete or fail it.
        let secondStarted = state.beginSubmission()
        #expect(secondStarted)
        #expect(state.submitNonce == 2)
        let staleComplete = state.completeSubmission(nonce: firstNonce)
        let staleFail = state.failSubmission(nonce: firstNonce)
        let staleCancel = state.cancelSubmission(nonce: firstNonce)
        #expect(!staleComplete)
        #expect(!staleFail)
        #expect(!staleCancel)
        #expect(state.isSubmitting)
        #expect(!state.isCompleted)

        // Cancellation on sheet dismissal clears isSubmitting without marking expiry failure or restarting timer.
        let cancelled = state.cancelSubmission(nonce: 2)
        #expect(cancelled)
        #expect(!state.isSubmitting)
        #expect(!state.isRunning)
        #expect(!state.lastSubmitFailedAtExpiry)

        // Reload preparation stops active flags while preserving monotonic submitNonce.
        state.prepareForLoad()
        #expect(!state.isRunning)
        #expect(!state.isSubmitting)
        #expect(!state.isCompleted)
        #expect(!state.lastSubmitFailedAtExpiry)
        #expect(state.submitNonce == 2)
    }

    @Test("PracticeExamTimerState clamps short durations and isolates submit task from timer task cancellation")
    func durationClampingAndDecoupledSubmitTaskCancellation() async {
        let clamped = PracticeExamTimerState(timeLimitMinutes: 0)
        #expect(clamped.remainingSeconds == 60)
        #expect(clamped.isRunning)

        var state = PracticeExamTimerState(remainingSeconds: 1, isRunning: true)
        let expired = state.tick()
        #expect(expired)
        #expect(!state.isRunning)
        let started = state.beginSubmission()
        #expect(started)
        let nonce = state.submitNonce

        // Model the timer task being cancelled when isRunning flips false while the independent submit task runs.
        let timerTask = Task {
            try? await Task.sleep(for: .seconds(60))
        }
        let submitTask = Task<Bool, Never> {
            await Task.yield()
            return !Task.isCancelled
        }
        timerTask.cancel()
        let submitRanUncancelled = await submitTask.value
        #expect(submitRanUncancelled)
        let completed = state.completeSubmission(nonce: nonce)
        #expect(completed)
        #expect(state.isCompleted)
    }

    @Test("PracticeExamCreatorDefaults.resolveDefaultSubject enforces precedence without overriding explicit stem")
    func creatorDefaultSubjectPrecedence() {
        // Active exam subject wins over study deck, tutorial, and report tutorialSubject.
        #expect(
            PracticeExamCreatorDefaults.resolveDefaultSubject(
                activeExamSubject: "chemistry",
                activeStudyDeckSubject: "coding",
                activeTutorialSubject: "math",
                reportTutorialSubject: "humanities"
            ) == .chemistry
        )

        // Explicit non-auto active exam subject ("stem") is preserved rather than heuristically overridden.
        #expect(
            PracticeExamCreatorDefaults.resolveDefaultSubject(
                activeExamSubject: "stem",
                activeStudyDeckSubject: "chemistry",
                activeTutorialSubject: "chemistry",
                reportTutorialSubject: "chemistry"
            ) == .stem
        )

        // Falls through nil/blank/auto/unknown exam subject to active study deck subject.
        #expect(
            PracticeExamCreatorDefaults.resolveDefaultSubject(
                activeExamSubject: "auto",
                activeStudyDeckSubject: "emergency_care",
                activeTutorialSubject: "math",
                reportTutorialSubject: "chemistry"
            ) == .emergencyCare
        )

        // Falls through to active tutorial subject when exam and study deck are nil/blank/auto/unknown.
        #expect(
            PracticeExamCreatorDefaults.resolveDefaultSubject(
                activeExamSubject: nil,
                activeStudyDeckSubject: "   ",
                activeTutorialSubject: "film_media",
                reportTutorialSubject: "chemistry"
            ) == .filmMedia
        )

        // Falls through to report.tutorialSubject when no variant provides a valid non-auto subject.
        #expect(
            PracticeExamCreatorDefaults.resolveDefaultSubject(
                activeExamSubject: "unknown",
                activeStudyDeckSubject: "auto",
                activeTutorialSubject: "",
                reportTutorialSubject: "chemistry"
            ) == .chemistry
        )
    }

    @Test("PracticeExamCreatorDefaults.resolveDefaultSubject handles case, whitespace, unknown, and all-auto fallbacks")
    func creatorDefaultSubjectNormalizationAndFallbacks() {
        // Case & whitespace normalization across explicit TutorialSubject raw values.
        #expect(
            PracticeExamCreatorDefaults.resolveDefaultSubject(
                activeExamSubject: "  Chemistry \n",
                activeStudyDeckSubject: nil,
                activeTutorialSubject: nil,
                reportTutorialSubject: nil
            ) == .chemistry
        )
        #expect(
            PracticeExamCreatorDefaults.resolveDefaultSubject(
                activeExamSubject: "  AUTO  ",
                activeStudyDeckSubject: "\tEMERGENCY_CARE ",
                activeTutorialSubject: nil,
                reportTutorialSubject: nil
            ) == .emergencyCare
        )
        #expect(
            PracticeExamCreatorDefaults.resolveDefaultSubject(
                activeExamSubject: nil,
                activeStudyDeckSubject: "not_a_subject",
                activeTutorialSubject: "  Film_Media\n",
                reportTutorialSubject: nil
            ) == .filmMedia
        )
        #expect(
            PracticeExamCreatorDefaults.resolveDefaultSubject(
                activeExamSubject: nil,
                activeStudyDeckSubject: nil,
                activeTutorialSubject: "Auto",
                reportTutorialSubject: " CODING "
            ) == .coding
        )
        #expect(
            PracticeExamCreatorDefaults.resolveDefaultSubject(
                activeExamSubject: nil,
                activeStudyDeckSubject: nil,
                activeTutorialSubject: nil,
                reportTutorialSubject: "  Humanities "
            ) == .humanities
        )
        #expect(
            PracticeExamCreatorDefaults.resolveDefaultSubject(
                activeExamSubject: nil,
                activeStudyDeckSubject: nil,
                activeTutorialSubject: nil,
                reportTutorialSubject: " MATH "
            ) == .math
        )

        // Defaults to .auto when all candidates are nil, blank, "auto", or unrecognized.
        #expect(
            PracticeExamCreatorDefaults.resolveDefaultSubject(
                activeExamSubject: nil,
                activeStudyDeckSubject: nil,
                activeTutorialSubject: nil,
                reportTutorialSubject: nil
            ) == .auto
        )
        #expect(
            PracticeExamCreatorDefaults.resolveDefaultSubject(
                activeExamSubject: "",
                activeStudyDeckSubject: "   \n\t ",
                activeTutorialSubject: "AUTO",
                reportTutorialSubject: "unknown_discipline"
            ) == .auto
        )
    }

    @Test("PracticeExamCreatorDefaults.resolveDefaultSubject seeds accurately from WhitePaperReport project history")
    func creatorDefaultSubjectFromReportHistory() {
        let reportWithTutorialSubject = WhitePaperReport(
            id: "wp_chem_seed",
            userId: "u1",
            actionItemId: "act_chem_seed",
            query: "General Chemistry Stoichiometry",
            title: "General Chemistry Stoichiometry",
            abstract: "Stoichiometry notes",
            markdown: "## Stoichiometry",
            sources: [],
            assets: [],
            style: .academic,
            status: .completed,
            stageLabel: "Complete",
            progressPercent: 100,
            wordCount: 25,
            estimatedReadMinutes: 1,
            tutorialSubject: "chemistry"
        )
        #expect(
            PracticeExamCreatorDefaults.resolveDefaultSubject(
                activeExamSubject: reportWithTutorialSubject.activePracticeExamVariant?.subject,
                activeStudyDeckSubject: reportWithTutorialSubject.activeStudyDeckVariant?.subject,
                activeTutorialSubject: reportWithTutorialSubject.activeTutorialVariant?.subject,
                reportTutorialSubject: reportWithTutorialSubject.tutorialSubject
            ) == .chemistry
        )

        let autoExamVariant = PracticeExamVariant(
            id: "ex_auto",
            title: "Auto Exam",
            subject: "auto"
        )
        let explicitStemExamVariant = PracticeExamVariant(
            id: "ex_stem",
            title: "Explicit STEM Exam",
            subject: "stem"
        )
        let reportWithAutoExam = WhitePaperReport(
            id: "wp_chem_auto_exam",
            userId: "u1",
            actionItemId: "act_chem_auto_exam",
            query: "General Chemistry",
            title: "General Chemistry",
            abstract: "Chem notes",
            markdown: "## Acids",
            sources: [],
            assets: [],
            style: .academic,
            status: .completed,
            stageLabel: "Complete",
            progressPercent: 100,
            wordCount: 25,
            estimatedReadMinutes: 1,
            tutorialSubject: "chemistry",
            practiceExamActiveVariantId: "ex_auto",
            practiceExamVariants: [autoExamVariant]
        )
        #expect(
            PracticeExamCreatorDefaults.resolveDefaultSubject(
                activeExamSubject: reportWithAutoExam.activePracticeExamVariant?.subject,
                activeStudyDeckSubject: reportWithAutoExam.activeStudyDeckVariant?.subject,
                activeTutorialSubject: reportWithAutoExam.activeTutorialVariant?.subject,
                reportTutorialSubject: reportWithAutoExam.tutorialSubject
            ) == .chemistry
        )

        let reportWithExplicitStemExam = WhitePaperReport(
            id: "wp_chem_stem_exam",
            userId: "u1",
            actionItemId: "act_chem_stem_exam",
            query: "General Chemistry",
            title: "General Chemistry",
            abstract: "Chem notes",
            markdown: "## Acids",
            sources: [],
            assets: [],
            style: .academic,
            status: .completed,
            stageLabel: "Complete",
            progressPercent: 100,
            wordCount: 25,
            estimatedReadMinutes: 1,
            tutorialSubject: "chemistry",
            practiceExamActiveVariantId: "ex_stem",
            practiceExamVariants: [explicitStemExamVariant]
        )
        #expect(
            PracticeExamCreatorDefaults.resolveDefaultSubject(
                activeExamSubject: reportWithExplicitStemExam.activePracticeExamVariant?.subject,
                activeStudyDeckSubject: reportWithExplicitStemExam.activeStudyDeckVariant?.subject,
                activeTutorialSubject: reportWithExplicitStemExam.activeTutorialVariant?.subject,
                reportTutorialSubject: reportWithExplicitStemExam.tutorialSubject
            ) == .stem
        )
    }
}
