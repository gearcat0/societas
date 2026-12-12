#!/usr/bin/env bash
# Regenerates test/fixtures/letters.json: letters built and admitted by Souspli's own format
# library, which the Solidity verifier must then accept byte for byte.
set -euo pipefail
cd "$(dirname "$0")/.."
TSX=../souspli/node_modules/.bin/tsx
K1=0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80
K2=0x59c6995e998f97a5a0044966f0945389dc9e86dae88c7a8412f4603b6b78690d
SOC=0x00000000000000000000000000000000000050c1
SUB=0x1111111111111111111111111111111111111111111111111111111111111111
mk() { $TSX souspli/make-letter.ts --chain 31337 --society $SOC --created 1800000000 "$@"; }
{
  echo '{'
  echo '"chain": 31337, "society": "'$SOC'", "subject": "'$SUB'", "asset": 7, "period": 694444,'
  echo '"plain": '"$(mk --key $K1 --subject $SUB --stance for)"','
  echo '"enc": '"$(mk --key $K2 --subject $SUB --stance veto --enc)"','
  echo '"chained": '"$(mk --key $K1 --subject $SUB --stance for --enc --path societas/voice)"','
  echo '"attestOk": '"$(mk --key $K1 --asset 7 --period 694444 --state ok)"','
  echo '"attestMissing": '"$(mk --key $K2 --asset 7 --period 694444 --state missing --enc)"','
  echo '"attestBroken": '"$(mk --key $K1 --asset 7 --period 694444 --state broken)"','
  # Souspli's own conformance vector for an eth-eip191 envelope.
  echo '"conformance": '"$(python3 -c "import json;v=json.load(open('../souspli/src/conformance/vectors/envelopes.json'))[0];print(json.dumps({'envelope':'0x'+v['hex'],'author':'0x'+v['expect']['authorKeyHex']}))")"
  echo '}'
} > test/fixtures/letters.json
