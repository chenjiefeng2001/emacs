// egwalk_bun_ref.ts --- cross-check driver for section 73 (not part
// of the default bench run; requires bun + a clone of
// josephg/eg-walker-reference with `bun install` done).
//
// Usage: bun run egwalk_bun_ref.ts <ops.tsv> <nlines> <out.txt>
// TSV rows (from egwalk_xcausal.el CRDT_EXPORT):
//   agent \t seq \t type \t pos \t parentCountA \t parentCountB \t text(\n escaped)
// Section 80 format (agent-generic) also accepted:
//   agent \t seq \t type \t pos \t "A=n,B=n,..." \t text(\n escaped)
// Base text is reconstructed exactly as the Elisp bench formats it.
// Parent frontier reps are derived from the per-agent counts.

import * as egw from './src/index.ts'
import { readFileSync, writeFileSync } from 'fs'

const [tsvPath, nlinesS, outPath] = process.argv.slice(2)
const nlines = parseInt(nlinesS)
const oplog = egw.createOpLog<string>()
for (let i = 0; i < nlines; i++) {
  const text = `static int function_${String(i).padStart(3, '0')}(int a, int b) { return a * ${i + 1} + b; } /* line ${i} */\n`
  const parents = i === 0 ? [] : [['base', i - 1]]
  egw.pushOp(oplog, ['base', i], parents as any, 'ins', i, text)
}
const raw = readFileSync(tsvPath, 'utf8')
const lines = (raw.endsWith('\n') ? raw.slice(0, -1) : raw).split('\n')
for (const ln of lines) {
  if (ln === '') continue
  const parts = ln.split('\t')
  const [agent, seqS, type, posS, caS, cbS] = parts
  let textEsc = parts[6] ?? ''
  const seq = parseInt(seqS)
  const pos = parseInt(posS)
  const parents: any[] = []
  if (parts.length === 6 && parts[4].includes('=')) {
    // Section 80 agent-generic format: "A=n,B=n,..." parent counts.
    textEsc = parts[5] ?? ''
    for (const kv of parts[4].split(',')) {
      const [ag, cs] = kv.split('=')
      const c = parseInt(cs)
      if (c > 0) parents.push([ag, c - 1])
    }
  } else {
    const ca = parseInt(caS)
    const cb = parseInt(cbS)
    if (ca > 0) parents.push(['A', ca - 1])
    if (cb > 0) parents.push(['B', cb - 1])
  }
  if (parents.length === 0) parents.push(['base', nlines - 1])
  const text = textEsc.replace(/\\n/g, '\n')
  if (type === 'ins') egw.pushOp(oplog, [agent, seq], parents, 'ins', pos, text)
  else egw.pushOp(oplog, [agent, seq], parents, 'del', pos)
}
const out = egw.checkoutSimpleString(oplog)
writeFileSync(outPath, out)
console.log('bun-ref bytes:', out.length)
