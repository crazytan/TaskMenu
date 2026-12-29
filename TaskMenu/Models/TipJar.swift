// Tips through In-App Purchase, for the Mac App Store. The direct download
// links to Buy Me a Coffee instead and contains none of this.
#if !DIRECT_DOWNLOAD_BUILD
import AppKit
import Observation

/// One tip to choose from, with the name and price the App Store gives it.
struct TipOffer: Equatable, Sendable {
    let id: String
    let name: String
    let price: String
}

enum TipPurchaseResult: Equatable, Sendable {
    case completed
    case cancelled
    /// Waiting for someone else, such as a parent with Ask to Buy.
    case pending
}

enum TipError: Error, Equatable {
    case offline
    case notAllowed
    case unverified
}

@MainActor
protocol TipSelling: AnyObject {
    /// Called for a tip that completes outside `buy`, such as an approved
    /// Ask to Buy request.
    var onTipCompleted: (() -> Void)? { get set }
    /// The tips on sale, cheapest first.
    func offers() async throws -> [TipOffer]
    func buy(_ offerID: String, in window: NSWindow?) async throws -> TipPurchaseResult
}

/// What the Support window shows about tips.
@MainActor
@Observable
final class TipJar {
    enum Shelf: Equatable {
        case loading
        case unavailable(String)
        case ready([TipOffer])
    }

    enum Activity: Equatable {
        case idle
        case buying
        case pending
        case failed(String)
        case thanked
    }

    private(set) var shelf = Shelf.loading
    private(set) var activity = Activity.idle
    /// Called once per completed tip.
    @ObservationIgnored var onTip: (() -> Void)?

    @ObservationIgnored private let seller: any TipSelling
    @ObservationIgnored private var isLoading = false

    init(seller: any TipSelling) {
        self.seller = seller
        seller.onTipCompleted = { [weak self] in self?.tipCompleted() }
    }

    /// The Support window opened: forget how the last tip went, unless it is
    /// still under way, and fetch the prices if they are missing.
    func windowOpened() async {
        switch activity {
        case .buying, .pending: break
        case .idle, .failed, .thanked: activity = .idle
        }
        if case .ready = shelf { return }
        await load()
    }

    func load() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        shelf = .loading
        do {
            let offers = try await seller.offers()
            shelf = offers.isEmpty
                ? .unavailable("Tips aren't available right now. Please try again later.")
                : .ready(offers)
        } catch {
            shelf = .unavailable(
                Self.isOffline(error)
                    ? "Couldn't reach the App Store. Check your internet connection."
                    : "Couldn't load the tips from the App Store."
            )
        }
    }

    func buy(_ offer: TipOffer, in window: NSWindow?) async {
        guard activity != .buying else { return }
        activity = .buying
        do {
            switch try await seller.buy(offer.id, in: window) {
            case .completed: tipCompleted()
            case .cancelled: activity = .idle
            case .pending: activity = .pending
            }
        } catch {
            activity = .failed(Self.message(for: error))
        }
    }

    private func tipCompleted() {
        activity = .thanked
        onTip?()
    }

    private static func isOffline(_ error: any Error) -> Bool {
        error as? TipError == .offline
    }

    private static func message(for error: any Error) -> String {
        switch error as? TipError {
        case .offline: "Couldn't reach the App Store. Check your internet connection and try again."
        case .notAllowed: "In-App Purchases aren't allowed on this Mac."
        case .unverified: "The App Store couldn't confirm this tip."
        case nil: "The tip didn't go through. Please try again."
        }
    }
}
#endif
