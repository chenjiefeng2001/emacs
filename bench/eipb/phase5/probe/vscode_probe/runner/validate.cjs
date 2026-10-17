const assert = require("node:assert/strict");

function validate(text) {
  const cells = new Map();
  for (const line of text.trim().split(/\r?\n/)) {
    const parts = line.split("|");
    assert.equal(parts.length, 5, "wire arity");
    const [magic, subject, cell, metric, value] = parts;
    assert.equal(magic, "EIPB5");
    assert.equal(subject, "VSCODIUM");
    if (!cells.has(cell)) cells.set(cell, new Map());
    assert(!cells.get(cell).has(metric), "duplicate metric");
    cells.get(cell).set(metric, decodeURIComponent(value));
  }
  const ops = [...cells.keys()].filter(c => c.startsWith("op/"));
  assert.equal(ops.length, 9);
  let previous = 0n;
  for (let i = 1; i <= 9; i++) {
    const row = cells.get(`op/${String(i).padStart(3, "0")}`);
    assert(row, "sequence");
    assert.equal(row.get("action"), i <= 6 ? "STEADY" : i <= 8 ? "HIT_ATTEMPT" : "MISS_ATTEMPT");
    assert.equal(row.get("prefix"), i <= 6 ? "foobar".slice(0, i) : i <= 8 ? "fo" : "nov");
    for (const name of ["script_start_ns", "script_return_ns"]) assert.match(row.get(name), /^\d+$/);
    const start = BigInt(row.get("script_start_ns"));
    const end = BigInt(row.get("script_return_ns"));
    assert(start >= previous && end >= start, "monotonic clock");
    previous = end;
    for (const name of ["keypress", "request", "backend", "result", "visible"]) {
      assert.equal(row.get(`${name}_ns`), "N/A");
      assert(row.get(`${name}_reason`), "missing reason");
    }
  }
  assert.equal(cells.get("probe")?.get("result"), "DONE");
  assert.equal(cells.get("probe")?.get("gate"), "NOT_GO_MISSING_CHAIN");
  return { operations: 9, completeChains: 0 };
}

module.exports = { validate };
