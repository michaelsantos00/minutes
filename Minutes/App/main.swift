import Foundation

// `Minutes --mcp` is a read-only MCP server for AI agents (see MCPServer),
// started by the agent's app with stdin/stdout as the connection. It never
// opens a window. Anything else starts the app.
MainActor.assumeIsolated {
    if CommandLine.arguments.contains("--mcp") {
        MCPServer.main()
    } else {
        MinutesApp.main()
    }
}
