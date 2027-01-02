import SwiftUI

/// Today, tomorrow, next week, a date from a calendar, or none: for the due
/// date, or for the deadline.
struct DueDateMenu<Label: View>: View {
    var name: LocalizedStringResource = "Scheduled Date"
    @Binding var date: Date?
    /// The day the calendar opens on when there is no date yet.
    var firstDate = Date()
    @ViewBuilder let label: Label
    @State private var picksDate = false

    var body: some View {
        Menu {
            ForEach(TaskQuickAddDateChoice.allCases, id: \.self) { choice in
                Button(choice.title) { date = choice.date() }
            }
            Button("Pick a Date…", systemImage: "calendar") { picksDate = true }
            if date != nil {
                Divider()
                Button("No \(name)", systemImage: "xmark") { date = nil }
            }
        } label: {
            label
        }
        .holdsLayout(while: picksDate)
        .sheet(isPresented: $picksDate) { DatePickerSheet(name: name, date: $date, firstDate: firstDate) }
    }
}

private struct DatePickerSheet: View {
    let name: LocalizedStringResource
    @Binding var date: Date?
    @Environment(\.dismiss) private var dismiss
    @State private var picked: Date

    init(name: LocalizedStringResource, date: Binding<Date?>, firstDate: Date) {
        self.name = name
        _date = date
        _picked = State(initialValue: date.wrappedValue ?? firstDate)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                DatePicker(String(localized: name), selection: $picked, displayedComponents: .date)
                    .datePickerStyle(.graphical)
                    .padding(.horizontal)
            }
            .navigationTitle(Text(name))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        date = Calendar.current.startOfDay(for: picked)
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
