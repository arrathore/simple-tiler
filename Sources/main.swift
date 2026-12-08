import Foundation

/// Runtime logging is enabled by default and can be controlled with CLI switches.
let loggingEnabled = !CommandLine.arguments.dropFirst().contains("--no-logging")

func log(_ message: String) {
    guard loggingEnabled else { return }
    fputs(message.hasSuffix("\n") ? message : "\(message)\n", stderr)
}

let defaultConfigURL = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/Application Support/simple-tiler/config.toml")

/// Resolve an optional `--config PATH`, expanding `~`, or use the per-user default.
func configURL(from arguments: [String]) throws -> URL {
    if let index = arguments.firstIndex(of: "--config") {
        guard arguments.indices.contains(index + 1) else { throw ConfigError.invalidLine(0) }
        return URL(fileURLWithPath: (arguments[index + 1] as NSString).expandingTildeInPath)
    }
    return defaultConfigURL
}

func main() {
    do {
        let args = Array(CommandLine.arguments.dropFirst())
        // Default to `run` so the built executable can be launched without a subcommand.
        let command = args.first ?? "run"
        let url = try configURL(from: args)
        switch command {
        case "init":
            // Never overwrite an existing config; users may already have customized shortcuts.
            let manager = FileManager.default
            try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if manager.fileExists(atPath: url.path) {
                throw NSError(domain: "simple-tiler", code: 3, userInfo: [NSLocalizedDescriptionKey: "Config already exists at \(url.path)"])
            }
            try Configuration.sample.write(to: url, atomically: true, encoding: .utf8)
            print("Created \(url.path)")
        case "validate":
            // Parsing performs the validation and reports the first invalid or missing binding.
            let config = try Configuration(contents: String(contentsOf: url, encoding: .utf8))
            _ = config
            print("Config is valid: \(url.path)")
        case "run":
            let config = try Configuration(contents: String(contentsOf: url, encoding: .utf8))
            // `start()` runs the event loop until the user stops the process with Ctrl-C.
            try WindowTiler(configuration: config).start()
        default:
            fputs("Usage: simple-tiler [init|validate|run] [--config PATH] [--no-logging]\n", stderr)
            exit(2)
        }
    } catch {
        fputs("simple-tiler: \(error)\n", stderr)
        exit(1)
    }
}

main()
