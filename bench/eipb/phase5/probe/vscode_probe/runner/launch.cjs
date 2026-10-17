const fs = require("node:fs");
const path = require("node:path");
const os = require("node:os");
const { spawn } = require("node:child_process");

const CODIUM_EXE = "C:\\Program Files\\VSCodium\\VSCodium.exe";
const CLANGD_EXE = "C:\\Program Files\\LLVM\\bin\\clangd.exe";
const CLANGD_EXT_ID = "llvm-vs-code-extensions.vscode-clangd";
const PROBE_CPP =
  "int foo(int x) { return x + 1; }\n" +
  "int foobar(int y) { return y; }\n" +
  "int novel(int z) { return z; }\n" +
  "int main() { return 0; }\n";

function scratchRoot() {
  const fromEnv = process.env.EIPB5_TEMP_ROOT;
  if (fromEnv && fromEnv.trim() !== "") return fromEnv;
  const pre = path.join(os.homedir(), "AppData", "Local", "Temp", "opencode");
  if (fs.existsSync(pre)) return pre;
  return path.join(os.tmpdir(), "opencode");
}

function uniqueScratchDir(base) {
  let d;
  let n = 0;
  for (;;) {
    d = path.join(
      base,
      "eipb5-scratch-" + Date.now().toString(36) + "-" + n.toString(36) + "-" + process.pid.toString(36)
    );
    if (!fs.existsSync(d)) break;
    n += 1;
  }
  fs.mkdirSync(d, { recursive: true });
  return d;
}

function buildScratch(base) {
  const user = path.join(base, "user");
  const extensions = path.join(base, "extensions");
  const workspace = path.join(base, "workspace");
  const artifacts = path.join(base, "artifacts");
  fs.mkdirSync(path.join(user, "User"), { recursive: true });
  fs.mkdirSync(extensions, { recursive: true });
  fs.mkdirSync(workspace, { recursive: true });
  fs.mkdirSync(artifacts, { recursive: true });
  return { base, user, extensions, workspace, artifacts };
}

function writeProbeCpp(workspace) {
  fs.writeFileSync(path.join(workspace, "probe.cpp"), PROBE_CPP, "utf8");
}

function writeSettings(userDir, clangdPath) {
  const p = clangdPath || CLANGD_EXE;
  const settings = {
    "clangd.path": p,
    "clangd.checkUpdates": false,
    "update.mode": "none",
    "extensions.autoUpdate": false,
    "extensions.autoCheckUpdates": false,
    "telemetry.telemetryLevel": "off",
  };
  fs.writeFileSync(
    path.join(userDir, "User", "settings.json"),
    JSON.stringify(settings, null, 2) + "\n",
    "utf8"
  );
  return settings;
}

function buildArgs(opts) {
  const a = [];
  a.push("--user-data-dir=" + opts.user);
  a.push("--extensions-dir=" + opts.extensions);
  for (const d of opts.devExtensions) {
    a.push("--extensionDevelopmentPath=" + d);
  }
  a.push("--extensionTestsPath=" + opts.testsPath);
  a.push("--disable-workspace-trust");
  a.push(opts.workspace);
  return a;
}

function launch(opts) {
  const args = buildArgs(opts);
  const child = spawn(CODIUM_EXE, args, {
    detached: false,
    shell: false,
    windowsHide: false,
    stdio: ["ignore", "pipe", "pipe"],
    env: { ...process.env, ...opts.env },
  });
  child.argv = [CODIUM_EXE].concat(args);
  return child;
}

function killTree(pid) {
  return new Promise((resolve) => {
    const c = spawn("taskkill", ["/PID", String(pid), "/T", "/F"], {
      detached: false,
      shell: false,
      stdio: "ignore",
    });
    c.on("error", () => resolve(false));
    c.on("close", (code) => resolve(code === 0));
  });
}

module.exports = {
  CODIUM_EXE,
  CLANGD_EXE,
  CLANGD_EXT_ID,
  PROBE_CPP,
  scratchRoot,
  uniqueScratchDir,
  buildScratch,
  writeProbeCpp,
  writeSettings,
  buildArgs,
  launch,
  killTree,
};
