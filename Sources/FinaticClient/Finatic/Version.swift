// Hand-written (not generated).

/// SDK identity. The release workflow refuses a tag that does not match `version`.
public enum FinaticSDK {
    public static let version = "0.11.0"
    public static let name = "finatic-client-swift"
    /// Sent on every request as `X-Finatic-SDK: <name>/<version>` so Finatic can
    /// see which SDK versions are in use. It carries no user data.
    public static let headerName = "X-Finatic-SDK"
    public static let headerValue = "\(name)/\(version)"
}
