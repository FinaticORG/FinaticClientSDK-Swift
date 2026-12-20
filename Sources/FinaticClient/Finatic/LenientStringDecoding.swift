import Foundation

// Decimal and open-enum fields (quantity, price, commission, market value, status, asset type...)
// are typed `String` in the generated models: the curated spec collapses the API's
// `anyOf [decimal string, number]` and `anyOf [enum, string]` unions to string
// (sdk-tooling.json `collapse_scalar_unions`). The API may send those values as JSON numbers,
// which `JSONDecoder` refuses for a `String`. These overloads shadow the standard ones for every
// model decoded in this module (the synthesized `init(from:)` picks them up) and read a JSON
// number as its decimal text, so money keeps its digits and never passes through `Double`.
// A JSON boolean or object in a string field still fails, as before.
extension KeyedDecodingContainer {
    func decode(_ type: String.Type, forKey key: Key) throws -> String {
        try decode(LenientString.self, forKey: key).value
    }

    func decodeIfPresent(_ type: String.Type, forKey key: Key) throws -> String? {
        try decodeIfPresent(LenientString.self, forKey: key)?.value
    }
}

/// A JSON string, or a JSON number read as its decimal text.
struct LenientString: Decodable {
    let value: String

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let text = try? container.decode(String.self) {
            value = text
            return
        }
        if let number = try? container.decode(Decimal.self) {
            value = NSDecimalNumber(decimal: number).stringValue
            return
        }
        throw DecodingError.typeMismatch(
            String.self,
            DecodingError.Context(
                codingPath: decoder.codingPath,
                debugDescription: "Expected a string or a number."
            )
        )
    }
}
