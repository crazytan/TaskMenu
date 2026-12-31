import SwiftUI

struct SignInView: View {
    let state: AppState

    var body: some View {
        VStack(spacing: 16) {
            Spacer()
            Image("AppLogo")
                .resizable()
                .frame(width: 112, height: 112)
                .accessibilityHidden(true)
            Text("TaskMenu").font(.largeTitle.bold())
            Text("Sign in with Google to access your tasks, or explore the demo with sample data.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            if let error = state.errorMessage {
                Text(error)
                    .font(.footnote)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.red)
            }
            Spacer()
            Button {
                state.signIn()
            } label: {
                Group {
                    if state.isLoading { ProgressView() } else { Text("Sign in with Google") }
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .disabled(state.isLoading)
            Button {
                state.enterDemoMode()
            } label: {
                Text("Explore the Demo").frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
        }
        .controlSize(.large)
        .buttonBorderShape(.capsule)
        .frame(maxWidth: 420)
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemGroupedBackground))
    }
}
