import XCTest
@testable import MooringsCore

final class PricesTests: XCTestCase {
    private let million = Tokens(input: 1_000_000, output: 1_000_000, cacheWrite: 2_000_000, cacheRead: 1_000_000, cacheWriteHour: 1_000_000)

    func testEachKindOfTokenHasItsPrice() throws {
        // 4 + 20 + 5 for the five-minute write + 8 for the hour + 0.20 read again.
        XCTAssertEqual(try XCTUnwrap(Prices.dollars(million, rate: "claude-opus-5-6")), 37.2, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(Prices.dollars(million, rate: "claude-opus-5-6 fast")), 74.4, accuracy: 1e-9)
        XCTAssertEqual(
            try XCTUnwrap(Prices.dollars(Tokens(input: 1_000_000, output: 1_000_000, cacheRead: 1_000_000), rate: "gpt-6.2-sol long")),
            4 + 15 + 0.2, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(Prices.dollars(million, rate: "claude-haiku-5-5 long")), 0.5 + 2.5 + 0.625 + 1 + 0.05, accuracy: 1e-9)
    }

    func testLongPromptsMatterOnlyWhereTheyCostMore() {
        XCTAssertEqual(Prices.rate("gpt-6.2-sol", prompt: 272_000), "gpt-6.2-sol")
        XCTAssertEqual(Prices.rate("gpt-6.2-sol", prompt: 272_001), "gpt-6.2-sol long")
        XCTAssertEqual(Prices.rate("claude-opus-5-6", prompt: 900_000), "claude-opus-5-6")
        XCTAssertEqual(Prices.rate("claude-haiku-4-5-20251001", prompt: 1), "claude-haiku-4-5")
    }

    func testAnUnknownModelMakesTheCostPartial() {
        let cost = Prices.cost(["claude-opus-5-6": Tokens(input: 1_000_000), "new-model": Tokens(input: 5)])
        XCTAssertEqual(cost, Cost(dollars: 4, isPartial: true))
        XCTAssertFalse(Prices.cost(["new-model": Tokens()]).isPartial)
    }
}
