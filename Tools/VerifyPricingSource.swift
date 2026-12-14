import Foundation

@main
private struct VerifyPricingSource {
    static func main() async throws {
        let catalog: PricingCatalog
        if let path = CommandLine.arguments.dropFirst().first {
            catalog = try PricingCatalog.parse(String(contentsOfFile: path, encoding: .utf8))
        } else {
            catalog = try await PricingCatalogClient.fetch()
        }
        guard let rate = catalog.rates.first(where: { $0.model == "gpt-6.3-astra" }),
              rate.inputPerMillion == 8, rate.cachedInputPerMillion == 0.4, rate.outputPerMillion == 40,
              let long = catalog.longContextRates?.first(where: { $0.model == rate.model }),
              long.inputPerMillion == 16, long.cachedInputPerMillion == 0.8, long.outputPerMillion == 60 else {
            throw PricingCatalogError.invalidDocument
        }
        print("Verified official Standard catalog: \(catalog.rates.count) models")
        print("GPT-6.3 Astra: $\(rate.inputPerMillion) input / $\(rate.cachedInputPerMillion) cached / $\(rate.outputPerMillion) output per 1M tokens")
    }
}
