import XCTest
@testable import TaskMenu

#if DIRECT_DOWNLOAD_BUILD
/// The direct download's Support window only links to Buy Me a Coffee.
@MainActor
final class SupportWindowDirectTests: XCTestCase {
    func testTheButtonOpensBuyMeACoffeeAndCountsAsAnswered() throws {
        var opened: [URL] = []
        var tips = 0
        let controller = SupportWindowController(openURL: { opened.append($0) }, onTip: { tips += 1 })
        let content = try XCTUnwrap(controller.window?.contentView)
        let button = try XCTUnwrap(content.descendants(of: NSButton.self).first)
        XCTAssertEqual(button.title, "Buy Me a Coffee")
        button.performClick(nil)
        XCTAssertEqual(opened.map(\.absoluteString), ["https://buymeacoffee.com/crazytan"])
        XCTAssertEqual(tips, 1)
    }
}
#else
import StoreKit
import StoreKitTest

@MainActor
private final class FakeTipSeller: TipSelling {
    var onTipCompleted: (() -> Void)?
    var offersResult: Result<[TipOffer], any Error> = .success([
        TipOffer(id: "a", name: "Small Tip", price: "$2.99"),
        TipOffer(id: "b", name: "Big Tip", price: "$9.99")
    ])
    var buyResult: Result<TipPurchaseResult, any Error> = .success(.completed)

    func offers() async throws -> [TipOffer] { try offersResult.get() }
    func buy(_ offerID: String, in window: NSWindow?) async throws -> TipPurchaseResult { try buyResult.get() }
}

@MainActor
final class TipJarTests: XCTestCase {
    private let seller = FakeTipSeller()
    private let offer = TipOffer(id: "a", name: "Small Tip", price: "$2.99")

    func testOfflineThenRetry() async {
        let jar = TipJar(seller: seller)
        let offers = seller.offersResult
        seller.offersResult = .failure(TipError.offline)
        await jar.windowOpened()
        XCTAssertEqual(jar.shelf, .unavailable("Couldn't reach the App Store. Check your internet connection."))
        seller.offersResult = offers
        await jar.load()
        XCTAssertEqual(jar.shelf, .ready((try? offers.get()) ?? []))
    }

    func testNoProductsIsNotAnEmptyRow() async {
        seller.offersResult = .success([])
        let jar = TipJar(seller: seller)
        await jar.windowOpened()
        XCTAssertEqual(jar.shelf, .unavailable("Tips aren't available right now. Please try again later."))
    }

    func testEachOutcome() async {
        let jar = TipJar(seller: seller)
        var tips = 0
        jar.onTip = { tips += 1 }

        seller.buyResult = .success(.cancelled)
        await jar.buy(offer, in: nil)
        XCTAssertEqual(jar.activity, .idle)

        seller.buyResult = .failure(TipError.offline)
        await jar.buy(offer, in: nil)
        XCTAssertEqual(
            jar.activity,
            .failed("Couldn't reach the App Store. Check your internet connection and try again.")
        )
        await jar.windowOpened()
        XCTAssertEqual(jar.activity, .idle, "an old failure is gone when the window opens again")

        seller.buyResult = .success(.pending)
        await jar.buy(offer, in: nil)
        await jar.windowOpened()
        XCTAssertEqual(jar.activity, .pending)
        XCTAssertEqual(tips, 0, "nothing was paid yet")

        // Approved later, outside the window.
        seller.onTipCompleted?()
        XCTAssertEqual(jar.activity, .thanked)
        XCTAssertEqual(tips, 1)

        seller.buyResult = .success(.completed)
        await jar.buy(offer, in: nil)
        XCTAssertEqual(jar.activity, .thanked)
        XCTAssertEqual(tips, 2)
    }

    func testWindowShowsAButtonPerTipAndTheThankYou() async throws {
        let jar = TipJar(seller: seller)
        let controller = SupportWindowController(tipJar: jar)
        let content = try XCTUnwrap(controller.window?.contentView)
        await jar.windowOpened()
        await settle { content.descendants(of: TipOfferButton.self).count == 2 }
        let buttons = content.descendants(of: TipOfferButton.self)
        XCTAssertEqual(buttons.map { $0.accessibilityLabel() }, ["Small Tip, $2.99", "Big Tip, $9.99"])

        buttons.first?.performClick(nil)
        await settle { jar.activity == .thanked && content.descendants(of: TipOfferButton.self).isEmpty }
        XCTAssertTrue(content.descendants(of: NSTextField.self).contains { $0.stringValue == "Thank you for your tip!" })
    }

    private func settle(_ condition: () -> Bool) async {
        for _ in 0..<200 where !condition() {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }
}

/// The real StoreKit code against Apple's local test store (`Tips.storekit`).
@MainActor
final class StoreKitTipSellerTests: XCTestCase {
    private var session: SKTestSession!
    /// The App Store refuses to sell without a window to ask in.
    private let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 200), styleMask: [.titled], backing: .buffered, defer: false)

    override func setUp() async throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "Tips", withExtension: "storekit"))
        session = try SKTestSession(contentsOf: url)
        session.resetToDefaultState()
        session.clearTransactions()
        session.disableDialogs = true
        session.storefront = "USA"
        session.locale = Locale(identifier: "en_US")
        window.isReleasedWhenClosed = false
        window.orderFront(nil)
    }

    override func tearDown() async throws {
        session?.clearTransactions()
        session = nil
        window.close()
    }

    private func unfinishedCount() async -> Int {
        var count = 0
        for await _ in Transaction.unfinished { count += 1 }
        return count
    }

    func testOffersAreTheThreeTipsCheapestFirst() async throws {
        let offers = try await StoreKitTipSeller().offers()
        XCTAssertEqual(offers.map(\.id), StoreKitTipSeller.productIDs)
        XCTAssertEqual(offers.map(\.name), ["Small Tip", "Nice Tip", "Big Tip"])
        XCTAssertEqual(offers.map(\.price), ["$2.99", "$4.99", "$9.99"])
    }

    func testATipGoesThroughIsFinishedAndCanBeRepeated() async throws {
        let seller = StoreKitTipSeller()
        let offers = try await seller.offers()
        let id = try XCTUnwrap(offers.first).id
        for _ in 0..<2 {
            let result = try await seller.buy(id, in: window)
            XCTAssertEqual(result, .completed)
        }
        let unfinished = await unfinishedCount()
        XCTAssertEqual(unfinished, 0)
    }

    func testAskToBuyIsPendingThenCompletes() async throws {
        session.askToBuyEnabled = true
        let seller = StoreKitTipSeller()
        let offers = try await seller.offers()
        let id = try XCTUnwrap(offers.first).id
        let completed = expectation(description: "approved later")
        completed.assertForOverFulfill = false
        seller.onTipCompleted = { completed.fulfill() }

        let result = try await seller.buy(id, in: window)
        XCTAssertEqual(result, .pending)
        let transaction = try XCTUnwrap(session.allTransactions().first)
        try session.approveAskToBuyTransaction(identifier: transaction.identifier)
        await fulfillment(of: [completed], timeout: 10)
        let unfinished = await unfinishedCount()
        XCTAssertEqual(unfinished, 0)
    }

    func testOfflineAndCancelledPurchases() async throws {
        let seller = StoreKitTipSeller()
        let offers = try await seller.offers()
        let id = try XCTUnwrap(offers.first).id

        try await session.setSimulatedError(.generic(.networkError(URLError(.notConnectedToInternet))), forAPI: .purchase)
        do {
            _ = try await seller.buy(id, in: window)
            XCTFail("expected a failure")
        } catch {
            XCTAssertEqual(error as? TipError, .offline, String(reflecting: error))
        }

        try await session.setSimulatedError(.generic(.userCancelled), forAPI: .purchase)
        let result = try await seller.buy(id, in: window)
        XCTAssertEqual(result, .cancelled)
    }

    /// The test store reports a failed price request as an unknown system
    /// error, whatever is asked for, so the mapping is checked by itself.
    func testPricesThatCannotLoadThrow() async throws {
        try await session.setSimulatedError(.generic(.networkError(URLError(.notConnectedToInternet))), forAPI: .loadProducts)
        do {
            _ = try await StoreKitTipSeller().offers()
            XCTFail("expected a failure")
        } catch {}

        let offline = StoreKitError.networkError(URLError(.notConnectedToInternet))
        XCTAssertEqual(StoreKitTipSeller.tipError(for: offline) as? TipError, .offline)
        let notAllowed = Product.PurchaseError.purchaseNotAllowed
        XCTAssertEqual(StoreKitTipSeller.tipError(for: notAllowed) as? TipError, .notAllowed)
    }
}
#endif

private extension NSView {
    func descendants<View: NSView>(of type: View.Type) -> [View] {
        subviews.flatMap { (($0 as? View).map { [$0] } ?? []) + $0.descendants(of: type) }
    }
}
