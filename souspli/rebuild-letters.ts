// Rebuild Souspli letters (.thing bundles) from envelopes that were relayed on chain.
//
// A letter's envelope is public in the calldata of Assembly.submitLetters or
// Workshop.submitAttestations. Its manifest is fully determined by the program and the args, so the whole letter can be put back
// together without the author's key. Each rebuilt bundle is checked two ways: the manifest must
// hash to the `man` the author signed, and Souspli's own library must admit the bundle as valid.
//
//   tsx souspli/rebuild-letters.ts <input.json> <out dir>
//
// input.json: [{ "name": "12-alice-for", "envelope": "0x…", "chain": 11155111, "society": "0x…",
//                "subject": "0x…", "stance": "for" | "veto" },                                  (a vote)
//              { "name": "…", "type": "works-attest", "envelope": "0x…", "chain": …, "society": "0x…",
//                "asset": 1, "period": 12345, "state": "ok" | "missing" | "broken" }, …]        (an attestation)
import { readFileSync, writeFileSync, mkdirSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'
import {
  admitBundle,
  decodeEnvelope,
  encodeManifest,
  fromHex,
  hash,
  jsToCbor,
  packBundle,
  parseBundle,
  toHex
} from '../../souspli/src/format/index.js'

const here = dirname(fileURLToPath(import.meta.url))
const strip = (h: string) => h.replace(/^0x/, '').toLowerCase()

const [input, outDir] = process.argv.slice(2)
if (!input || !outDir) throw new Error('usage: rebuild-letters.ts <input.json> <out dir>')
mkdirSync(outDir, { recursive: true })

const report = []
for (const l of JSON.parse(readFileSync(input, 'utf8'))) {
  const envelope = fromHex(strip(l.envelope))
  const attest = l.type === 'works-attest'
  const program = new Uint8Array(readFileSync(join(here, attest ? 'works-attest.html' : 'societas-voice.html')))
  const args = attest
    ? { asset: Number(l.asset), chain: Number(l.chain), period: Number(l.period), society: strip(l.society), state: l.state }
    : { chain: Number(l.chain), society: strip(l.society), subject: strip(l.subject), stance: l.stance }
  const manifest = encodeManifest({
    v: 1,
    prog: hash(program),
    type: attest ? 'works-attest' : 'societas-voice',
    args: jsToCbor(args),
    att: new Map()
  })
  const signedMan = toHex(decodeEnvelope(envelope).envelope.man)
  if (toHex(hash(manifest)) !== signedMan) throw new Error(`${l.name}: rebuilt manifest does not match the signed hash`)
  const bundle = packBundle({ envelope, manifest, program })
  const admitted = admitBundle(parseBundle(bundle))
  if (admitted.status !== 'valid') throw new Error(`${l.name}: Souspli does not admit it: ${JSON.stringify(admitted)}`)
  const file = `${l.name}.thing`
  writeFileSync(join(outDir, file), bundle)
  report.push({ file, id: '0x' + toHex(hash(envelope)), manifest: '0x' + toHex(manifest), status: admitted.status, bytes: bundle.length })
}
console.log(JSON.stringify(report, null, 1))
