import SwiftUI
import StoreKit
import CryptoKit

// Ganttalk's subscription, sold by Apple: $4.99 a month or $39.99 a year, the first week free.
// Only plan owners are asked to subscribe. The planner page says who is signed in (tellApp in index.html);
// crew, and the owner of Ganttalk himself, never see this screen.
// The prices, the free week and the two product IDs below are set in App Store Connect.
@MainActor
final class Subscription: ObservableObject {
    static let monthly = "com.patryksuszko.tradescanplanner.monthly"
    static let yearly = "com.patryksuszko.tradescanplanner.yearly"

    @Published private(set) var products: [Product] = []
    @Published private(set) var active: Bool?        // nil: not looked up yet, so nobody is stopped by mistake
    @Published private(set) var freeWeek = false     // Apple gives the free week once per Apple ID
    @Published private(set) var busy = false
    // Apple's signed record of each subscription this Apple ID has now. The planner page sends them to the blueprint reader,
    // which checks Apple's signature, so the same subscription opens Ganttalk in a web browser too.
    @Published private(set) var proofs: [String] = []
    @Published var message: String?
    private var updates: Task<Void, Never>?

    init() {
        // renewals, refunds, and purchases approved later (Ask to Buy) arrive here
        updates = Task { [weak self] in
            for await result in Transaction.updates {
                if case .verified(let t) = result { await t.finish() }
                await self?.refresh()
            }
        }
        Task { await refresh(); await load() }
    }
    deinit { updates?.cancel() }

    /// Looks up what this Apple ID has paid for. Apple keeps this on the phone, so it works with no signal too.
    func refresh() async {
        var on = false
        var signed: [String] = []
        for await result in Transaction.currentEntitlements {
            guard case .verified(let t) = result, t.revocationDate == nil, [Self.monthly, Self.yearly].contains(t.productID) else { continue }
            on = true
            signed.append(result.jwsRepresentation)
        }
        active = on
        if signed != proofs { proofs = signed }
    }

    func load() async {
        guard products.isEmpty else { return }
        do {
            let got = try await Product.products(for: [Self.monthly, Self.yearly])
            products = got.sorted { $0.price < $1.price }
            if let s = got.first?.subscription { freeWeek = s.introductoryOffer?.paymentMode == .freeTrial ? await s.isEligibleForIntroOffer : false }
            message = got.isEmpty ? "The App Store isn't answering. Try again in a minute." : nil
        } catch { message = "Couldn't reach the App Store. Check your internet connection." }
    }

    func buy(_ p: Product, uid: String) async {
        guard !busy else { return }
        busy = true; message = nil
        defer { busy = false }
        do {
            switch try await p.purchase(options: [.appAccountToken(Self.token(uid))]) {
            case .success(.verified(let t)): await t.finish(); await refresh()
            case .success(.unverified): message = "Apple couldn't confirm that purchase. You can try Restore purchases."
            case .pending: message = "Waiting for approval. Ganttalk opens as soon as it's approved."
            case .userCancelled: break
            @unknown default: break
            }
        } catch { message = "The purchase didn't go through. You were not charged." }
    }

    func restore() async {
        guard !busy else { return }
        busy = true; message = nil
        defer { busy = false }
        do { try await AppStore.sync() } catch { return }       // cancelled the sign-in
        await refresh()
        if active != true { message = "No Ganttalk subscription was found for this Apple ID." }
    }

    /// The account's ID in the form Apple takes, so each purchase carries who it was made for.
    static func token(_ uid: String) -> UUID {
        var b = Array(SHA256.hash(data: Data(("ganttalk:" + uid).utf8)).prefix(16))
        b[6] = (b[6] & 0x0F) | 0x50; b[8] = (b[8] & 0x3F) | 0x80
        return UUID(uuid: (b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7], b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15]))
    }
}

struct SubscribeScreen: View {
    @ObservedObject var sub: Subscription
    let uid: String
    let openShared: (() -> Void)?     // nil: nobody shares a plan with them
    let signOut: () -> Void
    let deleteAccount: () -> Void
    private let blue = Color(red: 0.10, green: 0.45, blue: 0.91)

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                Text("Ganttalk").font(.system(size: 42, weight: .heavy))
                Text(sub.freeWeek ? "Try everything free for 1 week" : "Subscribe to keep planning")
                    .font(.title2.bold()).multilineTextAlignment(.center)
                VStack(alignment: .leading, spacing: 10) {
                    Label("Say a task and it's on your list", systemImage: "mic.fill")
                    Label("Plan your jobs on one timeline", systemImage: "chart.bar.xaxis")
                    Label("Share the plan with your crew, free for them", systemImage: "person.2.fill")
                    Label("The same plan on iPhone, iPad and computer", systemImage: "ipad.and.iphone")
                }
                .font(.body.weight(.medium))
                ForEach(sub.products) { p in
                    Button { Task { await sub.buy(p, uid: uid) } } label: {
                        VStack(spacing: 3) {
                            Text(p.displayPrice + (p.id == Subscription.yearly ? " a year" : " a month")).font(.title3.bold())
                            Text(sub.freeWeek ? "1 week free, then " + p.displayPrice + (p.id == Subscription.yearly ? " every year" : " every month")
                                              : "Renews every " + (p.id == Subscription.yearly ? "year" : "month")).font(.subheadline)
                        }
                        .foregroundStyle(.white).frame(maxWidth: .infinity).padding(.vertical, 14)
                        .background(blue, in: RoundedRectangle(cornerRadius: 16))
                    }
                    .disabled(sub.busy)
                }
                if sub.products.isEmpty, sub.message == nil { ProgressView() }
                if let m = sub.message { Text(m).font(.subheadline).foregroundStyle(.red).multilineTextAlignment(.center) }
                if sub.products.isEmpty, sub.message != nil { Button("Try again") { sub.message = nil; Task { await sub.load() } }.buttonStyle(.bordered) }
                if sub.busy { ProgressView() }
                if let openShared {
                    Button("Open the plan shared with me (free)", action: openShared).font(.headline).buttonStyle(.bordered)
                }
                Button("Restore purchases") { Task { await sub.restore() } }.disabled(sub.busy)
                Text("Payment is charged to your Apple ID. The subscription renews by itself unless you cancel at least 24 hours before the end of the period (or of the free week). Cancel any time in Settings › Apple ID › Subscriptions.")
                    .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                HStack(spacing: 22) {
                    Link("Terms of use", destination: URL(string: "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/")!)
                    Link("Privacy policy", destination: plannerURL.appendingPathComponent("privacy.html"))
                }.font(.footnote)
                HStack(spacing: 22) {
                    Button("Sign out", action: signOut)
                    Button("Delete my account", role: .destructive, action: deleteAccount)
                }.font(.footnote)
            }
            .padding(24).frame(maxWidth: 520).frame(maxWidth: .infinity)
        }
        .background(Color(uiColor: .systemBackground))
        .task { await sub.load() }
    }
}
