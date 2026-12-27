import Foundation

/// What tokens would cost at the public API rate. With a subscription it is a measure, not a bill.
public struct Cost: Hashable, Sendable {
    public var dollars = 0.0
    /// Some of the tokens come from a model whose price is not known: the real amount is higher.
    public var isPartial = false

    public init(dollars: Double = 0, isPartial: Bool = false) { (self.dollars, self.isPartial) = (dollars, isPartial) }

    public static func + (a: Cost, b: Cost) -> Cost { Cost(dollars: a.dollars + b.dollars, isPartial: a.isPartial || b.isPartial) }
}

/// Dollars per million tokens, from platform.claude.com/docs/en/about-claude/pricing and
/// developers.openai.com/api/docs/pricing, read on 2026-12-27.
enum Prices {
    struct Price {
        var input: Double
        var output: Double
        var cacheRead: Double
        /// Prompts longer than this make the whole message dearer.
        var long: (above: Int, input: Double, output: Double)?
    }

    private static let table: [String: Price] = {
        func claude(_ input: Double, _ output: Double, _ cacheRead: Double) -> Price { Price(input: input, output: output, cacheRead: cacheRead) }
        func gpt(_ input: Double, _ output: Double, _ cacheRead: Double) -> Price {
            Price(input: input, output: output, cacheRead: cacheRead, long: (272_000, 2, 1.5))
        }
        var haiku = claude(0.1, 0.5, 0.01)
        haiku.long = (100_000, 5, 5)
        return [
            "claude-fable-5-2": claude(8, 40, 0.2), "claude-fable-5-1": claude(10, 50, 0.25), "claude-fable-5": claude(10, 50, 1),
            "claude-opus-5-6": claude(4, 20, 0.2), "claude-opus-5-5": claude(4, 20, 0.2), "claude-opus-5": claude(5, 25, 0.5),
            "claude-opus-4-8": claude(5, 25, 0.5), "claude-opus-4-7": claude(5, 25, 0.5), "claude-opus-4-6": claude(5, 25, 0.5),
            "claude-opus-4-5": claude(5, 25, 0.5), "claude-opus-4-1": claude(15, 75, 1.5), "claude-opus-4": claude(15, 75, 1.5),
            "claude-sonnet-5-6": claude(2, 10, 0.1), "claude-sonnet-5-5": claude(2, 10, 0.1), "claude-sonnet-5": claude(2, 10, 0.2),
            "claude-sonnet-4-6": claude(3, 15, 0.3), "claude-sonnet-4-5": claude(3, 15, 0.3), "claude-sonnet-4": claude(3, 15, 0.3),
            "claude-haiku-5-5": haiku, "claude-haiku-4-5": claude(1, 5, 0.1),
            "gpt-6.3-astra": gpt(8, 40, 0.4), "gpt-6.2-astra": gpt(8, 40, 0.4), "gpt-6-astra": gpt(10, 50, 1),
            "gpt-6.2-sol": gpt(2, 10, 0.1), "gpt-6.1-sol": gpt(2, 10, 0.1), "gpt-6-sol": gpt(2, 10, 0.2),
            "gpt-6.1-terra": gpt(1, 5, 0.05), "gpt-6-luna": gpt(0.1, 0.5, 0.01),
            "gpt-5.6-sol": gpt(5, 30, 0.5), "gpt-5.6-terra": gpt(2, 12, 0.2), "gpt-5.6-luna": gpt(0.2, 1.2, 0.02),
            "gpt-5.5": gpt(5, 30, 0.5), "gpt-5.4": gpt(2.5, 15, 0.25), "gpt-5.3-codex": claude(1.75, 14, 0.175)
        ]
    }()

    /// The name tokens are filed under: the model, then what changes its price.
    static func rate(_ model: String, prompt: Int, isFast: Bool = false) -> String {
        let name = model.replacingOccurrences(of: #"(-\d{8})?(\[1m\])?$"#, with: "", options: .regularExpression)
        let isLong = table[name]?.long.map { prompt > $0.above } ?? false
        return name + (isLong ? " long" : "") + (isFast ? " fast" : "")
    }

    /// Nil for a model that is not in the table: better no amount than a made-up one.
    static func dollars(_ tokens: Tokens, rate: String) -> Double? {
        let words = rate.split(separator: " ")
        guard let price = words.first.flatMap({ table[String($0)] }) else { return nil }
        let long = words.contains("long") ? price.long : nil
        // Written to the cache: a quarter dearer for five minutes, twice the price for an hour.
        let written = Double(tokens.cacheWrite - tokens.cacheWriteHour) * 1.25 + Double(tokens.cacheWriteHour) * 2
        let input = ((Double(tokens.input) + written) * price.input + Double(tokens.cacheRead) * price.cacheRead) * (long?.input ?? 1)
        return (input + Double(tokens.output) * price.output * (long?.output ?? 1)) * (words.contains("fast") ? 2 : 1) / 1e6
    }

    static func cost(_ rates: [String: Tokens]) -> Cost {
        rates.reduce(Cost()) { cost, entry in
            let dollars = dollars(entry.value, rate: entry.key)
            return cost + Cost(dollars: dollars ?? 0, isPartial: dollars == nil && entry.value != Tokens())
        }
    }
}
