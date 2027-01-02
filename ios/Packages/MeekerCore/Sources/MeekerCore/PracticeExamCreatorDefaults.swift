import Foundation

/// Pure, deterministic defaults resolver for the Practice Exam creator sheet.
public enum PracticeExamCreatorDefaults: Sendable {
    /// Resolves the initial `TutorialSubject` for a new Practice Exam from project history.
    ///
    /// Evaluates candidates in strict precedence order:
    /// `activeExamSubject` -> `activeStudyDeckSubject` -> `activeTutorialSubject` -> `reportTutorialSubject` -> `.auto`.
    /// Nil, blank, `"auto"`, and unrecognized values are skipped; explicit non-auto subjects
    /// (including `.stem`) are preserved without heuristic override.
    public static func resolveDefaultSubject(
        activeExamSubject: String? = nil,
        activeStudyDeckSubject: String? = nil,
        activeTutorialSubject: String? = nil,
        reportTutorialSubject: String? = nil
    ) -> TutorialSubject {
        let candidates = [
            activeExamSubject,
            activeStudyDeckSubject,
            activeTutorialSubject,
            reportTutorialSubject,
        ]
        for candidate in candidates {
            if let explicit = parseExplicitSubject(candidate) {
                return explicit
            }
        }
        return .auto
    }

    private static func parseExplicitSubject(_ raw: String?) -> TutorialSubject? {
        guard let raw else { return nil }
        let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty,
              let parsed = TutorialSubject(rawValue: normalized),
              parsed != .auto else {
            return nil
        }
        return parsed
    }
}
