import MeekerCore
import SwiftUI

struct EditActionSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var notes: String
    @State private var startDate: Date
    @State private var endDate: Date
    @State private var allDay: Bool
    @State private var hasDueDate: Bool
    @State private var dueDate: Date
    @State private var priority: ActionPriority
    @State private var tagsText: String
    @State private var recurrence: RecurrenceRule?

    let original: ActionItem
    let onSave: (ActionItem) -> Void
    var onDelete: (() -> Void)? = nil

    init(item: ActionItem, onSave: @escaping (ActionItem) -> Void, onDelete: (() -> Void)? = nil) {
        self.original = item
        self.onSave = onSave
        self.onDelete = onDelete
        _title = State(initialValue: item.title)
        _notes = State(initialValue: item.notes)
        let parsedStart = item.start.flatMap(DateFormatting.parseISO) ?? Date().addingTimeInterval(3600)
        let parsedEnd = item.end.flatMap(DateFormatting.parseISO) ?? parsedStart.addingTimeInterval(1800)
        _startDate = State(initialValue: parsedStart)
        _endDate = State(initialValue: max(parsedEnd, parsedStart.addingTimeInterval(900)))
        _allDay = State(initialValue: item.allDay ?? false)
        if let due = item.dueDate, let parsedDue = DateFormatting.parseISO(due) {
            _hasDueDate = State(initialValue: true)
            _dueDate = State(initialValue: parsedDue)
        } else {
            _hasDueDate = State(initialValue: false)
            _dueDate = State(initialValue: Date())
        }
        _priority = State(initialValue: item.effectivePriority)
        _tagsText = State(initialValue: (item.tags ?? []).joined(separator: ", "))
        _recurrence = State(initialValue: item.recurrence)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Details") {
                    TextField("Title", text: $title)
                    TextField("Notes", text: $notes, axis: .vertical)
                        .lineLimit(3...6)
                    TextField("Tags (comma separated, e.g. work, travel)", text: $tagsText)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }

                if original.kind == .calendarEvent {
                    Section("Schedule") {
                        Toggle("All Day", isOn: $allDay)
                        DatePicker("Starts", selection: $startDate, displayedComponents: allDay ? [.date] : [.date, .hourAndMinute])
                            .onChange(of: startDate) { oldStart, newStart in
                                let preservedDuration = max(900, endDate.timeIntervalSince(oldStart))
                                let nextEnd = newStart.addingTimeInterval(preservedDuration)
                                if endDate <= newStart || abs(endDate.timeIntervalSince(oldStart) - preservedDuration) < 1 {
                                    endDate = nextEnd
                                }
                            }
                        if !allDay {
                            DatePicker("Ends", selection: $endDate, in: startDate.addingTimeInterval(900)..., displayedComponents: [.date, .hourAndMinute])

                            HStack(spacing: 8) {
                                ForEach([15, 30, 60, 90], id: \.self) { mins in
                                    Button("\(mins)m") {
                                        MeekerHaptics.lightTap()
                                        endDate = startDate.addingTimeInterval(Double(mins) * 60)
                                    }
                                    .font(.caption.weight(.semibold))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(MeekerTheme.cobalt.opacity(0.12), in: Capsule())
                                    .foregroundStyle(MeekerTheme.cobalt)
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }

                if original.kind == .task {
                    Section("Priority & Deadline") {
                        Picker("Priority", selection: $priority) {
                            ForEach(ActionPriority.allCases) { p in
                                Text(p.displayName).tag(p)
                            }
                        }
                        .pickerStyle(.segmented)

                        Toggle("Has due date", isOn: $hasDueDate)
                        if hasDueDate {
                            DatePicker("Due", selection: $dueDate, displayedComponents: [.date])
                        }

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                quickDueChip("Today", date: Date())
                                quickDueChip("Tomorrow", date: Calendar.current.date(byAdding: .day, value: 1, to: Date()) ?? Date())
                                quickDueChip("+3 Days", date: Calendar.current.date(byAdding: .day, value: 3, to: Date()) ?? Date())
                                quickDueChip("Next Mon", date: Self.nextMonday())
                            }
                        }

                        Picker("Repeat", selection: $recurrence) {
                            Text("Never").tag(Optional<RecurrenceRule>.none)
                            ForEach(RecurrenceRule.allCases) { rule in
                                Text(rule.displayName).tag(Optional(rule))
                            }
                        }
                    }
                }

                if let src = original.sourceText, !src.isEmpty {
                    Section("Spoken Source") {
                        Text("\"\(src)\"")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }

                if let onDelete {
                    Section {
                        Button(role: .destructive) {
                            onDelete()
                            dismiss()
                        } label: {
                            Label("Delete \(original.kind.displayName)", systemImage: "trash")
                                .frame(maxWidth: .infinity, alignment: .center)
                        }
                    }
                }
            }
            .navigationTitle("Edit \(original.kind.displayName)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        var updated = original
                        updated.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
                        updated.notes = notes.trimmingCharacters(in: .whitespacesAndNewlines)
                        let parsedTags = tagsText
                            .split(separator: ",")
                            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "#", with: "") }
                            .filter { !$0.isEmpty }
                        updated.tags = parsedTags.isEmpty ? nil : Array(parsedTags.prefix(6))

                        if original.kind == .calendarEvent {
                            updated.allDay = allDay
                            updated.start = DateFormatting.localISOString(startDate)
                            let safeEnd = max(endDate, startDate.addingTimeInterval(900))
                            updated.end = DateFormatting.localISOString(allDay ? startDate : safeEnd)
                        } else if original.kind == .task {
                            updated.dueDate = hasDueDate ? DateFormatting.ymdString(dueDate) : nil
                            updated.priority = priority == .normal ? nil : priority
                            updated.recurrence = recurrence
                        }
                        MeekerHaptics.actionApproved()
                        onSave(updated)
                        dismiss()
                    }
                    .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .fontWeight(.semibold)
                }
            }
        }
    }

    private func quickDueChip(_ label: String, date: Date) -> some View {
        Button(label) {
            MeekerHaptics.lightTap()
            hasDueDate = true
            dueDate = date
        }
        .font(.caption.weight(.semibold))
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(MeekerTheme.amber.opacity(0.14), in: Capsule())
        .foregroundStyle(MeekerTheme.amber)
        .buttonStyle(.plain)
    }

    private static func nextMonday(from reference: Date = Date()) -> Date {
        let cal = Calendar.current
        let weekday = cal.component(.weekday, from: reference)
        let daysUntilMonday = (9 - weekday) % 7
        return cal.date(byAdding: .day, value: daysUntilMonday == 0 ? 7 : daysUntilMonday, to: reference) ?? reference
    }
}
