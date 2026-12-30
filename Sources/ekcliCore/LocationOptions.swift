import ArgumentParser

/// `--location` and `--geocode`, on `event add` and `event update`. Add via `@OptionGroup`. They live here, not in the
/// commands, so a test can pin that a location is never looked up unless `--geocode` asks.
public struct LocationOptions: ParsableArguments {
    @Option(name: .long, help: "Location text. It is not looked up anywhere unless --geocode is given.")
    public var location: String?

    // `--no-geocode` is still accepted, so 1.x scripts that pass it keep working.
    @Flag(
        inversion: .prefixedNo,
        help:
            "Send the --location text to Apple's geocoding service, so the event gets map coordinates. Without it the address is not sent."
    )
    public var geocode = false

    public init() {}

    public func validate() throws {
        if geocode && (location ?? "").isEmpty {
            throw ValidationError("--geocode needs --location: there is no address to look up.")
        }
    }
}
