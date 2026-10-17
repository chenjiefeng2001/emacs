const fs = require("node:fs");
const path = require("node:path");
const os = require("node:os");

const L = require("./launch.cjs");
const U = require("./fscli.cjs");
const { validate } = require("./validate.cjs");

function resolveClangdExtDir() {
  const base = path.join(os.homedir(), ".vscode-oss", "extensions");
  const dirs = fs
    .readdirSync(base, { withFileTypes: true })
    .filter((e) => e.isDirectory() && e.name.startsWith("llvm-vs-code-extensions.vscode-clangd-"))
    .map((e) => e.name)
    .sort();
  if (dirs.length === 0) {
    throw new Error("installed clangd extension not found under " + base);
  }
  return path.join(base, dirs[dirs.length - 1]);
}

function collectExtSources(extRoot) {
  const pairs = [];
  const add = (label, p) => {
    if (U.isFile(p)) pairs.push([label, p]);
  };
  add("package", path.join(extRoot, "package.json"));
  add("built-js", path.join(extRoot, "out", "extension.js"));
  for (const p of U.listFiles(path.join(extRoot, "src"))) {
    if (p.endsWith(".ts")) pairs.push(["src:" + path.basename(p, ".ts"), p]);
  }
  return pairs;
}

function killOnTimeout(child, ms) {
  return new Promise((resolve) => {
    let timedOut = false;
    const t = setTimeout(() => {
      timedOut = true;
      if (child.pid) L.killTree(child.pid);
    }, ms);
    child.on("error", () => {});
    child.on("close", () => {
      clearTimeout(t);
      resolve(timedOut);
    });
  });
}

function usage() {
  console.error(
    "usage: node run.cjs --out <resultsDir> [--timeout-ms N] [--extensionDevelopmentPath DIR ...] [--extensionTestsPath FILE] [--clangd-path FILE] [--clangd-ext-dir DIR]"
  );
}

async function main() {
  const cli = U.parseCli(process.argv, { repeat: ["extensionDevelopmentPath", "dev", "ext-dev"] });
  const opts = cli.opts;

  const out = typeof (opts.out || opts.output) === "string" ? path.resolve(opts.out || opts.output) : null;
  if (!out || typeof out !== "string") {
    usage();
    process.exit(2);
  }
  if (U.exists(out)) {
    console.error("refusing to overwrite existing output path: " + out);
    process.exit(2);
  }

  const repoRoot = path.resolve(__dirname, "..", "..", "..", "..", "..", "..");
  const defaultExtRoot = path.resolve(__dirname, "..", "extension");
  const extRoot = opts["extension-root"] || defaultExtRoot;
  const testsPath = opts.extensionTestsPath || path.join(__dirname, "test-host.cjs");
  const clangdPath = opts["clangd-path"] || L.CLANGD_EXE;
  const clangdExtDir = opts["clangd-ext-dir"] || resolveClangdExtDir();
  const timeout = U.timeoutMs(opts["timeout-ms"] || opts.timeoutMs || 60000, 60000);

  U.mkdirp(out);
  const artifacts = path.join(out, "artifacts");
  U.mkdirp(artifacts);

  const scratchBase = L.uniqueScratchDir(L.scratchRoot());
  const scratch = L.buildScratch(scratchBase);
  L.writeProbeCpp(scratch.workspace);
  L.writeSettings(scratch.user, clangdPath);

  const tracePath = path.join(artifacts, "trace.eipb");
  const activationPath = path.join(artifacts, "activation.json");
  const runnerJsonPath = path.join(artifacts, "runner.json");

  let devExtensions = [];
  for (const key of ["extensionDevelopmentPath", "dev", "ext-dev"]) {
    const v = opts[key];
    if (Array.isArray(v)) devExtensions = devExtensions.concat(v);
    else if (typeof v === "string") devExtensions.push(v);
  }
  if (fs.statSync(clangdExtDir).isDirectory()) devExtensions.push(clangdExtDir);
  devExtensions.push(extRoot);

  const child = L.launch({
    user: scratch.user,
    extensions: scratch.extensions,
    devExtensions,
    testsPath,
    workspace: scratch.workspace,
    env: {
      EIPB5_OUT: tracePath,
      EIPB5_ACTIVATION_MARKER: activationPath,
      EIPB5_RUNNER_OUT: runnerJsonPath,
      EIPB5_WORKSPACE: scratch.workspace,
    },
  });

  const stdoutPath = path.join(artifacts, "stdout.log");
  const stderrPath = path.join(artifacts, "stderr.log");
  const fds = pipeTo(child, stdoutPath, stderrPath);

  const timedOut = await killOnTimeout(child, timeout);
  const exitCode = child.exitCode === null ? -1 : child.exitCode;
  closeFds(fds);

  const runnerResult = U.readJsonSafe(runnerJsonPath);
  const traceText = U.exists(tracePath) ? fs.readFileSync(tracePath, "utf8") : null;
  let opRowCount = 0;
  let validationError = null;
  try {
    opRowCount = validate(traceText || "").operations;
  } catch (error) {
    validationError = error.message;
  }
  const pass = !timedOut && exitCode === 0 && !validationError &&
    runnerResult && runnerResult.status === "PASS" && opRowCount === 9;

  const manifest = {
    command: { argv: child.argv, cwd: repoRoot },
    os: U.osName(),
    cpu: U.cpuModel(),
    timestamp: U.nowIso(),
    gitHead: U.gitHead(repoRoot),
    vscodium: { exe: L.CODIUM_EXE, exitCode, timedOut },
    clangd: {
      path: clangdPath,
      version: await U.clangdVersion(clangdPath),
      extensionDir: clangdExtDir,
      extensionId: L.CLANGD_EXT_ID,
    },
    extension: { root: extRoot, testsPath },
    scratch,
    envKeysHard: ["EIPB5_OUT", "EIPB5_ACTIVATION_MARKER", "EIPB5_RUNNER_OUT", "EIPB5_WORKSPACE"],
    sources: U.hashRecord(
      collectExtSources(extRoot).concat([["test-host", testsPath]])
    ),
    result: {
      status: pass ? "PASS" : timedOut ? "TIMEOUT" : "BLOCKED",
      gate: pass ? "OUT-OF-SCOPE_PUBLIC_API_CHAIN" : "UNVERIFIED",
      validationError,
      runnerStatus: runnerResult ? runnerResult.status : null,
      runnerError: runnerResult && runnerResult.error ? runnerResult.error : null,
      opRowCount,
      exitCode,
      timedOut,
    },
  };

  fs.writeFileSync(path.join(out, "manifest.json"), JSON.stringify(manifest, null, 2) + "\n", "utf8");

  if (!pass) {
    console.error("EIPB5-LAUNCH-FAIL|" + manifest.result.status + "|artifacts=" + artifacts);
    process.exit(1);
  }
  console.log("EIPB5-LAUNCH-PASS|artifacts=" + artifacts);
}

function pipeTo(child, stdoutPath, stderrPath) {
  const so = fs.openSync(stdoutPath, "w");
  const se = fs.openSync(stderrPath, "w");
  child.stdout.on("data", (d) => fs.writeSync(so, d));
  child.stderr.on("data", (d) => fs.writeSync(se, d));
  return [so, se];
}

function closeFds(fds) {
  for (const fd of fds) {
    try {
      fs.closeSync(fd);
    } catch {}
  }
}

main().catch((e) => {
  console.error("EIPB5-LAUNCH-CRASH|" + String(e && e.message ? e.message : e));
  process.exit(1);
});
