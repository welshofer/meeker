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
    @State private var hasDueTime: Bool
    @State private var dueDate: Date
    @State private var priority: ActionPriority
    @State private var tagsText: String
    @State private var recurrence: RecurrenceRule?

    let original: ActionItem
    let onSave: (ActionItem) -> Void
    var onDelete: (() -> Void)? = nil
    var extraActions: AnyView?
    @Environment(MeekerAppModel.self) private var model
    @State private var listID: String?
    @State private var output: RequestedArtifactKind
    @State private var initialValues: ActionItem?

    init(item: ActionItem, onSave: @escaping (ActionItem) -> Void, onDelete: (() -> Void)? = nil, extraActions: AnyView? = nil) {
        self.original = item
        self.onSave = onSave
        self.onDelete = onDelete
        self.extraActions = extraActions
        _listID = State(initialValue: item.suggestedReminderListId)
        _output = State(initialValue: item.requestedArtifact ?? .research)
        _hasDueTime = State(initialValue: item.dueDate?.contains("T") == true)
        _title = State(initialValue: item.title)
        _notes = State(initialValue: item.notes)
        let parsedStart = item.start.flatMap(DateFormatting.parseISO) ?? Date().addingTimeInterval(3600)
        let parsedEnd = item.end.flatMap(DateFormatting.parseISO) ?? parsedStart.addingTimeInterval(1800)
        _startDate = State(initialValue: parsedStart)
        _endDate = State(initialValue: item.allDay == true
            ? max(Calendar.current.startOfDay(for: parsedEnd), Self.dayAfter(parsedStart))
            : max(parsedEnd, parsedStart.addingTimeInterval(900)))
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

    private static func dayAfter(_ date: Date) -> Date {
        let start = Calendar.current.startOfDay(for: date)
        return Calendar.current.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86_400)
    }

    private var updatedItem: ActionItem {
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
            let start = allDay ? Calendar.current.startOfDay(for: startDate) : startDate
            let end = allDay ? max(Calendar.current.startOfDay(for: endDate), Self.dayAfter(start))
                             : max(endDate, start.addingTimeInterval(900))
            updated.start = DateFormatting.localISOString(start)
            updated.end = DateFormatting.localISOString(end)
        } else if original.kind == .task {
            updated.dueDate = hasDueDate ? (hasDueTime ? DateFormatting.localISOString(dueDate) : DateFormatting.ymdString(dueDate)) : nil
            if listID != original.suggestedReminderListId {
                updated.suggestedReminderListId = listID
                updated.suggestedReminderListName = model.appleReminderLists.first { $0.id == listID }?.title
            }
            updated.priority = priority == .normal ? nil : priority
            updated.recurrence = recurrence
        } else if original.status == .pending {
            updated.requestedArtifact = output
        }
        return updated
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(original.kind == .searchQuery ? "Research question" : "Title", text: $title, axis: .vertical)
                        .meekerPaste()
                    TextField("Notes", text: $notes, axis: .vertical)
                        .lineLimit(3...6)
                        .meekerPaste()
                    TextField("Tags, separated by commas", text: $tagsText)
                        .textInputAutocapitalization(.never)
                        .meekerPaste()
                        .autocorrectionDisabled()
                }

                if original.kind == .calendarEvent {
                    Section("Schedule") {
                        Toggle("All Day", isOn: $allDay)
                            .onChange(of: allDay) { _, enabled in
                                if enabled {
                                    endDate = max(Self.dayAfter(startDate), Calendar.current.startOfDay(for: endDate))
                                } else {
                                    endDate = startDate.addingTimeInterval(3600)
                                }
                            }
                        DatePicker("Starts", selection: $startDate, displayedComponents: allDay ? [.date] : [.date, .hourAndMinute])
                            .onChange(of: startDate) { oldStart, newStart in
                                if allDay {
                                    let cal = Calendar.current
                                    let days = cal.dateComponents([.day], from: cal.startOfDay(for: oldStart), to: endDate).day ?? 1
                                    endDate = cal.date(byAdding: .day, value: max(1, days), to: cal.startOfDay(for: newStart)) ?? Self.dayAfter(newStart)
                                } else {
                                    endDate = newStart.addingTimeInterval(max(900, endDate.timeIntervalSince(oldStart)))
                                }
                            }
                        if allDay {
                            DatePicker("Ends before", selection: $endDate, in: Self.dayAfter(startDate)..., displayedComponents: [.date])
                        } else {
                            DatePicker("Ends", selection: $endDate, in: startDate.addingTimeInterval(900)..., displayedComponents: [.date, .hourAndMinute])

                            HStack(spacing: 8) {
                                ForEach([15, 30, 60, 90], id: \.self) { mins in
                                    Button {
                                        MeekerHaptics.lightTap()
                                        endDate = startDate.addingTimeInterval(Double(mins) * 60)
                                    } label: {
                                        Text("\(mins)m")
                                            .font(.caption.weight(.semibold))
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 6)
                                            .background(MeekerTheme.cobalt.opacity(0.12), in: Capsule())
                                            .foregroundStyle(MeekerTheme.cobalt)
                                            .higTouchTarget()
                                    }
                                    .buttonStyle(.plain)
                                    .hoverEffect(.highlight)
                                    .accessibilityLabel("\(mins) minutes")
                                }
                            }
                        }
                    }
                }

                if original.kind == .task {
                    Section {
                        if !model.appleReminderLists.isEmpty {
                            Picker("List", selection: $listID) {
                                Text("Default").tag(String?.none)
                                ForEach(model.appleReminderLists) { list in Text(list.title).tag(Optional(list.id)) }
                            }
                        }
                        Picker("Priority", selection: $priority) {
                            ForEach(ActionPriority.allCases) { p in
                                Text(p.displayName).tag(p)
                            }
                        }
                        .pickerStyle(.segmented)

                        Toggle("Has due date", isOn: $hasDueDate)
                        if hasDueDate {
                            DatePicker("Date", selection: $dueDate, displayedComponents: [.date])
                            Toggle("Time", isOn: $hasDueTime)
                            if hasDueTime { DatePicker("Due at", selection: $dueDate, displayedComponents: [.hourAndMinute]) }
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

                if original.kind == .searchQuery && original.status == .pending {
                    Section {
                        Picker("Output", selection: $output) {
                            // Interactive stories start from Live or an existing project.
                            ForEach(RequestedArtifactKind.allCases.filter { $0 != .parallaxStory || original.requestedArtifact == .parallaxStory }) { kind in
                                Text(kind.displayName).tag(kind)
                            }
                        }
                        Label("Web research", systemImage: "globe")
                    } footer: {
                        Text("Save returns to Capture. Research starts when you approve it.")
                    }
                }
                if let src = original.sourceText, !src.isEmpty {
                    Section("Original message") {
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
            .onAppear { if initialValues == nil { initialValues = updatedItem } }
            .scrollContentBackground(.hidden)
            .background(MeekerTheme.canvas)
            .navigationTitle(original.kind == .task ? "Edit reminder" : original.kind == .searchQuery ? "Edit research" : "Edit event")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                if let extraActions, initialValues == updatedItem {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu { extraActions } label: { Label("Options", systemImage: "ellipsis.circle") }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        MeekerHaptics.actionApproved()
                        onSave(updatedItem)
                        dismiss()
                    }
                    .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .fontWeight(.semibold)
                }
            }
        }
    }

    private func quickDueChip(_ label: String, date: Date) -> some View {
        Button {
            MeekerHaptics.lightTap()
            hasDueDate = true
            let time = Calendar.current.dateComponents([.hour, .minute], from: dueDate)
            dueDate = Calendar.current.date(bySettingHour: time.hour ?? 9, minute: time.minute ?? 0, second: 0, of: date) ?? date
        } label: {
            Text(label)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(MeekerTheme.amber.opacity(0.14), in: Capsule())
                .foregroundStyle(MeekerTheme.amber)
                .higTouchTarget()
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
    }

    private static func nextMonday(from reference: Date = Date()) -> Date {
        let cal = Calendar.current
        let weekday = cal.component(.weekday, from: reference)
        let daysUntilMonday = (9 - weekday) % 7
        return cal.date(byAdding: .day, value: daysUntilMonday == 0 ? 7 : daysUntilMonday, to: reference) ?? reference
    }
}
