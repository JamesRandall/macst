// Connects VS Code's debugger to MacST: macst-mcp, inside the app,
// is the debug adapter. With --attach it opens the app, and debugs the ST
// in its window.

const vscode = require("vscode");
const { execFile } = require("child_process");
const fs = require("fs");
const path = require("path");

const bundleID = "com.accidentalfish.macst";

function findServer() {
  const set = vscode.workspace.getConfiguration("macst").get("server");
  if (set) return Promise.resolve(set);
  return new Promise((resolve, reject) => {
    execFile("mdfind", [`kMDItemCFBundleIdentifier == "${bundleID}"`], (error, out) => {
      const apps = ["/Applications/MacST.app", ...(out || "").split("\n").filter(Boolean)];
      const found = apps.map((a) => path.join(a, "Contents/MacOS/macst-mcp")).find((p) => fs.existsSync(p));
      if (found) resolve(found);
      else reject(new Error("MacST isn't installed. Put it in Applications, or set macst.server to where macst-mcp is."));
    });
  });
}

function activate(context) {
  context.subscriptions.push(
    vscode.debug.registerDebugAdapterDescriptorFactory("macst", {
      async createDebugAdapterDescriptor(session) {
        const hidden = session.configuration.request === "launch" && session.configuration.window === false;
        return new vscode.DebugAdapterExecutable(await findServer(), hidden ? ["--dap"] : ["--dap", "--attach"]);
      },
    }),
    vscode.debug.registerDebugConfigurationProvider("macst", {
      resolveDebugConfiguration(folder, config) {
        // F5 with no launch.json, on a source file or program.
        const file = vscode.window.activeTextEditor && vscode.window.activeTextEditor.document.fileName;
        if (!config.type && !config.request && file && /\.(asm|s|i|68k)$/i.test(file)) {
          return { type: "macst", request: "launch", name: "Run on MacST", program: file };
        }
        return config;
      },
    })
  );
}

module.exports = { activate, deactivate() {} };
