#!/usr/bin/env python3
"""Builds transactions/index.html: every transaction of the Sepolia run, decoded.

    python3 transactions/gen.py --fetch   # read the transactions from Etherscan and a node into txs.json
    python3 transactions/gen.py           # render index.html from txs.json and letters/index.json

--fetch needs ETHERSCAN_API_KEY, `cast`, and the actors' addresses in .scenario/keys.env
(addresses only; keys are not read). Rendering needs only `cast`, to decode calldata.
"""
import datetime, hashlib, html, json, os, subprocess, sys, urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
RPC = os.environ.get("SEPOLIA_RPC_URL", "https://ethereum-sepolia-rpc.publicnode.com")
DEP = json.load(open(f"{ROOT}/deployments/societas-11155111.json"))
DEPLOYER = "0xe394ee57fe2f233232fed209e51b42ca63389e56"
FAUCET = "0xc959483dba39aa9e78757139af0e9a2edeb3f42d"


def cast(*a):
    return subprocess.run(["cast", *a], capture_output=True, text=True, check=True).stdout.strip()


def fetch():
    actors = {"deployer": DEPLOYER}
    for line in open(f"{ROOT}/.scenario/keys.env"):
        k, _, v = line.strip().partition("=")
        if k.endswith("_ADDR"):
            actors[k[:-5].lower()] = v.lower()
    ours = {DEP[k].lower() for k in ("partnership", "workshop", "assembly", "safe", "usdt")}
    ours |= set(actors.values()) | {FAUCET, "0x4e1dcf7ad4e460cfd30791ccc4f9c8a4f820ec67"}
    txs = []
    for who, a in actors.items():
        u = f"https://api.etherscan.io/v2/api?chainid=11155111&module=account&action=txlist&address={a}&sort=asc&apikey={os.environ['ETHERSCAN_API_KEY']}"
        for t in json.load(urllib.request.urlopen(u))["result"]:
            if t["from"].lower() != a or t["to"].lower() not in ours:
                continue
            txs.append(
                dict(h=t["hash"], who=who, frm=a, to=t["to"].lower(), input=t["input"], value=t["value"],
                     block=int(t["blockNumber"]), index=int(t["transactionIndex"]), nonce=int(t["nonce"]),
                     time=int(t["timeStamp"]), gas=int(t["gasUsed"]), price=int(t["gasPrice"]), failed=t["isError"] != "0")
            )
    # the run begins with the creation of this society's Safe
    start = min(t["block"] for t in txs if t["who"] == "deployer" and t["input"].startswith("0x1688f0b9")
                and DEP["safe"].lower()[2:] in cast("receipt", "--rpc-url", RPC, t["h"], "--json").lower())
    txs = sorted((t for t in txs if t["block"] >= start), key=lambda t: (t["block"], t["index"]))
    json.dump(dict(actors=actors, txs=txs), open(f"{HERE}/txs.json", "w"), indent=1)
    print(len(txs), "transactions")


# ── decoding ─────────────────────────────────────────────────────────────────
SIGS = [
    "createProxyWithNonce(address,bytes,uint256)",
    "execTransaction(address,uint256,bytes,uint8,uint256,uint256,uint256,address,address,bytes)",
    "mint(address,address,uint256)", "approve(address,uint256)", "propose(uint8,bytes,bytes32)",
    "submitLetters(bytes32,(bytes,bytes32,uint8)[])", "execute(bytes32)", "subscribe(uint256)", "collect()",
    "payAssessments()", "payIn(uint256,bytes32)", "recordPurchase(uint256,bytes32)",
    "submitAttestations(uint256,(bytes,bytes32,uint8)[])", "acceptCustody(uint256)",
    "declareOutput(uint256,uint256,uint256,uint256,bytes32)", "claimUnits(uint256)", "use(uint256,uint256)",
    "transferUnits(uint256,address,uint256)", "release(uint256,uint256)", "buy(uint256,uint256)",
    "redeem(uint256,uint256)", "settleSale(uint256,address)", "claimExpense(uint256,bytes32)",
]
KINDS = ["Admit", "Expel", "SetCommittee", "SetOperator", "OpenRound", "Purchase", "ApproveExpense", "Assess",
         "MoveCustody", "SettleBond", "WindUp", "CancelTimelockOp"]
CONDITIONS = ["ok", "missing", "broken"]
WORDS = {"for": "In favour", "veto": "Veto", "ok": "There and working", "missing": "Missing", "broken": "Broken"}


def decode(sig, data, calldata=True):
    out = cast(*(["decode-calldata"] if calldata else ["decode-abi", "--input"]), "--json", sig, data)
    d = json.loads(out)
    return d["data"] if isinstance(d, dict) and "data" in d else d


def cbor(b, i=0):
    ib = b[i]; mt = ib >> 5; ai = ib & 31; i += 1
    if ai < 24:
        n = ai
    else:
        ln = {24: 1, 25: 2, 26: 4, 27: 8}[ai]; n = int.from_bytes(b[i:i + ln], "big"); i += ln
    if mt == 0:
        return n, i
    if mt == 2:
        return b[i:i + n], i + n
    if mt == 3:
        return b[i:i + n].decode(), i + n
    if mt == 5:
        d = {}
        for _ in range(n):
            k, i = cbor(b, i); v, i = cbor(b, i); d[k] = v
        return d, i
    raise ValueError(mt)


def c(x):
    return f"<code>{html.escape(str(x))}</code>"


def usd(v):
    v = int(str(v).split()[0])
    if v >= 2**255:
        return "unlimited"
    return f"{v / 1e6:,.2f}".rstrip("0").rstrip(".") + " USDT"


def when(ts, date=True):
    d = datetime.datetime.fromtimestamp(ts, datetime.timezone.utc)
    return d.strftime("%-d %b %Y, %H:%M:%S UTC") if date else d.strftime("%H:%M:%S")


def render():
    data = json.load(open(f"{HERE}/txs.json"))
    actors, txs = data["actors"], data["txs"]
    rebuilt = {l["id"]: l for l in json.load(open(f"{ROOT}/letters/index.json"))}
    cap = {a: n.capitalize() for n, a in actors.items()}
    names = dict(cap)
    names.update({DEP["partnership"].lower(): "Partnership", DEP["workshop"].lower(): "Workshop",
                  DEP["assembly"].lower(): "Assembly", DEP["safe"].lower(): "Admin Safe", DEP["usdt"].lower(): "USDT",
                  DEP["timelock"].lower(): "Timelock", FAUCET: "Aave faucet",
                  "0x4e1dcf7ad4e460cfd30791ccc4f9c8a4f820ec67": "Safe proxy factory"})
    sel = {cast("sig", s): s for s in SIGS}

    def addr(a):
        a = a.lower()
        return (names[a] + " · " if a in names else "") + c(a)

    def nm(a):
        return names.get(a.lower(), a)

    created = [
        [("Timelock", "timelock"), ("Partnership implementation", "partnershipImplementation")],
        [("Workshop implementation", "workshopImplementation"), ("Assembly implementation", "assemblyImplementation")],
        [("Partnership proxy", "partnership"), ("Workshop proxy", "workshop")],
        [("Assembly proxy", "assembly")],
    ]
    about = {}  # decision id -> what it is about
    execs = 0
    rows = []
    for num, t in enumerate(txs, 1):
        inp = t["input"]; f = []; card = ""; fn = ""; desc = ""
        me = cap[t["frm"]]
        if inp == "0x":
            fn = "ETH transfer"
            eth = f"{int(t['value']) / 1e18:g} ETH"
            desc = f"Gas money for {nm(t['to'])}: {eth}"
            f = [("Call", "Plain ETH transfer, no calldata"), ("Recipient", addr(t["to"])), ("Amount", eth)]
        else:
            sig = sel[inp[:10]]; fn = sig.split("(")[0]
            d = decode(sig, inp) if len(inp) > 10 else []
            f = [("Function", c(sig)), ("Contract", addr(t["to"]))]
            on = nm(t["to"])
            if fn == "createProxyWithNonce":
                desc = "Created the 1-of-1 admin Safe through the Safe proxy factory"
                f += [("Singleton", c(d[0]) + " (SafeL2 v1.4.1)"),
                      ("Initializer", f"{(len(d[1]) - 2) // 2} bytes: Safe setup with one owner, threshold 1"),
                      ("Salt nonce", c(d[2])), ("Created", addr(DEP["safe"]))]
            elif fn == "execTransaction":
                made = created[execs]; execs += 1; fn = "Safe execTransaction"
                desc = "The Safe created the " + " and the ".join(n for n, _ in made)
                batch = bytes.fromhex(decode("multiSend(bytes)", d[2])[0][2:]); i = 0; sizes = []
                while i < len(batch):
                    ln = int.from_bytes(batch[i + 53:i + 85], "big"); body = batch[i + 85:i + 85 + ln]; i += 85 + ln
                    sizes.append((len(decode("performCreate(uint256,bytes)", "0x" + body.hex())[1]) - 2) // 2)
                f += [("Target", c(d[0]) + " (MultiSend)"), ("Operation", "delegatecall" if int(d[3]) == 1 else "call"),
                      ("Batch", f"{len(sizes)} call{'s' if len(sizes) > 1 else ''} to CreateCall.performCreate, so the Safe itself creates the contracts")]
                for (n, k), sz in zip(made, sizes):
                    f.append(("Creates", f"{n} · {c(DEP[k].lower())} · {sz:,} bytes of init code"))
                if "proxy" in made[0][0]:
                    f.append(("Also created", "Each proxy deploys its own ProxyAdmin in its constructor"))
                f.append(("Signature", "Pre-validated: the sender is the Safe owner"))
            elif fn == "mint":
                desc = f"{usd(d[2])} of test money for {nm(d[1])} from Aave's faucet"
                f += [("Token", addr(d[0])), ("Recipient", addr(d[1])), ("Amount", usd(d[2]))]
            elif fn == "approve":
                desc = f"Lets the {nm(d[0])} draw {me}'s USDT"
                f += [("Spender", addr(d[0])), ("Allowance", usd(d[1]))]
            elif fn == "propose":
                k = int(d[0]); kind = KINDS[k]; p = d[1]; f.append(("Kind", f"{kind} ({k})"))
                ph = ' <span class="ph">placeholder; no such letter was written</span>'
                if kind == "Admit":
                    m, proof = decode("f(address,bytes)", p, False)
                    what = f"Admit {nm(m)} as a member"
                    f += [("Applicant", addr(m)), ("Eligibility proof", "empty; no verifier is set" if proof == "0x" else c(proof))]
                elif kind == "OpenRound":
                    target, price, deadline, letter = decode("f(uint256,uint256,uint64,bytes32)", p, False)
                    n = int(str(target).split()[0]) // int(str(price).split()[0])
                    what = f"Open a funding round: {n} shares at {usd(price)}"
                    f += [("Target", usd(target)), ("Share price", usd(price)), ("Deadline", when(int(str(deadline).split()[0]))),
                          ("Purpose letter hash", c(letter) + ph)]
                elif kind == "Purchase":
                    buyer, amount, letter = decode("f(address,uint256,bytes32)", p, False)
                    what = f"Release {usd(amount)} of capital to {nm(buyer)} to buy the kit"
                    f += [("Buyer", addr(buyer)), ("Amount", usd(amount)), ("Description letter hash", c(letter) + ph)]
                elif kind == "MoveCustody":
                    asset, to = decode("f(uint256,address)", p, False)
                    what = f"{nm(to)} is to keep asset {asset}"
                    f += [("Asset", str(asset)), ("New custodian", addr(to))]
                elif kind == "SetOperator":
                    (op,) = decode("f(address)", p, False)
                    what = f"{nm(op)} is to be the operator"
                    f += [("Operator", addr(op))]
                elif kind == "ApproveExpense":
                    (x,) = decode("f(uint256)", p, False)
                    what = f"Pay expense {x} from the operating fund"
                    f += [("Expense", str(x))]
                elif kind == "Assess":
                    per, due = decode("f(uint256,uint64)", p, False)
                    what = f"Assess {usd(per)} a share"
                    f += [("Per share", usd(per)), ("Due by", when(int(str(due).split()[0])))]
                elif kind == "SettleBond":
                    asset, holder, slash = decode("f(uint256,address,uint256)", p, False)
                    s = int(str(slash).split()[0])
                    what = (f"Take {usd(s)} of {nm(holder)}'s bond on asset {asset} into capital" if s
                            else f"Return the rest of {nm(holder)}'s bond on asset {asset}")
                    f += [("Asset", str(asset)), ("Bond holder", addr(holder)), ("Slash", usd(s) if s else "nothing; return what is left")]
                else:
                    what = kind; f.append(("Payload", c(p)))
                f.append(("Salt", c(d[2])))
                did = cast("keccak", cast("abi-encode", "f(uint256,address,uint8,bytes,bytes32)", "11155111", DEP["assembly"], str(k), p, d[2]))
                about[did] = what; f.append(("Decision id", c(did)))
                desc = "Opens a decision: " + what[0].lower() + what[1:] if not what.startswith(tuple(cap.values())) else "Opens a decision: " + what
            elif fn == "execute":
                desc = "After the veto window, carries out the decision: " + about[d[0]]
                f.append(("Decision id", c(d[0])))
            elif fn in ("submitLetters", "submitAttestations"):
                vote = fn == "submitLetters"
                assert len(d[1]) == 1
                env, prog, st = d[1][0]; raw = bytes.fromhex(env[2:]); e, end = cbor(raw); assert end == len(raw)
                lid = "0x" + hashlib.sha256(raw).hexdigest(); r = rebuilt[lid]; assert r["status"] == "valid"
                a = e[2]; author = "0x" + a[2].hex(); who = nm(author)
                if vote:
                    word = ["for", "veto"][int(st)]; subject = d[0]; ltype = "societas-voice"
                    desc = f"Relays {'their own' if who == me else who + chr(39) + 's'} {'letter in favour' if word == 'for' else 'veto letter'}"
                    line = about[subject]
                    args = [("decision", c(subject[2:])), ("society", c(DEP["partnership"].lower())), ("chain", "11155111 (Sepolia)")]
                    fine = "One letter per member per decision, weighed by shares. Whether this signer is a member, what their shares weigh, and whether this letter has been counted, is for the society’s contract to say, not this letter."
                    extra = [("Stance", f'<span class="st {word}">{word}</span>'), ("Decision", c(subject))]
                else:
                    word = CONDITIONS[int(st)]; ltype = "works-attest"; period = r["period"]
                    desc = f"Relays {'their own' if who == me else who + chr(39) + 's'} letter: asset {d[0]} is {'there and working' if word == 'ok' else word}"
                    line = f"Asset {d[0]}, the brewing kit"
                    args = [("asset", str(d[0])), ("check", str(period)), ("society", c(DEP["partnership"].lower())), ("chain", "11155111 (Sepolia)")]
                    fine = "One letter per member per check. Whether this signer is a member, and whether this letter has been counted, is for the society’s contract to say, not this letter."
                    extra = [("State", f'<span class="st {word}">{word}</span>'), ("Asset", str(d[0])), ("Attestation period", str(period))]
                made = when(e[4])
                card = (f'<div class="letter {word}"><p class="lt">Letter · {ltype}</p><p class="word">{WORDS[word]}</p><p class="about">{html.escape(line)}</p><dl>'
                        + "".join(f"<dt>{k}</dt><dd>{v}</dd>" for k, v in args)
                        + f'</dl><p class="sig">Signed by {who}, {made}</p><p class="fine">{fine}</p></div>'
                        + f'<p class="rebuilt">Rebuilt as <code>letters/{r["name"]}.thing</code> from the envelope below. The rebuilt manifest hashes to the value {who} signed, and Souspli admits the letter as <strong>valid</strong>.</p>')
                f = [("Function", c(sig)), ("Contract", addr(t["to"])), ("Letter id", c(lid)),
                     ("Author", f"{who} · {c(author)} · scheme {c(a[1])}")] + extra + [
                     ("Letter type", f"{ltype} · program {c(prog)}"), ("Created", made), ("Manifest hash", c("0x" + e[3].hex()))]
                if 4 in a:
                    f.append(("Encryption key", f"{c(a[3])} · {c('0x' + a[4].hex())}"))
                f += [("Manifest", c(r["manifest"])), ("Signature", c("0x" + e[8][1].hex())), ("Signed envelope", c(env))]
            elif fn == "subscribe":
                n = int(str(d[0]).split()[0]); desc = f"Subscribes {n} shares and pays {usd(n * 100_000_000)}"
                f.append(("Shares", str(n)))
            elif fn == "collect":
                desc = ("Withdraws what the Partnership owes them: capital released for a purchase, or proceeds" if on == "Partnership"
                        else "Withdraws their credit at the Workshop: sale money, a paid expense or a returned bond")
                f.append(("Arguments", "none"))
            elif fn == "payAssessments":
                desc = "Pays their assessment into the operating fund"; f.append(("Arguments", "none"))
            elif fn == "payIn":
                desc = f"Pays the society {usd(d[0])}, to be split by share"
                f += [("Amount", usd(d[0])), ("Memo letter hash", c(d[1]) + ' <span class="ph">placeholder; no such letter was written</span>')]
            elif fn == "recordPurchase":
                desc = f"Files the receipt for asset {d[0]}"
                f += [("Asset", str(d[0])), ("Receipt letter hash", c(d[1]) + ' <span class="ph">placeholder; no such letter was written</span>')]
            elif fn == "acceptCustody":
                desc = f"Takes custody of asset {d[0]} and posts the bond"; f.append(("Asset", str(d[0])))
            elif fn == "declareOutput":
                desc = f"Declares a period: {d[1]} bottles, {usd(d[2])} to use, {usd(d[3])} to buy"
                f += [("Asset", str(d[0])), ("Units", str(d[1])), ("Fee per unit", usd(d[2])), ("Sale price per unit", usd(d[3])),
                      ("Output letter hash", c(d[4]) + ' <span class="ph">placeholder; no such letter was written</span>')]
            elif fn == "claimUnits":
                desc = f"Claims their bottles for period {d[0]}, by share"; f.append(("Period", str(d[0])))
            elif fn in ("use", "release", "buy", "redeem"):
                n = d[1]
                desc = {"use": f"Takes {n} bottles and pays the fee into the operating fund", "release": f"Leaves {n} bottles for sale",
                        "buy": f"Buys {n} bottles at the outside price", "redeem": f"Picks up the {n} bottles they bought"}[fn]
                f += [("Period", str(d[0])), ("Units", str(n))]
            elif fn == "transferUnits":
                desc = f"Gives {d[2]} bottles to {nm(d[1])}"
                f += [("Period", str(d[0])), ("To", addr(d[1])), ("Units", str(d[2]))]
            elif fn == "settleSale":
                desc = f"Credits {nm(d[1])} with their part of the sale money"
                f += [("Period", str(d[0])), ("Seller", addr(d[1]))]
            elif fn == "claimExpense":
                desc = f"Claims an expense of {usd(d[0])}"
                f += [("Amount", usd(d[0])), ("Receipt letter hash", c(d[1]) + ' <span class="ph">placeholder; no such letter was written</span>')]
            else:
                raise ValueError(fn)
        if t["failed"]:
            desc = "Ran out of gas and reverted: the node estimated the gas from a state one transaction behind. Nothing changed, and the script sent it again in the next row."
            card = ""
            f.insert(0, ("Status", "Reverted"))
        f += [("Block", f"{t['block']:,}"), ("Sender nonce", str(t["nonce"])), ("Transaction", c(t["h"]))]
        rows.append(dict(num=num, t=t, fn=fn, desc=desc, fields=f, card=card))

    # ── stages, by the calls that open them ──────────────────────────────────
    stages = [
        ("Deployment", "The deployer key only ever signed as owner of the Safe. It holds no role in any contract."),
        ("Funding the test accounts", "Gas money and test USDT for three members and an outsider, Dave."),
        ("Founding", "No shares exist yet, so the committee decides alone: two of three letters, then the veto window. Anyone can relay a signed letter, which is why Alice submits Bob's."),
        ("The funding round", "Shares are issued only when the last subscription meets the target."),
        ("Buying the kit", "The buyer's shares are locked until two other members attest that the kit arrived."),
        ("Custody and the operator", "The custodian posts a bond of a tenth of the kit's cost."),
        ("The first brew", "Sixty bottles, allotted by share, then used, given away, sold and bought."),
        ("Running costs", "One expense is approved and paid from the operating fund. Another is vetoed."),
        ("An assessment, and money to share", "An unpaid assessment is taken out of the member's proceeds."),
        ("A failed check", "Two letters report the kit broken. Only then can the bond be slashed and custody moved."),
    ]
    cuts = []  # index of the first row of each stage after the first

    def first(pred, after=0):
        return next(i for i, r in enumerate(rows) if i >= after and pred(r))

    cuts.append(first(lambda r: r["fn"] in ("ETH transfer", "mint")))
    cuts.append(first(lambda r: r["fn"] == "propose"))
    cuts.append(first(lambda r: r["fn"] == "approve"))
    cuts.append(first(lambda r: r["fn"] == "propose", cuts[-1]))
    cuts.append(first(lambda r: r["fn"] == "propose", first(lambda r: r["fn"] == "submitAttestations")))
    cuts.append(first(lambda r: r["fn"] == "declareOutput"))
    cuts.append(first(lambda r: r["fn"] == "claimExpense"))
    cuts.append(first(lambda r: r["fn"] == "propose" and "ssess " in r["desc"]))
    cuts.append(first(lambda r: r["fn"] == "submitAttestations", cuts[-1]))
    bounds = [0] + cuts + [len(rows)]
    assert bounds == sorted(bounds)

    def tr(r):
        t = r["t"]; n = r["num"]; who = t["who"]; kind = "letter" if r["card"] else "call"
        label = "Deployer" if who == "deployer" else who.capitalize()
        dl = "".join(f"<dt>{k}</dt><dd>{v}</dd>" for k, v in r["fields"])
        return (f'<tr{" class=\"has-letter\"" if r["card"] else ""} data-who="{who}"><td class="num">{n}</td><td class="time">{when(t["time"], False)}</td>'
                f'<td><span class="chip {who}">{label}</span></td>'
                f'<td class="fn"><button class="tog" id="tog-{n}" aria-expanded="false" aria-controls="{kind}-{n}">{r["fn"]}</button></td>'
                f'<td class="desc">{"<span class=fail>failed</span> " if t["failed"] else ""}{html.escape(r["desc"])}</td><td class="gas">{t["gas"]:,}</td>'
                f'<td class="lnk"><a href="https://sepolia.etherscan.io/tx/{t["h"]}" title="{t["h"]}">{t["h"][:10]}…</a></td></tr>'
                f'<tr class="detail" id="{kind}-{n}" hidden><td></td><td colspan="6">{r["card"]}<dl>{dl}</dl></td></tr>')

    sections = ""
    for i, (title, note) in enumerate(stages):
        part = rows[bounds[i]:bounds[i + 1]]
        sections += (f'<section data-stage><div class="sh"><span class="sn">{i + 1}</span><h2>{title}</h2><span class="cnt"><span data-count>{len(part)}</span> of {len(part)}</span></div>'
                     f'<p class="note">{html.escape(note)}</p><div class="scroll"><table><thead><tr><th>#</th><th>UTC</th><th>From</th><th>Call</th><th>What it did</th><th class="gas">Gas</th><th>Tx</th></tr></thead><tbody>'
                     + "".join(tr(r) for r in part) + "</tbody></table></div></section>\n")

    contracts = [
        ("Partnership", "Proxy; members, shares, rounds, capital, proceeds", "partnership"),
        ("Workshop", "Proxy; equipment, custody, units, operating fund", "workshop"),
        ("Assembly", "Proxy; decisions by letter", "assembly"),
        ("Timelock", "Delays admin actions by 1 day (86,400 seconds)", "timelock"),
        ("Admin Safe", "1-of-1; proposes and executes through the timelock", "safe"),
        ("Partnership implementation", "Partnership logic", "partnershipImplementation"),
        ("Workshop implementation", "Workshop logic", "workshopImplementation"),
        ("Assembly implementation", "Assembly logic", "assemblyImplementation"),
        ("Partnership ProxyAdmin", "Owned by the timelock", "partnershipProxyAdmin"),
        ("Workshop ProxyAdmin", "Owned by the timelock", "workshopProxyAdmin"),
        ("Assembly ProxyAdmin", "Owned by the timelock", "assemblyProxyAdmin"),
        ("USDT", "Aave's Sepolia test token; not ours", "usdt"),
    ]
    ctable = "".join(f'<tr><td class="cn">{n}</td><td class="desc">{html.escape(role)}</td><td class="addr"><a href="https://sepolia.etherscan.io/address/{DEP[k]}">{DEP[k]}</a></td></tr>' for n, role, k in contracts)

    total = len(txs); failed = sum(t["failed"] for t in txs); gas = sum(t["gas"] for t in txs)
    fees = sum(t["gas"] * t["price"] for t in txs) / 1e18
    t0, t1 = txs[0]["time"], txs[-1]["time"]
    day = datetime.datetime.fromtimestamp(t0, datetime.timezone.utc).strftime("%-d %B %Y")
    hm = lambda ts: datetime.datetime.fromtimestamp(ts, datetime.timezone.utc).strftime("%H:%M")
    nletters = sum(1 for r in rows if r["card"])
    assert nletters == len(rebuilt)
    order = ["deployer", "alice", "bob", "carol", "dave"]
    count = {w: sum(1 for t in txs if t["who"] == w) for w in order}
    buttons = f'<button id="f-all" data-f="all" aria-pressed="true">All {total}</button>' + "".join(
        f'\n<button id="f-{w}" data-f="{w}" aria-pressed="false">{"Deployer" if w == "deployer" else w.capitalize()} {count[w]}</button>' for w in order)
    short = lambda a: a[:10] + "…" + a[-4:]
    css = open(f"{HERE}/page.css").read() + ".fail{font:500 12px var(--mono);color:var(--alice);border:1px solid currentColor;border-radius:4px;padding:0 6px}\n".replace("--dorami:", "--deployer:").replace(".chip.dorami{color:var(--dorami)}", ".chip.deployer{color:var(--deployer)}")
    js = open(f"{HERE}/page.js").read()
    title = "Societas Sepolia transactions"
    page = f'''<!DOCTYPE html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<title>{title}</title>
<meta name="claude:search" content="A ledger of the {total} transactions sent on the Sepolia testnet to deploy and exercise the Societas contracts, a society for owning equipment together, in a scenario about a brewing group. Rows are grouped into ten stages, each with time, sender, call, a plain description, gas used and an Etherscan link. Every row expands to show the decoded call; rows that relay a signed Souspli letter, a vote or an equipment check, show the letter as a readable card. A collapsible table lists the deployed contract addresses, and buttons filter the rows by sending account. Also called a transaction log, walkthrough or audit trail.">
<link rel="stylesheet" href="https://fonts.googleapis.com/css2?family=IBM+Plex+Mono:wght@400;500&family=IBM+Plex+Sans:wght@400;500;600&family=IBM+Plex+Serif:wght@500&display=swap">
<style>{css}</style></head>
<body><main>
<header><h1>{title}</h1>
<p class="lede">Every transaction sent to deploy the society and run its end-to-end scenario on the Sepolia testnet, in order: three members found a brewing group, buy a kit, brew, sell, pay their costs and deal with a failed equipment check. Select any call to see its decoded arguments; a <code>submitLetters</code> or <code>submitAttestations</code> call shows the letter it carried, as its author would see it in Souspli. All of them took place on {day} between {hm(t0)} and {hm(t1)} UTC{", and all succeeded" if not failed else f". {failed} of them ran out of gas and reverted, because a public node estimated their gas from stale state; the script sent each again and it succeeded"}.</p></header>
<div class="facts">
<div><b>{total}</b><span>transactions</span></div>
<div><b>{failed}</b><span>failed</span></div>
<div><b>{nletters}</b><span>letters relayed</span></div>
<div><b>{len(order)}</b><span>sending accounts</span></div>
<div><b>{gas / 1e6:.1f}M</b><span>gas used</span></div>
<div><b>{fees:.6f}</b><span>ETH paid in fees</span></div>
</div>
<details class="contracts" open><summary><h2>Contract addresses</h2><span class="cnt">{len(contracts)} on Sepolia</span></summary>
<div class="scroll"><table><thead><tr><th>Contract</th><th>Role</th><th>Address</th></tr></thead><tbody>{ctable}</tbody></table></div></details>
<div class="bar" role="group" aria-label="Filter by sender"><span>Show</span>
{buttons}</div>
{sections}<footer><p>Times, senders, gas and hashes come from Etherscan's transaction list for the five accounts. The call names and the details under each row were decoded from each transaction's calldata. The {nletters} letters were rebuilt as Souspli bundles from their on-chain envelopes, without the authors' keys, and each was admitted as valid by Souspli's own library. The card shows what the letter's program displays; the line saying what a vote is about comes from the matching <code>propose</code> call, not from the letter. An envelope carries only the hash of the letter's manifest; the contract rebuilds the manifest from the chain id, the society and the decision and stance, or the asset, period and state, and checks it against that hash. The receipts, descriptions and logs referred to by hash in this run are placeholders: no such letters were written, and no kit exists.</p>
<p>Accounts: {", ".join(("Deployer" if w == "deployer" else w.capitalize()) + " " + short(actors[w]) for w in order)}. Alice, Bob and Carol are throwaway test accounts that form the committee, with a threshold of 2. Dave is an outsider.</p></footer>
</main>
<script>{js}</script></body></html>
'''
    open(f"{HERE}/index.html", "w").write(page)
    print(total, "transactions,", nletters, "letters,", [b - a for a, b in zip(bounds, bounds[1:])])


if __name__ == "__main__":
    fetch() if "--fetch" in sys.argv else render()
