import SwiftUI

/// One purchase from a button: what the button shows meanwhile, and what to say when it doesn't go through.
@MainActor
@Observable
final class PurchaseFlow {
    private(set) var isBuying = false
    private(set) var didBuy = false
    var problem: String?

    /// Buys a plan. True once Pro is on and the button has said so for a moment.
    func buy(_ plan: SubscriptionPlan) async -> Bool {
        guard !isBuying, !didBuy else { return false }
        isBuying = true
        defer { isBuying = false }
        do {
            switch try await PurchaseStore.shared.purchase(plan) {
            case .purchased:
                didBuy = true
                try? await Task.sleep(for: .milliseconds(800))
                return true
            case .pending:
                problem = "Your purchase is waiting for approval. TrendFrame Pro turns on as soon as it goes through."
            case .cancelled:
                break
            }
        } catch {
            problem = PurchaseStore.message(for: error)
        }
        return false
    }
}

extension View {
    /// Says what went wrong with a purchase, and taps once it went through.
    func reports(_ flow: PurchaseFlow, haptics: Bool) -> some View {
        sensoryFeedback(.success, trigger: flow.didBuy) { _, bought in bought && haptics }
            .popup { $0.alert("Purchase Problem", isPresented: Binding(
                get: { flow.problem != nil },
                set: { if !$0 { flow.problem = nil } }
            )) {
                Button("OK", role: .cancel) {}.keyboardShortcut(.defaultAction)
            } message: {
                Text(flow.problem ?? "")
            } }
    }
}
