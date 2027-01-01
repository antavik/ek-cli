import ArgumentParser
import Foundation

/// An app `ek-cli mcp install` can register the MCP server with: the two desktop apps, and the skill's coding agents.
public enum MCPClient: Hashable, Sendable {
    case claudeDesktop
    case lmStudio
    case agent(SkillAgent)

    /// The order results are reported in.
    public static var allCases: [MCPClient] {
        [.claudeDesktop, .lmStudio] + SkillAgent.allCases.map { .agent($0) }
    }

    /// The `--agent` spelling.
    public var name: String {
        switch self {
        case .claudeDesktop: return "claude-desktop"
        case .lmStudio: return "lm-studio"
        case .agent(let agent): return agent.rawValue
        }
    }

    public var displayName: String {
        switch self {
        case .claudeDesktop: return "Claude Desktop"
        case .lmStudio: return "LM Studio"
        case .agent(let agent): return agent.displayName
        }
    }

    /// Accepts what `ek-cli install` accepts for an agent, aliases included.
    public init?(name: String) {
        switch name.lowercased() {
        case Self.claudeDesktop.name: self = .claudeDesktop
        case Self.lmStudio.name: self = .lmStudio
        default:
            guard let agent = SkillAgent(name: name) else { return nil }
            self = .agent(agent)
        }
    }

    /// The client's own program, if configured through it. Nil is a client whose config file ek-cli edits itself.
    var program: ClientProgram? {
        switch self {
        case .agent(.claude): return .claude
        case .agent(.codex): return .codex
        case .agent(.opencode): return .opencode
        case .claudeDesktop, .lmStudio, .agent(.pi), .agent(.antigravity), .agent(.antigravityIDE): return nil
        }
    }
}

/// A client's own program; the raw value is its file name.
enum ClientProgram: String {
    case claude, codex, opencode
}

/// One `--agent` value of `ek-cli mcp install`: a specific client, or `all`.
public enum MCPClientSelection: ExpressibleByArgument, Equatable, Sendable {
    case all
    case client(MCPClient)

    public init?(argument: String) {
        if argument.lowercased() == "all" {
            self = .all
        } else if let client = MCPClient(name: argument) {
            self = .client(client)
        } else {
            return nil
        }
    }

    public static var allValueStrings: [String] {
        ["all"] + MCPClient.allCases.map(\.name)
    }

    /// Expands selections into clients, deduplicated and in `allCases` order.
    public static func resolve(_ selections: [MCPClientSelection]) -> [MCPClient] {
        if selections.contains(.all) { return MCPClient.allCases }
        return MCPClient.allCases.filter { selections.contains(.client($0)) }
    }
}
