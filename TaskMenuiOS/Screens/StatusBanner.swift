import SwiftUI

/// The banner under the title: an error, being offline, or a change that
/// needs an answer. Nothing while all is well.
struct StatusBanner: View {
    let state: AppState
    @State private var reviews = false

    var body: some View {
        if let note = state.statusNote {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: symbol(note.kind)).accessibilityHidden(true)
                Text(note.text).frame(maxWidth: .infinity, alignment: .leading)
                switch note.kind {
                case .error:
                    Button("Dismiss", systemImage: "xmark") { state.errorMessage = nil }.labelStyle(.iconOnly)
                case .conflicts:
                    Button("Review") { reviews = true }.fontWeight(.semibold)
                case .signingOut:
                    Button("Cancel") { state.cancelPendingSignOut() }.fontWeight(.semibold)
                case .offline:
                    EmptyView()
                }
            }
            .buttonStyle(.borderless)
            .tint(color(note.kind))
            .font(.subheadline)
            .foregroundStyle(color(note.kind))
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(background(note.kind), in: .rect(cornerRadius: 14))
            .sheet(isPresented: $reviews) { ReviewChangesSheet(state: state) }
        }
    }

    private func symbol(_ kind: StatusNote.Kind) -> String {
        switch kind {
        case .error: "exclamationmark.triangle.fill"
        case .offline: "icloud.slash"
        case .signingOut: "arrow.triangle.2.circlepath"
        case .conflicts: "exclamationmark.arrow.triangle.2.circlepath"
        }
    }

    private func color(_ kind: StatusNote.Kind) -> Color { kind == .error ? .red : .readableOrange }

    private func background(_ kind: StatusNote.Kind) -> Color {
        (kind == .error ? Color.red : .orange).opacity(0.14)
    }
}

/// Goes through the changes that clash with ones made elsewhere, one by one.
struct ReviewChangesSheet: View {
    let state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var isResolving = false
    /// How many were waiting when the sheet opened.
    @State private var total = 0

    var body: some View {
        NavigationStack {
            ScrollView {
                if let conflict = state.pendingEditConflicts.first { review(conflict) }
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Review Changes")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Later") { dismiss() } } }
        }
        .onAppear { total = state.pendingEditConflicts.count }
        .onChange(of: state.pendingEditConflicts.count) { _, count in
            if count == 0 { dismiss() }
            total = max(total, count)
        }
    }

    private func review(_ conflict: PendingEditConflict) -> some View {
        let review = ConflictReview(
            conflict, accountName: state.accountName(for: conflict),
            listTitle: state.taskLists.first { $0.id == conflict.edit.listID }?.title
        )
        return VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(review.question).font(.title3.bold())
                if let place = review.place { Text(place).font(.subheadline).foregroundStyle(.secondary) }
            }
            .padding(.horizontal, 4)
            card(review.mine) { resolve(conflict, keepingMine: true) }
                .buttonStyle(.borderedProminent)
            card(review.googles) { resolve(conflict, keepingMine: false) }
                .buttonStyle(.bordered)
            VStack(spacing: 6) {
                if let explanation = review.explanation { Text(explanation) }
                Text("\(max(total - state.pendingEditConflicts.count, 0) + 1) of \(max(total, 1)). Nothing is sent until you choose.")
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
        }
        .padding(16)
        .disabled(isResolving)
        .id(conflict.id)
    }

    private func card(_ card: ConflictReview.Card, keep: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(card.heading).font(.footnote).foregroundStyle(.secondary)
            Text(card.title).font(.headline)
            ForEach(card.details, id: \.self) { Text($0).font(.subheadline).foregroundStyle(.secondary).lineLimit(6) }
            if let button = card.button {
                Button(action: keep) { Text(button).fontWeight(.semibold).frame(maxWidth: .infinity) }
                    .buttonBorderShape(.capsule)
                    .controlSize(.large)
                    .padding(.top, 6)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 20))
    }

    private func resolve(_ conflict: PendingEditConflict, keepingMine: Bool) {
        isResolving = true
        Task {
            await state.resolveConflict(conflict.id, keepingMine: keepingMine)
            isResolving = false
            // Still there when keeping it failed. The banner has it.
            if state.pendingEditConflicts.first?.id == conflict.id { dismiss() }
        }
    }
}

extension Color {
    /// System orange is too pale for small text on a light background.
    static let readableOrange = Color(uiColor: UIColor {
        $0.userInterfaceStyle == .dark ? .systemOrange : UIColor(red: 0.6, green: 0.3, blue: 0, alpha: 1)
    })
}
