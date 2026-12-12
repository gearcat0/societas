// Builds a signed `societas-voice` (a vote) or `works-attest` (an attestation) letter with
// Souspli's own format library, checks it with Souspli's own verifier, and prints what the
// Assembly or Workshop contract needs to count it.
//
// Run with Souspli's tsx (see the Makefile):
//   ../souspli/node_modules/.bin/tsx souspli/make-letter.ts --key <32-byte hex> --chain 11155111 \
//     --society 0x… --subject 0x… --stance for|veto                     (a vote)
//     --society 0x… --asset 1 --period 12345 --state ok|missing|broken  (an attestation)
//     [--created <unix seconds>] [--enc] [--path <text>] [--out letter.thing]
//
// --enc adds an encryption key binding to the author, as letters from the Souspli app carry.
import { readFileSync, writeFileSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { secp256k1 } from '../../souspli/node_modules/@noble/curves/secp256k1.js'
import { keccak_256 } from '../../souspli/node_modules/@noble/hashes/sha3.js'
import { admitBundle, buildBundle, hash, jsToCbor, parseBundle, type Signer } from '../../souspli/src/format/index.js'

const here = dirname(fileURLToPath(import.meta.url))
const hex = (b: Uint8Array): string => Buffer.from(b).toString('hex')
const unhex = (s: string): Uint8Array => new Uint8Array(Buffer.from(s.replace(/^0x/, ''), 'hex'))
const utf8 = (s: string): Uint8Array => new TextEncoder().encode(s)

function ethAddress(priv: Uint8Array): Uint8Array {
  const uncompressed = secp256k1.Point.fromBytes(secp256k1.getPublicKey(priv, true)).toBytes(false)
  return keccak_256(uncompressed.subarray(1)).subarray(12)
}

/** EIP-191 personal_sign, the construction Souspli's keyring uses. */
function ethSigner(priv: Uint8Array): Signer {
  return {
    scheme: 'eth-eip191',
    pubkey: ethAddress(priv),
    async sign(signingInput) {
      const prefix = utf8(`\x19Ethereum Signed Message:\n${signingInput.length}`)
      const msg = new Uint8Array(prefix.length + signingInput.length)
      msg.set(prefix, 0)
      msg.set(signingInput, prefix.length)
      const recd = secp256k1.sign(keccak_256(msg), priv, { prehash: false, format: 'recovered' })
      const out = new Uint8Array(65)
      out.set(recd.subarray(1, 65), 0)
      out[64] = recd[0]! + 27
      return out
    }
  }
}

function arg(name: string): string | undefined {
  const i = process.argv.indexOf(`--${name}`)
  return i < 0 ? undefined : (process.argv[i + 1] ?? '')
}
function need(name: string): string {
  const v = arg(name)
  if (!v) throw new Error(`missing --${name}`)
  return v
}

async function main(): Promise<void> {
  const priv = unhex(need('key'))
  const society = hex(unhex(need('society')))
  if (society.length !== 40) throw new Error('bad --society length')
  const chain = Number(need('chain'))

  let type: string
  let file: string
  let args: Record<string, unknown>
  let word: string
  if (arg('state') !== undefined) {
    const state = need('state')
    if (state !== 'ok' && state !== 'missing' && state !== 'broken') throw new Error('--state must be ok, missing or broken')
    type = 'works-attest'
    file = 'works-attest.html'
    args = { asset: Number(need('asset')), chain, period: Number(need('period')), society, state }
    word = state
  } else {
    const stance = need('stance')
    if (stance !== 'for' && stance !== 'veto') throw new Error('--stance must be for or veto')
    const subject = hex(unhex(need('subject')))
    if (subject.length !== 64) throw new Error('bad --subject length')
    type = 'societas-voice'
    file = 'societas-voice.html'
    args = { chain, society, subject, stance }
    word = stance
  }

  const program = new Uint8Array(readFileSync(join(here, file)))
  const signer = ethSigner(priv)
  const created = arg('created')
  const bundle = await buildBundle(signer, {
    program,
    type,
    args: jsToCbor(args),
    ...(created ? { created: Number(created) } : {}),
    ...(arg('path') ? { path: arg('path')!, seq: 1 } : {}),
    ...(process.argv.includes('--enc') ? { enc: { e: 'nostr-x-only', ek: secp256k1.getPublicKey(priv, true).subarray(1) } } : {})
  })

  const source = parseBundle(bundle)
  const admitted = admitBundle(source)
  if (admitted.status !== 'valid') throw new Error(`Souspli does not admit this letter: ${JSON.stringify(admitted)}`)

  const out = arg('out')
  if (out) writeFileSync(out, bundle)
  console.log(
    JSON.stringify({
      author: '0x' + hex(signer.pubkey),
      type,
      prog: '0x' + hex(hash(program)),
      word,
      envelope: '0x' + hex(source.envelope),
      id: '0x' + hex(hash(source.envelope))
    })
  )
}

main().catch((e) => {
  console.error(e)
  process.exit(1)
})
