import SwiftUI

/// Buying or restoring from a page about Pro: what its buttons show meanwhile, and what to say when it doesn't go through.
@MainActor
@Observable
final class PurchaseFlow {
    private(set) var isBuying = false
    private(set) var didBuy = false
    private(set) var isRestoring = false
    var problem: String?
    /// This Apple Account has nothing to restore.
    var foundNothing = false

    var isBusy: Bool { isBuying || isRestoring }

    /// Buys a plan. True once Pro is on and the button has said so for a moment.
    func buy(_ plan: SubscriptionPlan) async -> Bool {
        guard !isBusy, !didBuy else { return false }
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

    /// Brings back what this Apple Account already bought. True once Pro is on.
    func restore() async -> Bool {
        guard !isBusy, !didBuy else { return false }
        isRestoring = true
        defer { isRestoring = false }
        do {
            // Nothing comes back when they closed Apple's sign-in. Nothing went wrong then, so nothing is said.
            guard let isPro = try await PurchaseStore.shared.restore() else { return false }
            foundNothing = !isPro
            return isPro
        } catch {
            problem = PurchaseStore.message(for: error)
            return false
        }
    }
}

extension View {
    /// Says what went wrong with buying or restoring, and taps once a purchase went through.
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
            .popup { $0.alert("Nothing to Restore", isPresented: Binding(get: { flow.foundNothing }, set: { flow.foundNothing = $0 })) {
                Button("OK", role: .cancel) {}.keyboardShortcut(.defaultAction)
            } message: {
                Text("No previous TrendFrame Pro purchase was found for this Apple Account.")
            } }
    }
}
