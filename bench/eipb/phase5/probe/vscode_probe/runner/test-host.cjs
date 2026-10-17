const fs = require("node:fs");
const path = require("node:path");
const { validate } = require("./validate.cjs");

async function run() {
  const vscode = require("vscode");
  const out = process.env.EIPB5_RUNNER_OUT;
  if (!out) throw new Error("MISSING_RUNNER_PATH");
  try {
    const workspace = process.env.EIPB5_WORKSPACE;
    if (!workspace) throw new Error("MISSING_WORKSPACE");
    const doc = await vscode.workspace.openTextDocument(vscode.Uri.file(path.join(workspace, "probe.cpp")));
    await vscode.window.showTextDocument(doc, { preview: false });
    const clangd = vscode.extensions.getExtension("llvm-vs-code-extensions.vscode-clangd");
    if (!clangd) throw new Error("CLANGD_EXTENSION_MISSING");
    await clangd.activate();
    const extension = vscode.extensions.getExtension("eipb.eipb5-probe");
    if (!extension) throw new Error("PROBE_EXTENSION_MISSING");
    await extension.activate();
    const result = await vscode.commands.executeCommand("eipb5.runProbe");
    if (result?.status !== "DONE" || result.count !== 9) throw new Error("COMMAND_RESULT_INVALID");
    const summary = validate(fs.readFileSync(process.env.EIPB5_OUT, "utf8"));
    const marker = JSON.parse(fs.readFileSync(process.env.EIPB5_ACTIVATION_MARKER, "utf8"));
    if (marker.event !== "activate-entered") throw new Error("ACTIVATION_MARKER_INVALID");
    fs.writeFileSync(out, JSON.stringify({ status: "PASS", gate: "NOT_GO_MISSING_CHAIN", summary,
      editorVersion: vscode.version, clangdExtensionVersion: clangd.packageJSON.version,
      clangdActive: clangd.isActive, backendReady: "UNKNOWN", pid: process.pid }, null, 2) + "\n", { flag: "wx" });
  } catch (error) {
    if (!fs.existsSync(out)) fs.writeFileSync(out, JSON.stringify({ status: "BLOCKED",
      error: String(error.message) }) + "\n", { flag: "wx" });
    throw error;
  }
}

module.exports = { run };
