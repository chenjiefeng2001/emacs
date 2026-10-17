const fs = require("node:fs");
const path = require("node:path");
const cp = require("node:child_process");
const os = require("node:os");
const crypto = require("node:crypto");

function exists(p) {
  return fs.existsSync(p);
}

function readJsonSafe(p) {
  try {
    return JSON.parse(fs.readFileSync(p, "utf8"));
  } catch (error) {
    if (error.code === "ENOENT") return null;
    throw error;
  }
}

function isFile(p) {
  try {
    return fs.statSync(p).isFile();
  } catch {
    return false;
  }
}

function listFiles(root) {
  const out = [];
  if (!exists(root)) return out;
  for (const e of fs.readdirSync(root, { withFileTypes: true })) {
    const p = path.join(root, e.name);
    if (e.isDirectory()) {
      for (const q of listFiles(p)) out.push(q);
    } else if (e.isFile()) {
      out.push(p);
    }
  }
  return out;
}

function mkdirp(p) {
  fs.mkdirSync(p, { recursive: true });
}

function assertNotOverwrite(p) {
  if (exists(p)) {
    const err = new Error("output path already exists: " + p);
    err.code = "EIPB5_OUTPUT_EXISTS";
    throw err;
  }
}

function uniqueRunDir(base, label) {
  let d;
  let n = 0;
  for (;;) {
    d = path.join(
      base,
      label + "-" + Date.now().toString(36) + "-" + n.toString(36) + "-" + process.pid.toString(36)
    );
    if (!exists(d)) break;
    n += 1;
  }
  mkdirp(d);
  return d;
}

function timeoutMs(v, max) {
  const cap = typeof max === "number" ? max : 60000;
  const n = Number(v);
  if (!Number.isFinite(n) || n <= 0) return cap;
  return Math.min(n, cap);
}

function cpuModel() {
  const cs = os.cpus();
  if (cs.length === 0) return "unknown";
  return cs[0].model;
}

function osName() {
  return os.platform() + " " + os.release() + " " + os.arch();
}

function gitHead(repo) {
  const dotGit = path.join(repo, ".git");
  if (!exists(dotGit)) return null;
  if (isFile(dotGit)) {
    const txt = fs.readFileSync(dotGit, "utf8");
    const m = txt.match(/^gitdir:\s*(.+)\s*$/m);
    if (!m) return null;
    return readHead(m[1]);
  }
  return readHead(dotGit);
}

function readHead(gitDir) {
  const headPath = path.join(gitDir, "HEAD");
  if (!isFile(headPath)) return null;
  const head = fs.readFileSync(headPath, "utf8").trim();
  const m = head.match(/^ref:\s*(.+)$/);
  if (!m) return head;
  const refPath = path.join(gitDir, m[1]);
  if (!isFile(refPath)) return null;
  return fs.readFileSync(refPath, "utf8").trim();
}

function sha256File(p) {
  const h = crypto.createHash("sha256");
  h.update(fs.readFileSync(p));
  return h.digest("hex");
}

function sha256Text(t) {
  const h = crypto.createHash("sha256");
  h.update(t, "utf8");
  return h.digest("hex");
}

function hashRecord(pairs) {
  const o = {};
  for (const [label, p] of pairs) {
    if (!isFile(p)) {
      o[label] = { path: p, error: "missing" };
      continue;
    }
    o[label] = { path: p, sha256: sha256File(p) };
  }
  return o;
}

function parseCli(argv, schema) {
  const s = schema || {};
  const opts = {};
  const rest = [];
  const repeat = new Set(s.repeat || []);
  for (let i = 2; i < argv.length; i += 1) {
    const a = argv[i];
    if (!a.startsWith("--")) {
      rest.push(a);
      continue;
    }
    const eq = a.indexOf("=");
    let key = eq === -1 ? a.slice(2) : a.slice(2, eq);
    let val = eq === -1 ? null : a.slice(eq + 1);
    if (val === null) {
      if (i + 1 < argv.length && !argv[i + 1].startsWith("--")) {
        val = argv[i + 1];
        i += 1;
      } else {
        val = true;
      }
    }
    if (repeat.has(key)) {
      if (!Array.isArray(opts[key])) opts[key] = [];
      opts[key].push(val);
    } else {
      opts[key] = val;
    }
  }
  return { opts, rest };
}

function nowIso() {
  return new Date().toISOString();
}

function clangdVersion(clangdPath) {
  return new Promise((resolve) => {
    let out = "";
    let settled = false;
    const done = (v) => {
      if (settled) return;
      settled = true;
      resolve(v);
    };
    try {
      const c = cp.spawn(clangdPath, ["--version"], { shell: false, stdio: ["ignore", "pipe", "ignore"] });
      c.stdout.on("data", (d) => {
        out += String(d);
      });
      c.on("error", () => done(null));
      c.on("close", () => {
        const m = out.match(/clangd version\s+(\S+)/);
        done(m ? m[1] : out.trim() || null);
      });
      setTimeout(() => {
        try {
          c.kill();
        } catch {}
        done(null);
      }, 5000).unref();
    } catch {
      done(null);
    }
  });
}

module.exports = {
  readJsonSafe,
  exists,
  isFile,
  listFiles,
  mkdirp,
  assertNotOverwrite,
  uniqueRunDir,
  timeoutMs,
  cpuModel,
  osName,
  gitHead,
  sha256File,
  sha256Text,
  hashRecord,
  parseCli,
  nowIso,
  clangdVersion,
};
