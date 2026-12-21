// Hand-written (not generated).

import Foundation

/// Connect URL options (same query rules as every Finatic SDK).
public struct FinaticPortalOptions: Sendable, Equatable {
    /// Preset theme name.
    public var theme: String?
    /// Custom theme, sent as `theme=custom&themeObject=<base64 JSON>`.
    public var customTheme: [String: JSONValue]?
    /// Only these broker ids (base64 JSON array).
    public var brokers: [String]
    /// `broker` or `exchange`.
    public var kind: String?
    /// Asset classes, AND-filtered (`asset_classes`).
    public var assetClasses: [String]
    /// Alias of `assetClasses`; merged after it, de-duplicated.
    public var assetTypes: [String]
    /// Functional capabilities, AND-filtered (`functional_capabilities`).
    public var capabilities: [String]
    /// Any of `production`, `beta`, `alpha`.
    public var stage: [String]
    /// Prefill the sign-in email.
    public var email: String?
    /// `light` or `dark`.
    public var mode: String?

    public init(theme: String? = nil, customTheme: [String: JSONValue]? = nil, brokers: [String] = [],
                kind: String? = nil, assetClasses: [String] = [], assetTypes: [String] = [], capabilities: [String] = [],
                stage: [String] = [], email: String? = nil, mode: String? = nil) {
        self.theme = theme
        self.customTheme = customTheme
        self.brokers = brokers
        self.kind = kind
        self.assetClasses = assetClasses
        self.assetTypes = assetTypes
        self.capabilities = capabilities
        self.stage = stage
        self.email = email
        self.mode = mode
    }

    /// Apply `options` to a portal URL returned by the API.
    public static func buildURL(_ portalURL: String, options: FinaticPortalOptions) throws -> URL {
        guard var components = URLComponents(string: portalURL),
              components.scheme != nil, components.host?.isEmpty == false else {
            throw FinaticError.invalidPortalURL("(redacted: the portal URL is a secret)")
        }
        var items: [(String, String)] = (components.queryItems ?? []).map { ($0.name, $0.value ?? "") }
        func set(_ name: String, _ value: String) {
            items.removeAll { $0.0 == name }
            items.append((name, value))
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        if let custom = options.customTheme {
            set("theme", "custom")
            set("themeObject", ((try? encoder.encode(custom)) ?? Data()).base64EncodedString())
        } else if let theme = options.theme, !theme.isEmpty {
            set("theme", theme)
        }
        if !options.brokers.isEmpty {
            set("brokers", ((try? encoder.encode(options.brokers)) ?? Data()).base64EncodedString())
        }
        if let kind = options.kind, !kind.isEmpty { set("type", kind) }
        let classes = dedupe(options.assetClasses + options.assetTypes)
        if !classes.isEmpty { set("asset_classes", classes.joined(separator: ",")) }
        let caps = dedupe(options.capabilities)
        if !caps.isEmpty { set("functional_capabilities", caps.joined(separator: ",")) }
        if !options.stage.isEmpty { set("stage", options.stage.joined(separator: ",")) }
        if let email = options.email, !email.isEmpty { set("email", email) }
        if let mode = options.mode, !mode.isEmpty { set("mode", mode) }

        // Percent-encode strictly ('+', '/', '=' included) so base64 values survive.
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let encode = { (s: String) in s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s }
        components.percentEncodedQuery = items.isEmpty ? nil : items.map { "\(encode($0.0))=\(encode($0.1))" }.joined(separator: "&")
        guard let url = components.url else { throw FinaticError.invalidPortalURL("(redacted: the portal URL is a secret)") }
        return url
    }

    private static func dedupe(_ values: [String]) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for value in values {
            let cleaned = value.trimmingCharacters(in: .whitespaces)
            if !cleaned.isEmpty, seen.insert(cleaned).inserted { out.append(cleaned) }
        }
        return out
    }
}
