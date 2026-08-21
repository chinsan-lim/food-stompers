// ios/FoodStompers/FoodStompers/Views/SignInView.swift
import SwiftUI

struct SignInView: View {
    @EnvironmentObject var authService: AuthService
    @State private var errorMessage: String?

    var body: some View {
        VStack(spacing: 24) {
            Text("food-stompers")
                .font(.largeTitle.bold())

            Button {
                Task {
                    do {
                        try await authService.signInWithGoogle()
                    } catch {
                        errorMessage = "Couldn't sign in — try again."
                    }
                }
            } label: {
                Label("Sign in with Google", systemImage: "person.circle")
                    .padding()
            }
            .buttonStyle(.borderedProminent)

            if let errorMessage {
                Text(errorMessage).foregroundStyle(.red)
            }
        }
        .padding()
    }
}

#Preview {
    SignInView().environmentObject(AuthService())
}
