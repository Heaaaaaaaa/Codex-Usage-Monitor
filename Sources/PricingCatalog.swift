import Foundation

enum PricingCatalogError: Error {
    case invalidDocument
    case invalidResponse
    case tooLarge
}

struct PricingCatalog: Codable {
    let rates: [ModelRate]
    let checkedAt: Date
    var longContextRates: [ModelRate]? = nil

    // Match the Standard table by column name. Cache write durations and order may change.
    static func parse(_ document: String, checkedAt: Date = Date()) throws -> PricingCatalog {
        let lines = document.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        guard let heading = lines.firstIndex(of: "### Standard pricing data"),
              lines[..<heading].contains("Prices per 1M tokens.") else { throw PricingCatalogError.invalidDocument }
        var cursor = heading + 1
        func readRow() throws -> [String] {
            while cursor < lines.count && lines[cursor].isEmpty { cursor += 1 }
            guard cursor < lines.count, lines[cursor].hasPrefix("|"), lines[cursor].hasSuffix("|") else {
                throw PricingCatalogError.invalidDocument
            }
            defer { cursor += 1 }
            return lines[cursor].dropFirst().dropLast().split(separator: "|", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
        }
        let header = try readRow()
        let separator = try readRow()
        guard Set(header).count == header.count, header.first == "Model",
              separator.count == header.count, separator.allSatisfy({ $0 == "---" }) else {
            throw PricingCatalogError.invalidDocument
        }
        func columns(_ prefix: String) throws -> (input: Int, cached: Int, output: Int) {
            guard let input = header.firstIndex(of: prefix + " input"),
                  let cached = header.firstIndex(of: prefix + " cached input"),
                  let output = header.firstIndex(of: prefix + " output") else {
                throw PricingCatalogError.invalidDocument
            }
            return (input, cached, output)
        }
        let short = try columns("Short context")
        let long = try columns("Long context")
        var rates: [ModelRate] = []
        var longRates: [ModelRate] = []
        var names = Set<String>()
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789-.")
        while cursor < lines.count && lines[cursor].hasPrefix("|") {
            let cells = try readRow()
            guard cells.count == header.count else { throw PricingCatalogError.invalidDocument }
            let model = cells[0].replacingOccurrences(of: " (<272K context length)", with: "")
            guard !model.isEmpty, model.count <= 100, model.unicodeScalars.allSatisfy(allowed.contains),
                  names.insert(model).inserted else { throw PricingCatalogError.invalidDocument }
            func rate(_ indices: (input: Int, cached: Int, output: Int)) throws -> ModelRate {
                guard let input = price(cells[indices.input]),
                      let cached = price(cells[indices.cached], allowUnavailable: true),
                      let output = price(cells[indices.output]) else { throw PricingCatalogError.invalidDocument }
                return ModelRate(model: model, inputPerMillion: input, cachedInputPerMillion: cached, outputPerMillion: output)
            }
            rates.append(try rate(short))
            if cells[long.input] != "-" || cells[long.output] != "-" || cells[long.cached] != "-" {
                longRates.append(try rate(long))
            }
        }
        guard !rates.isEmpty else { throw PricingCatalogError.invalidDocument }
        return PricingCatalog(rates: rates, checkedAt: checkedAt, longContextRates: longRates)
    }

    private static func price(_ value: String, allowUnavailable: Bool = false) -> Double? {
        if allowUnavailable && value == "-" { return 0 }
        guard value.hasPrefix("$"), let number = Double(value.dropFirst()), number.isFinite, number > 0, number <= 10_000 else { return nil }
        return number
    }

    static func mergedRates(current: [ModelRate], previous: [ModelRate], incoming: [ModelRate], overrides: Set<String> = []) -> [ModelRate] {
        func key(_ model: String) -> String { model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        let old = Dictionary(previous.map { (key($0.model), $0) }, uniquingKeysWith: { first, _ in first })
        var result = current
        for rate in incoming {
            let model = key(rate.model)
            guard !overrides.contains(model) else { continue }
            if let index = result.firstIndex(where: { key($0.model) == model }) {
                let existing = result[index]
                if existing == old[model] || (existing.inputPerMillion == 0 && existing.cachedInputPerMillion == 0 && existing.outputPerMillion == 0) {
                    result[index] = rate
                }
            } else if old[model] == nil {
                result.append(rate)
            }
        }
        return result
    }
}

private final class PricingRedirectPolicy: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

enum PricingCatalogClient {
    static let sourceURL = URL(string: "https://developers.openai.com/api/docs/pricing.md")!

    static func fetch() async throws -> PricingCatalog {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 30
        let session = URLSession(configuration: configuration, delegate: PricingRedirectPolicy(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: sourceURL)
        request.setValue("text/markdown", forHTTPHeaderField: "Accept")
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200, http.url == sourceURL else {
            throw PricingCatalogError.invalidResponse
        }
        let maximumSize = 2_000_000
        guard response.expectedContentLength <= maximumSize else { throw PricingCatalogError.tooLarge }
        var data = Data()
        for try await byte in bytes {
            guard data.count < maximumSize else { throw PricingCatalogError.tooLarge }
            data.append(byte)
        }
        guard let document = String(data: data, encoding: .utf8) else { throw PricingCatalogError.invalidDocument }
        return try PricingCatalog.parse(document)
    }
}
