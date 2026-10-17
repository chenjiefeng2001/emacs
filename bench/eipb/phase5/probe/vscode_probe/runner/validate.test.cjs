const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const { validate } = require("./validate.cjs");
const U = require("./fscli.cjs");
const L = require("./launch.cjs");
const artifact = path.resolve(__dirname, "../../run-verified-02/artifacts/trace.eipb");
const trace = fs.readFileSync(artifact, "utf8");

test("archived real trace has nine operations but no complete chain", () => {
  assert.deepEqual(validate(trace), { operations: 9, completeChains: 0 });
});
test("duplicate metrics rejected", () => {
  assert.throws(() => validate(trace + trace.split("\n")[0] + "\n"), /duplicate/);
});
test("missing reason rejected", () => {
  assert.throws(() => validate(trace.split("\n").filter(l => !l.includes("|visible_reason|")).join("\n")), /missing reason/);
});
test("missing operations rejected", () => {
  assert.throws(() => validate(trace.split("\n").filter(l => !l.includes("|op/009|")).join("\n")));
});
test("same prefix mislabeled novel rejected", () => {
  assert.throws(() => validate(trace.replace("|op/009|prefix|nov", "|op/009|prefix|fo")));
});
test("negative or non-numeric clock rejected", () => {
  assert.throws(() => validate(trace.replace(/\|script_start_ns\|\d+/, "|script_start_ns|-1")));
});
test("N/A is not a fabricated numeric boundary", () => {
  assert.throws(() => validate(trace.replace("|visible_ns|N%2FA", "|visible_ns|0")));
});
test("helper exports and timeout cap", () => {
  assert.equal(U.timeoutMs(120000), 60000);
  assert.equal(U.readJsonSafe(path.join(__dirname, "nonexistent-fixture.json")), null);
  assert.equal(typeof L.launch, "function");
  assert.equal(typeof L.killTree, "function");
});
