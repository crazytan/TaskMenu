#if !DIRECT_DOWNLOAD_BUILD
import AppKit
import StoreKit

/// Sells the tips with StoreKit 2. They are consumables that unlock nothing,
/// so nothing is restored or remembered beyond finishing each transaction.
@MainActor
final class StoreKitTipSeller: TipSelling {
    /// Must match App Store Connect, where an id can never be used again.
    nonisolated static let productIDs = [
        "dev.crazytan.TaskMenu.tip.small",
        "dev.crazytan.TaskMenu.tip.nice",
        "dev.crazytan.TaskMenu.tip.big"
    ]

    var onTipCompleted: (() -> Void)?

    private var products: [String: Product] = [:]
    private var updatesTask: Task<Void, Never>?

    /// Listens from launch on, as StoreKit asks: a tip approved later, or cut
    /// off before it was finished, arrives here.
    init() {
        updatesTask = Task { [weak self] in
            for await update in Transaction.updates {
                await self?.finish(update)
            }
        }
    }

    deinit {
        updatesTask?.cancel()
    }

    func offers() async throws -> [TipOffer] {
        let loaded: [Product]
        do {
            loaded = try await Product.products(for: Self.productIDs)
        } catch {
            throw Self.tipError(for: error)
        }
        products = Dictionary(uniqueKeysWithValues: loaded.map { ($0.id, $0) })
        return loaded.sorted { $0.price < $1.price }
            .map { TipOffer(id: $0.id, name: $0.displayName, price: $0.displayPrice) }
    }

    func buy(_ offerID: String, in window: NSWindow?) async throws -> TipPurchaseResult {
        guard AppStore.canMakePayments else { throw TipError.notAllowed }
        guard let product = products[offerID] else { throw StoreKitError.unknown }
        do {
            switch try await purchase(product, in: window) {
            case .success(.verified(let transaction)):
                await transaction.finish()
                return .completed
            case .success(.unverified):
                throw TipError.unverified
            case .userCancelled:
                return .cancelled
            case .pending:
                return .pending
            @unknown default:
                throw StoreKitError.unknown
            }
        } catch StoreKitError.userCancelled {
            return .cancelled
        } catch {
            throw Self.tipError(for: error)
        }
    }

    private func purchase(_ product: Product, in window: NSWindow?) async throws -> Product.PurchaseResult {
        if #available(macOS 15.2, *), let window {
            return try await product.purchase(confirmIn: window)
        }
        return try await product.purchase()
    }

    private func finish(_ update: VerificationResult<Transaction>) async {
        guard case .verified(let transaction) = update else { return }
        await transaction.finish()
        // A refund arrives here too.
        guard transaction.revocationDate == nil, Self.productIDs.contains(transaction.productID) else { return }
        onTipCompleted?()
    }

    nonisolated static func tipError(for error: any Error) -> any Error {
        switch error {
        case StoreKitError.networkError, is URLError: TipError.offline
        case Product.PurchaseError.purchaseNotAllowed: TipError.notAllowed
        default: error
        }
    }
}
#endif
