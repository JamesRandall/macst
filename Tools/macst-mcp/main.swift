import Foundation
import STAgent
import STKit

let help = """
macst-mcp: MacST for AI agents (MCP) and editors (DAP), over standard input and output.

  macst-mcp --attach        Drive the ST in the MacST window (the app must be open)
  macst-mcp                 Drive an ST of its own, without a window (a 1040STFM, until set_machine says)
  macst-mcp --dap           Be a debug adapter, for VS Code and other editors
  macst-mcp --dap --attach  …debugging in the MacST window
"""

let arguments = Array(CommandLine.arguments.dropFirst())
func fail(_ s: String) -> Never { FileHandle.standardError.write(Data((s + "\n").utf8)); exit(1) }

if arguments.contains("--help") || arguments.contains("-h") {
    print(help)
} else if arguments.contains("--attach"), arguments.contains("--dap") {
    do { try DAPRelay.run() } catch { fail(error.localizedDescription) }
} else if arguments.contains("--attach") {
    MCPServer(tools: AppConnection(), instructions: agentInstructions).run()
} else {
    do {
        setenv("ST_UTC_OFFSET", "\(TimeZone.current.secondsFromGMT())", 1)
        let machine = try HeadlessMachine(roms: AgentPaths.roms())
        if arguments.contains("--dap") {
            DAPServer(machine: machine).run()
        } else {
            MCPServer(tools: STTools(machine: machine), instructions: agentInstructions).run()
        }
    } catch { fail(error.localizedDescription) }
}
