#!/usr/bin/env bash
# End-to-end scenario against a live deployment (deployments/societas-<chainid>.json): a brewing
# group. Alice, Bob and Carol are members; Dave is an outsider who buys beer. Their throwaway keys
# are in .scenario/keys.env. Every vote and every equipment check is a real Souspli letter, built
# and checked by Souspli's own format library (souspli/make-letter.ts) and relayed on chain.
#
#   RPC=<url> FUNDER="--account dorami --password-file ~/.castw" script/scenario.sh
#
# FUNDER is the cast wallet option that pays the actors' gas money. Each letter relayed is also
# appended to .scenario/letters.jsonl, from which souspli/rebuild-letters.ts makes .thing files.
set -euo pipefail
cd "$(dirname "$0")/.."
: "${RPC:?set RPC}" "${FUNDER:?set FUNDER}"
set -a; . .scenario/keys.env; set +a

CHAIN=$(cast chain-id --rpc-url "$RPC")
J=deployments/societas-$CHAIN.json
jget() { python3 -c "import json;print(json.load(open('$J'))['$1'])"; }
PARTNERSHIP=$(jget partnership); WORKSHOP=$(jget workshop); ASSEMBLY=$(jget assembly); USDT=$(jget usdt)
FAUCET=0xC959483DBa39aa9E78757139af0e9a2EDEb3f42D
TSX=../souspli/node_modules/.bin/tsx
LOG=.scenario/letters.jsonl
SALT_BASE=$(date +%s)
N=0
LOCAL=0; [[ "$RPC" == *127.0.0.1* || "$RPC" == *localhost* ]] && LOCAL=1

say() { printf '\n== %s\n' "$*"; }
# Public RPC endpoints drop a request now and then: try a few times before giving up.
retry() {
  local i
  for i in 1 2 3 4 5; do
    if "$@"; then return 0; fi
    echo "   (attempt $i failed; retrying)" >&2; sleep 8
  done
  echo "giving up after 5 attempts" >&2; return 1
}
send_once() {
  local key=$1 out; shift
  out=$(cast send --rpc-url "$RPC" --private-key "$key" "$@" --json) || return 1
  echo "$out" | python3 -c "import json,sys;r=json.load(sys.stdin);assert r['status'] in ('0x1',1),r;print('   tx',r['transactionHash'],'gas',int(r['gasUsed'],16))"
}
send() { retry send_once "$@"; } # send <key> <to> <sig> [args...]
call() { retry cast call --rpc-url "$RPC" "$@"; }
num() { call "$@" | head -1 | cut -d' ' -f1; }
usd() { python3 -c "print(f'{int(\"$1\".split()[0])/1e6:.2f}')"; }
json() { python3 -c "import json,sys;print(json.load(sys.stdin)['$1'])"; }
# until <expected> <cast call args...>: public nodes can lag a block behind the one that took the tx
until_is() {
  local want=$1 i; shift
  for i in $(seq 1 30); do
    [ "$(num "$@")" = "$want" ] && return 0
    sleep 4
  done
  echo "timed out waiting for $* to be $want" >&2; return 1
}
pass_time() { # pass_time <seconds> <why>
  if [ "$LOCAL" = 1 ]; then
    cast rpc --rpc-url "$RPC" evm_increaseTime "$1" >/dev/null; cast rpc --rpc-url "$RPC" evm_mine >/dev/null
  else
    echo "   waiting $1 s $2"; sleep "$1"
  fi
}

# propose <proposer key> <kind> <abi-encoded payload>  -> decision id
propose() {
  N=$((N + 1))
  local salt; salt=$(cast to-uint256 $((SALT_BASE + N)))
  local id; id=$(call "$ASSEMBLY" "decisionId(uint8,bytes,bytes32)(bytes32)" "$2" "$3" "$salt")
  send "$1" "$ASSEMBLY" "propose(uint8,bytes,bytes32)" "$2" "$3" "$salt" >&2
  echo "$id"
}
# voice <relayer key> <decision id> <signer key> <for|veto>: write a Souspli letter, relay it
voice() {
  local letter env prog stance
  letter=$($TSX souspli/make-letter.ts --key "$3" --chain "$CHAIN" --society "$PARTNERSHIP" --subject "$2" --stance "$4" --enc)
  env=$(echo "$letter" | json envelope); prog=$(echo "$letter" | json prog)
  echo "   letter $(echo "$letter" | json id) by $(echo "$letter" | json author) says $4"
  echo "{\"type\":\"societas-voice\",\"author\":\"$(echo "$letter" | json author)\",\"envelope\":\"$env\",\"chain\":$CHAIN,\"society\":\"$PARTNERSHIP\",\"subject\":\"$2\",\"stance\":\"$4\"}" >> "$LOG"
  [ "$4" = for ] && stance=0 || stance=1
  send "$1" "$ASSEMBLY" "submitLetters(bytes32,(bytes,bytes32,uint8)[])" "$2" "[($env,$prog,$stance)]"
}
# attest <relayer key> <asset id> <signer key> <ok|missing|broken>: an equipment check, by letter
attest() {
  local letter env prog cond period
  period=$(num "$WORKSHOP" "epoch()(uint256)")
  letter=$($TSX souspli/make-letter.ts --key "$3" --chain "$CHAIN" --society "$PARTNERSHIP" --asset "$2" --period "$period" --state "$4" --enc)
  env=$(echo "$letter" | json envelope); prog=$(echo "$letter" | json prog)
  echo "   letter $(echo "$letter" | json id) by $(echo "$letter" | json author) says asset $2 is $4 (check $period)"
  echo "{\"type\":\"works-attest\",\"author\":\"$(echo "$letter" | json author)\",\"envelope\":\"$env\",\"chain\":$CHAIN,\"society\":\"$PARTNERSHIP\",\"asset\":$2,\"period\":$period,\"state\":\"$4\"}" >> "$LOG"
  case $4 in ok) cond=0 ;; missing) cond=1 ;; broken) cond=2 ;; esac
  send "$1" "$WORKSHOP" "submitAttestations(uint256,(bytes,bytes32,uint8)[])" "$2" "[($env,$prog,$cond)]"
}
# Checks are counted per attestation period. Make sure the current one has at least two minutes
# left, so a letter is not written in one period and relayed in the next.
steady_epoch() {
  local period now left
  period=$(call "$WORKSHOP" "config()(address,address,address,address,uint16,uint32,uint16,uint32)" | sed -n 6p | cut -d' ' -f1)
  now=$(cast block --rpc-url "$RPC" latest --field timestamp)
  left=$((period - now % period))
  if [ "$left" -lt 120 ]; then pass_time $((left + 15)) "for the next attestation period to begin"; fi
}
next_epoch() {
  local period now
  period=$(call "$WORKSHOP" "config()(address,address,address,address,uint16,uint32,uint16,uint32)" | sed -n 6p | cut -d' ' -f1)
  now=$(cast block --rpc-url "$RPC" latest --field timestamp)
  pass_time $((period - now % period + 15)) "for the next attestation period to begin"
}
STATES=(None Open Passed Vetoed Executed)
state() { call "$ASSEMBLY" "decision(bytes32)((uint8,uint8,uint48,uint48,uint32,uint32,uint48,uint256,uint256,bytes))" "$1" | python3 -c "
import sys,re; f=re.sub(r' \[[^\]]*\]','',sys.stdin.read()).strip('()\n').split(', ')
print('   decision', ['None','Open','Passed','Vetoed','Executed'][int(f[1])], '| committee for', f[4], '| shares for', f[7], '| shares against', f[8], 'from', f[5], 'members')"; }
# expect <decision id> <state name>: wait until the decision is in that state
expect() {
  local i want
  for i in "${!STATES[@]}"; do [ "${STATES[$i]}" = "$2" ] && want=$i; done
  for i in $(seq 1 30); do
    if [ "$(call "$ASSEMBLY" "decision(bytes32)((uint8,uint8,uint48,uint48,uint32,uint32,uint48,uint256,uint256,bytes))" "$1" | tr -d '(' | cut -d, -f2 | xargs)" = "$want" ]; then state "$1"; return 0; fi
    sleep 4
  done
  state "$1"; echo "decision $1 did not reach $2" >&2; return 1
}
# decide <kind> <payload> <first voter key> <second voter key>: two letters in favour. With
# shares issued, the two voters named hold a majority and the decision executes at once.
decide() {
  local id; id=$(propose "$3" "$1" "$2")
  voice "$3" "$id" "$3" for
  voice "$3" "$id" "$4" for
  expect "$id" Executed
}
approve() { # approve <key> <spender>
  send "$1" "$USDT" "approve(address,uint256)" "$2" "$(cast max-uint)"
}
# Stages run in order; FROM=<stage> resumes a run that stopped part-way.
STAGES="fund found buy custody brew costs assess slash"
FROM=${FROM:-fund}
stage() { [[ " ${STAGES#*"$FROM"} $FROM " == *" $1 "* ]]; }
summary() {
  local who a
  for who in ALICE BOB CAROL DAVE; do
    a=${who}_ADDR
    printf '   %-5s shares %2s | proceeds owed %8s | workshop credit %8s | wallet %8s\n' "$who" \
      "$(num "$PARTNERSHIP" "sharesOf(address)(uint256)" "${!a}")" \
      "$(usd "$(num "$PARTNERSHIP" "creditOf(address)(uint256)" "${!a}")")" \
      "$(usd "$(num "$WORKSHOP" "creditOf(address)(uint256)" "${!a}")")" \
      "$(usd "$(num "$USDT" "balanceOf(address)(uint256)" "${!a}")")"
  done
  local t; t=$(call "$PARTNERSHIP" "totals()(uint256,uint256,uint256,uint256,uint256)" | cut -d' ' -f1 | tr '\n' ' ')
  # shellcheck disable=SC2086
  set -- $t
  echo "   partnership holds $(usd "$(num "$USDT" "balanceOf(address)(uint256)" "$PARTNERSHIP")"): round escrow $(usd "$1"), capital $(usd "$2"), owed to members $(usd "$4")"
  t=$(call "$WORKSHOP" "totals()(uint256,uint256,uint256,uint256)" | cut -d' ' -f1 | tr '\n' ' ')
  # shellcheck disable=SC2086
  set -- $t
  echo "   workshop holds $(usd "$(num "$USDT" "balanceOf(address)(uint256)" "$WORKSHOP")"): operating fund $(usd "$1"), bonds $(usd "$2"), unsettled sales $(usd "$3"), credits $(usd "$4")"
}

if stage fund; then
say "Gas money and test USDT (Aave's faucet) for Alice, Bob, Carol and the outsider Dave"
: > "$LOG"
for who in ALICE BOB CAROL DAVE; do
  a=${who}_ADDR
  if [ "$(cast balance --rpc-url "$RPC" "${!a}")" = 0 ]; then
    # shellcheck disable=SC2086
    retry cast send --rpc-url "$RPC" $FUNDER "${!a}" --value 0.004ether --json >/dev/null
  fi
  if [ "$(num "$USDT" "balanceOf(address)(uint256)" "${!a}")" = 0 ]; then
    # shellcheck disable=SC2086
    retry cast send --rpc-url "$RPC" $FUNDER "$FAUCET" "mint(address,address,uint256)" "$USDT" "${!a}" 2000000000 --json >/dev/null
  fi
  echo "   $who ${!a}"
done

fi
if stage found; then
say "Founding: the committee admits three members and opens a round of 30 shares at 100 USDT"
echo "   (no shares exist yet, so these four decisions rest on the committee and wait out the veto window)"
DEADLINE=$(($(cast block --rpc-url "$RPC" latest --field timestamp) + 86400))
IDS=()
for a in "$ALICE_ADDR" "$BOB_ADDR" "$CAROL_ADDR"; do
  IDS+=("$(propose "$ALICE_KEY" 0 "$(cast abi-encode "f(address,bytes)" "$a" 0x)")")
done
IDS+=("$(propose "$ALICE_KEY" 4 "$(cast abi-encode "f(uint256,uint256,uint64,bytes32)" 3000000000 100000000 "$DEADLINE" "$(cast keccak "letter: a 50-litre brewing kit, fermenters and a bottling line")")")")
for id in "${IDS[@]}"; do
  voice "$ALICE_KEY" "$id" "$ALICE_KEY" for
  voice "$ALICE_KEY" "$id" "$BOB_KEY" for
  expect "$id" Passed
done
WINDOW=$(call "$ASSEMBLY" "config()(address,address,address,uint32,uint16,uint16)" | sed -n 4p | cut -d' ' -f1)
pass_time $((WINDOW + 30)) "for the veto window"
for id in "${IDS[@]}"; do send "$BOB_KEY" "$ASSEMBLY" "execute(bytes32)" "$id"; done
until_is 1 "$PARTNERSHIP" "roundCount()(uint256)"
say "Alice subscribes 15 shares, Bob 10, Carol 5. The round is met and the shares are issued."
for k in "$ALICE_KEY" "$BOB_KEY" "$CAROL_KEY"; do approve "$k" "$PARTNERSHIP"; done
send "$ALICE_KEY" "$PARTNERSHIP" "subscribe(uint256)" 15
send "$BOB_KEY" "$PARTNERSHIP" "subscribe(uint256)" 10
send "$CAROL_KEY" "$PARTNERSHIP" "subscribe(uint256)" 5
until_is 30 "$PARTNERSHIP" "totalShares()(uint256)"
summary

fi
if stage buy; then
say "Purchase: by letter, the members release 2000 USDT of capital to Bob to buy the kit"
decide 5 "$(cast abi-encode "f(address,uint256,bytes32)" "$BOB_ADDR" 2000000000 "$(cast keccak "letter: the kit, as quoted by the supplier")")" "$ALICE_KEY" "$BOB_KEY"
until_is 1 "$WORKSHOP" "counts()(uint256,uint256,uint256)"
echo "   Bob's shares locked until others confirm the kit arrived: $(num "$PARTNERSHIP" "shareLocked(address)(bool)" "$BOB_ADDR")"
send "$BOB_KEY" "$PARTNERSHIP" "collect()"
send "$BOB_KEY" "$WORKSHOP" "recordPurchase(uint256,bytes32)" 1 "$(cast keccak "letter: Bob's receipt from the supplier")"
say "Alice and Carol go and look, and each writes a letter saying the kit is there and working"
steady_epoch
attest "$ALICE_KEY" 1 "$ALICE_KEY" ok
attest "$ALICE_KEY" 1 "$CAROL_KEY" ok
until_is false "$PARTNERSHIP" "shareLocked(address)(bool)" "$BOB_ADDR"
echo "   Bob's shares locked: false"

fi
if stage custody; then
say "Custody: the members name Bob custodian and operator. He posts a bond of 10% of the cost."
decide 8 "$(cast abi-encode "f(uint256,address)" 1 "$BOB_ADDR")" "$ALICE_KEY" "$CAROL_KEY"
approve "$BOB_KEY" "$WORKSHOP"
send "$BOB_KEY" "$WORKSHOP" "acceptCustody(uint256)" 1
decide 3 "$(cast abi-encode "f(address)" "$BOB_ADDR")" "$ALICE_KEY" "$CAROL_KEY"
until_is 200000000 "$WORKSHOP" "bondOf(uint256,address)(uint256)" 1 "$BOB_ADDR"
echo "   Bob's bond: $(usd "$(num "$WORKSHOP" "bondOf(uint256,address)(uint256)" 1 "$BOB_ADDR")")"
summary

fi
if stage brew; then
say "First brew: Bob declares 60 bottles, 1 USDT a bottle to cover costs, 3 USDT to outsiders"
send "$BOB_KEY" "$WORKSHOP" "declareOutput(uint256,uint256,uint256,uint256,bytes32)" 1 60 1000000 3000000 "$(cast keccak "letter: brew log, batch 1, a pale ale")"
until_is 1 "$WORKSHOP" "counts()(uint256,uint256,uint256)" # still one asset
for k in "$ALICE_KEY" "$CAROL_KEY"; do approve "$k" "$WORKSHOP"; done
approve "$DAVE_KEY" "$WORKSHOP"
say "Each member claims bottles by share: Alice 30, Bob 20, Carol 10"
send "$ALICE_KEY" "$WORKSHOP" "claimUnits(uint256)" 1
send "$BOB_KEY" "$WORKSHOP" "claimUnits(uint256)" 1
send "$CAROL_KEY" "$WORKSHOP" "claimUnits(uint256)" 1
say "Alice takes 12 bottles home, gives 6 to Carol, and leaves 12 for sale. Bob takes his 20."
send "$ALICE_KEY" "$WORKSHOP" "use(uint256,uint256)" 1 12
send "$ALICE_KEY" "$WORKSHOP" "transferUnits(uint256,address,uint256)" 1 "$CAROL_ADDR" 6
send "$ALICE_KEY" "$WORKSHOP" "release(uint256,uint256)" 1 12
send "$BOB_KEY" "$WORKSHOP" "use(uint256,uint256)" 1 20
say "Carol takes the 6 she was given and leaves her own 10 for sale"
send "$CAROL_KEY" "$WORKSHOP" "use(uint256,uint256)" 1 6
send "$CAROL_KEY" "$WORKSHOP" "release(uint256,uint256)" 1 10
say "Dave, an outsider, buys 10 bottles for 30 USDT and picks them up"
send "$DAVE_KEY" "$WORKSHOP" "buy(uint256,uint256)" 1 10
send "$DAVE_KEY" "$WORKSHOP" "redeem(uint256,uint256)" 1 10
say "The 20 USDT above cost is shared by Alice and Carol, 12 to 10, as they released the bottles"
send "$ALICE_KEY" "$WORKSHOP" "settleSale(uint256,address)" 1 "$ALICE_ADDR"
send "$ALICE_KEY" "$WORKSHOP" "settleSale(uint256,address)" 1 "$CAROL_ADDR"
summary

fi
if stage costs; then
say "Running costs: Bob claims 40 USDT for malt and hops. Alice and Carol approve by letter."
send "$BOB_KEY" "$WORKSHOP" "claimExpense(uint256,bytes32)" 40000000 "$(cast keccak "letter: receipt for malt, hops and yeast")"
decide 6 "$(cast abi-encode "f(uint256)" 1)" "$ALICE_KEY" "$CAROL_KEY"
say "Carol claims 30 USDT for a sofa for the brewery. Alice and Bob veto it by letter."
send "$CAROL_KEY" "$WORKSHOP" "claimExpense(uint256,bytes32)" 30000000 "$(cast keccak "letter: receipt for a sofa")"
D=$(propose "$CAROL_KEY" 6 "$(cast abi-encode "f(uint256)" 2)")
voice "$CAROL_KEY" "$D" "$CAROL_KEY" for
voice "$ALICE_KEY" "$D" "$ALICE_KEY" veto
voice "$ALICE_KEY" "$D" "$BOB_KEY" veto
expect "$D" Vetoed
summary

fi
if stage assess; then
say "The fund is short for the next batch: the members assess 1 USDT a share, due in a day"
DUE=$(($(cast block --rpc-url "$RPC" latest --field timestamp) + 86400))
decide 7 "$(cast abi-encode "f(uint256,uint64)" 1000000 "$DUE")" "$ALICE_KEY" "$BOB_KEY"
until_is 15000000 "$PARTNERSHIP" "outstanding(address)(uint256)" "$ALICE_ADDR"
send "$ALICE_KEY" "$PARTNERSHIP" "payAssessments()"
send "$BOB_KEY" "$PARTNERSHIP" "payAssessments()"
say "Dave pays the society 60 USDT to hire the kit for a day. It is split by share: 30, 20, 10."
approve "$DAVE_KEY" "$PARTNERSHIP"
send "$DAVE_KEY" "$PARTNERSHIP" "payIn(uint256,bytes32)" 60000000 "$(cast keccak "letter: hire of the kit for a private brew day")"
say "Everyone collects. Carol had not paid her 5 USDT assessment: it is taken out of her 10."
send "$ALICE_KEY" "$PARTNERSHIP" "collect()"
send "$BOB_KEY" "$PARTNERSHIP" "collect()"
send "$CAROL_KEY" "$PARTNERSHIP" "collect()"
send "$ALICE_KEY" "$WORKSHOP" "collect()"
send "$BOB_KEY" "$WORKSHOP" "collect()"
send "$CAROL_KEY" "$WORKSHOP" "collect()"
summary

fi
if stage slash; then
say "Next check: Alice and Carol find a fermenter cracked, and say so by letter"
next_epoch
attest "$ALICE_KEY" 1 "$ALICE_KEY" broken
attest "$ALICE_KEY" 1 "$CAROL_KEY" broken
say "By letter, Alice and Carol take 150 USDT of Bob's bond into capital and move the kit to Carol"
decide 9 "$(cast abi-encode "f(uint256,address,uint256)" 1 "$BOB_ADDR" 150000000)" "$ALICE_KEY" "$CAROL_KEY"
decide 8 "$(cast abi-encode "f(uint256,address)" 1 "$CAROL_ADDR")" "$ALICE_KEY" "$CAROL_KEY"
send "$CAROL_KEY" "$WORKSHOP" "acceptCustody(uint256)" 1
decide 3 "$(cast abi-encode "f(address)" "$CAROL_ADDR")" "$ALICE_KEY" "$CAROL_KEY"
say "With the kit in Carol's hands, the rest of Bob's bond is returned to him by decision"
decide 9 "$(cast abi-encode "f(uint256,address,uint256)" 1 "$BOB_ADDR" 0)" "$ALICE_KEY" "$CAROL_KEY"
until_is 50000000 "$WORKSHOP" "creditOf(address)(uint256)" "$BOB_ADDR"
send "$BOB_KEY" "$WORKSHOP" "collect()"

fi
say "Final state"
call "$WORKSHOP" "asset(uint256)((bytes32,bytes32,uint256,address,address,address,address,uint64,uint8,bool,bool))" 1 | python3 -c "
import sys,re; f=re.sub(r' \[[^\]]*\]','',sys.stdin.read()).strip('()\n').split(', ')
print('   asset 1: cost', int(f[2])/1e6, '| custodian', f[4], '|', ['None','Ordered','Received','Held'][int(f[8])], '| flagged', f[9])"
echo "   Carol's bond: $(usd "$(num "$WORKSHOP" "bondOf(uint256,address)(uint256)" 1 "$CAROL_ADDR")")  Bob's bond: $(usd "$(num "$WORKSHOP" "bondOf(uint256,address)(uint256)" 1 "$BOB_ADDR")")"
summary
