import * as vscode from "vscode";
import * as fs from "node:fs";
import * as path from "node:path";

export function activate(context: vscode.ExtensionContext): void {
  const marker = process.env.EIPB5_ACTIVATION_MARKER;
  if (marker) {
    fs.writeFileSync(marker, JSON.stringify({ event: "activate-entered", pid: process.pid,
      version: vscode.version, extensionPath: context.extensionPath }) + "\n", { flag: "wx" });
  }
  context.subscriptions.push(vscode.commands.registerCommand("eipb5.runProbe", async () => {
    const output = process.env.EIPB5_OUT;
    const workspace = process.env.EIPB5_WORKSPACE;
    if (!output || !workspace) throw new Error("MISSING_RUN_PATHS");
    const editor = vscode.window.activeTextEditor;
    const expected = path.resolve(workspace, "probe.cpp");
    const identity = (p: string) => {
      const resolved = fs.realpathSync.native(p);
      return process.platform === "win32" ? resolved.toLowerCase() : resolved;
    };
    if (!editor || editor.document.uri.scheme !== "file" ||
        identity(editor.document.uri.fsPath) !== identity(expected)) {
      throw new Error("SCRATCH_EDITOR_REQUIRED");
    }
    const fd = fs.openSync(output, "wx");
    const emit = (cell: string, metric: string, value: string) => {
      fs.writeSync(fd, `EIPB5|VSCODIUM|${cell}|${metric}|${encodeURIComponent(value)}\n`);
    };
    let count = 0;
    try {
      emit("meta", "app", vscode.env.appName);
      emit("meta", "version", vscode.version);
      emit("meta", "clock", "process.hrtime.bigint; extension-host only");
      emit("meta", "backend_ready", "UNKNOWN");
      emit("meta", "cache", "UNKNOWN");
      const doc = editor.document;
      const start = doc.positionAt(doc.getText().length);
      let prefix = "";
      const setPrefix = async (text: string) => {
        const end = new vscode.Position(start.line, start.character + prefix.length);
        if (!await editor.edit(b => b.replace(new vscode.Range(start, end), text))) {
          throw new Error("EDIT_REJECTED");
        }
        prefix = text;
        const cursor = new vscode.Position(start.line, start.character + text.length);
        editor.selection = new vscode.Selection(cursor, cursor);
        if (doc.getText(new vscode.Range(start, cursor)) !== text) throw new Error("PREFIX_MISMATCH");
      };
      const observe = async (action: string, operation: () => PromiseLike<unknown>) => {
        const cell = `op/${String(++count).padStart(3, "0")}`;
        emit(cell, "action", action);
        emit(cell, "script_start_ns", process.hrtime.bigint().toString());
        await operation();
        emit(cell, "script_return_ns", process.hrtime.bigint().toString());
        emit(cell, "prefix", prefix);
        emit(cell, "trigger", action === "STEADY" ? "editor.edit" : "editor.action.triggerSuggest");
        for (const field of ["keypress", "request", "backend", "result", "visible"]) {
          emit(cell, `${field}_ns`, "N/A");
          emit(cell, `${field}_reason`, field === "visible" ? "NO_PUBLIC_PAINT_COMMIT_EVENT" :
            field === "keypress" ? "SCRIPTED_EDIT_NOT_PHYSICAL_INPUT" : "NO_SUPPORTED_PASSIVE_BOUNDARY_IN_PROBE");
        }
      };
      for (const ch of "foobar") await observe("STEADY", () => setPrefix(prefix + ch));
      await setPrefix("fo");
      for (let i = 0; i < 2; i++) {
        await observe("HIT_ATTEMPT", () => vscode.commands.executeCommand("editor.action.triggerSuggest"));
      }
      await setPrefix("nov");
      await observe("MISS_ATTEMPT", () => vscode.commands.executeCommand("editor.action.triggerSuggest"));
      emit("probe", "result", "DONE");
      emit("probe", "gate", "NOT_GO_MISSING_CHAIN");
      return { status: "DONE", count };
    } catch (error) {
      emit("probe", "result", "ERROR");
      emit("probe", "error", error instanceof Error ? error.message : String(error));
      throw error;
    } finally {
      fs.closeSync(fd);
    }
  }));
}
