import Foundation
import Testing
@testable import MeekerCore

@MainActor
struct ReminderSaveTests {
    @Test func failurePreservesDraftAndRetryCanDismissOnce() async {
        let state = ReminderSaveState()
        let draft = ["Garden", "Plant seeds", "Saturday"]
        var writes: [[String]] = []
        let first = await state.submit {
            writes.append(draft)
            throw CocoaError(.fileWriteNoPermission)
        }
        #expect(!first)
        #expect(!state.saving)
        #expect(state.failure?.isEmpty == false)

        let retry = await state.submit {
            #expect(state.saving)
            await Task.yield()
            let duplicate = await state.submit { writes.append(["duplicate"]) }
            #expect(!duplicate)
            writes.append(draft)
        }
        #expect(retry)
        #expect(state.failure == nil)
        let lateTap = await state.submit { writes.append(["late tap"]) }
        #expect(!lateTap)
        #expect(writes == [draft, draft])
    }
}
