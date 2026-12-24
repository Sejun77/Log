import SwiftUI

/// P2.1 — the Active Workout's notice that this workout's plan changes are not
/// stored yet (`SessionPlanSaveState.isUnsaved`). Deliberately says they would
/// be lost if the app closes: nothing claims they survive termination until a
/// persist succeeds, which removes the banner.
struct SessionPlanUnsavedBanner: View {
    let onRetry: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Plan changes not saved")
                    .font(.subheadline.weight(.semibold))
                Text("They’ll be lost if the app closes.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Button("Retry") { onRetry() }
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
        .background(.bar)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sessionPlanUnsavedBanner")
    }
}
