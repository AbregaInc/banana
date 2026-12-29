import SwiftUI

struct SpaceSyncQuestionsModifier: ViewModifier {
    @ObservedObject private var questions = SpaceSyncQuestions.shared

    func body(content: Content) -> some View {
        if SpaceSyncFlag.isOn {
            content
                .alert("Sync Health between your devices?", isPresented: $questions.askingConsent) {
                    Button("Sync") { questions.answerConsent(true) }
                    Button("Keep on this device", role: .cancel) { questions.answerConsent(false) }
                } message: {
                    Text("Your workouts, meals and Health data are stored on Banana\u{2019}s service. Stop any time in Settings.")
                }
                .alert("Clear this device\u{2019}s Banana data first?", isPresented: $questions.askingAccountChange) {
                    Button("Clear", role: .destructive) { questions.answerAccountChange(.clear) }
                    Button("Don\u{2019}t sync", role: .cancel) { questions.answerAccountChange(.dontSync) }
                } message: {
                    Text("It belongs to another account. Changes that haven\u{2019}t synced will be lost.")
                }
                .alert("Is this device\u{2019}s Banana data yours?", isPresented: $questions.askingDataOwner) {
                    Button("Keep it") { questions.answerAccountChange(.keep) }
                    Button("Clear it", role: .destructive) { questions.answerAccountChange(.clear) }
                    Button("Don\u{2019}t sync", role: .cancel) { questions.answerAccountChange(.dontSync) }
                } message: {
                    Text("Banana and Banana Beta share settings here. Clearing resets both.")
                }
                #if DEBUG
                .onAppear {
                    if ProcessInfo.processInfo.arguments.contains("--ask-data-owner") { questions.askingDataOwner = true }
                    if ProcessInfo.processInfo.arguments.contains("--ask-clear-data") { questions.askingAccountChange = true }
                }
                #endif
        } else {
            content
        }
    }
}

extension View {
    func spaceSyncQuestions() -> some View { modifier(SpaceSyncQuestionsModifier()) }
}
