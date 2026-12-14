# Societas — design

A society for a group that pools money to **buy and run physical equipment or supplies**, and then
splits the access, the produce, or the money from selling either. A private server for running
language models, a brewing kit, bread ovens and freezers, a CNC machine: what is owned is a thing
that sits somewhere, in one member's keeping, and costs money to run.

It is a sibling of [Suiiuris](../../suiiuris), a mutual aid society, and keeps its machinery:
votes are signed [Souspli](../../souspli) letters checked on chain, the contracts are upgradeable
behind a timelock that a Safe proposes to and the members can veto, and the money is USDT.

**Experimental. Unaudited. Sepolia only.**

## Contracts

| Contract | Holds |
|---|---|
| `Partnership` | Members, shares, funding rounds, capital, assessments, proceeds split by share, wind-up |
| `Workshop` | Asset register, custody and bonds, equipment checks, periods and units, sales, operating fund, expenses |
| `Assembly` | Decisions by letter: committee threshold, share-weighted veto and majority |
| `SocietyTimelock` | OpenZeppelin `TimelockController`; the only admin of the three above |
| `lib/SouspliLetter` | Verification of a Souspli envelope and the two letter types' manifests |

The money is split over two contracts to stay under the 24 KB code limit. Each holds exactly the
sum of its own buckets, which is what the invariant test checks:

- Partnership: open-round subscriptions + capital + proceeds not yet settled + proceeds owed to members
- Workshop: operating fund + bonds + sale money not yet settled + credits owed

## Who controls what

| Power | Held by |
|---|---|
| Upgrades, parameters, allowed letter programs, unpause | Timelock (1 day; 1 hour on Sepolia), proposed and executed by the Safe |
| Cancel a pending timelock operation | The members, by veto letters (`CancelTimelockOp`) |
| Pause | The Safe |
| Everything a society decides (below) | The Assembly, by letters |

No key holds a role. The deploying key only signs as owner of the Safe, which creates every
contract itself; `script/Verify.s.sol` checks this against the live deployment.

## Shares

Ownership is by contribution. The society opens a **funding round** by decision: a target, a share
price, a deadline and the hash of a letter saying what the money is for. Members `subscribe(n)`
and pay `n × price`. When the target is met the shares are issued and the money becomes
**capital**; if the deadline passes first, each subscriber takes a `refund`. Nothing is issued for
a round that falls short.

Shares are an internal ledger, not a token. They move only between admitted members
(`transferShares`), and every balance is checkpointed by block, so that:

- a vote weighs the shares its author held in the block before the decision was proposed — moving
  shares afterwards does not let them vote twice;
- a period's units and an assessment follow the shares held when it was declared or levied.

Admission is by decision. An eligibility verifier can be plugged in (`IEligibilityVerifier`); none
is set by default. An expelled member keeps their shares and their proceeds but has no vote and
may not claim units.

## Buying equipment

`Purchase` is a decision naming a buyer, an amount and the hash of a letter describing the asset.
On execution the capital is credited to the buyer, who collects it, buys the thing off chain and
files `recordPurchase(asset, receiptLetter)`. From the decision until two *other* members attest
that the asset exists, the buyer's shares are locked.

## Custody

Equipment is always in somebody's keeping. `MoveCustody` names a member; they take it on with
`acceptCustody`, which posts a **bond** — `bondBps` of the asset's cost (10% by default).

Time is cut into attestation periods (30 days by default). In each, at least `attestQuorum`
members other than the custodian (two by default) must say the equipment is there and working.
They say so with a letter, the second Souspli type, `works-attest`:

    { asset, chain, period, society, state: "ok" | "missing" | "broken" }

Anybody may relay such a letter; the Workshop rebuilds the manifest from the asset, the current
period and the claimed state, and accepts the letter only if its author signed exactly that. One
letter per member per period.

- A quorum of "ok" keeps the asset in good standing.
- A quorum of "missing" or "broken" **flags** it. A whole period with no quorum of "ok" makes it
  **overdue**.
- Only when an asset is flagged or overdue can a `SettleBond` decision slash the custodian's bond.
  What is slashed becomes capital. The decision spends the flag, whether it slashes or not.
- A custodian's bond comes back when the next custodian has accepted and been attested "ok", or
  by a `SettleBond` decision once they no longer hold the asset.
- A custodian who hands over while the asset is flagged or overdue is **marked**. A marked bond
  does not come back by attestation, and can be slashed after the handover; only a `SettleBond`
  decision settles it. A custodian who hands over in good standing cannot be slashed for what
  the successor does.
- Periods are counted from an anchor, so changing the length of the period does not renumber
  them: the current period keeps its number and starts afresh at the new length.

## Periods, units and proceeds

The operator (a member named by `SetOperator`) declares what an asset produced:
`declareOutput(asset, units, unitFee, salePrice, letter)`. A unit is whatever the society deals
in — a bottle, a loaf, an hour of the machine, a million tokens.

Units are allotted by share, `units × shares / totalShares`, using the shares held in the block
before the declaration. A member claims theirs within the claim window, and may then:

- `use` them — pays `unitFee` per unit into the **operating fund**; the operator honours the event;
- `transferUnits` to anybody;
- `release` them for sale.

Anybody, member or not, may `buy` released units at `salePrice`. Of what they pay, `unitFee` per
unit goes to the operating fund and the rest to the members who released units in that period, in
proportion to the units each released. Bought units are prepaid and are taken up with `redeem`.

Units nobody claimed in time, and what is left over from rounding, are released for sale on the
society's own account by `sweep`; that money is split by share.

Money that is not tied to units — hiring the equipment out, selling an asset — is paid to the
Partnership with `payIn(amount, memoLetter)` and split by share. Members take what they are owed
with `collect`.

## Running costs

Use and sales feed the operating fund. A member who paid for something claims it with
`claimExpense(amount, receiptLetter)`; it is paid from the fund by an `ApproveExpense` decision,
and not at all if the members veto it or the fund is short.

When the fund is short the society levies an **assessment** by decision: so much per share, due
by a date, paid into the operating fund. A member who has not paid:

- cannot move shares;
- has the amount taken out of their proceeds when they `collect`;
- once the date has passed, is in arrears and cannot claim units;
- past a further grace period (14 days), can have shares cancelled at par to cover it (`forfeit`).

`WindUp` ends the society: no more rounds or periods. What is left of the capital, and with
`closeOut` of the operating fund, is split by share; bonds are returned by `SettleBond`.

## Decisions

Every decision is proposed on chain and carried by letters of the `societas-voice` type:

    { chain, society, subject: <decision id>, stance: "for" | "veto" }

| Kind | Does |
|---|---|
| `Admit`, `Expel` | Membership |
| `SetCommittee` | Names the committee and its threshold; shareholders only |
| `SetOperator` | Names the member who declares output |
| `OpenRound` | Opens a funding round |
| `Purchase` | Releases capital to a buyer for an asset |
| `ApproveExpense` | Pays a claimed expense from the operating fund |
| `Assess` | Levies an amount per share |
| `MoveCustody` | Names the next custodian of an asset |
| `SettleBond` | Slashes and/or returns a custodian's bond |
| `WindUp` | Ends the society |
| `CancelTimelockOp` | Cancels a pending upgrade or parameter change; passes on veto letters alone |

A decision passes in one of two ways:

- **Majority.** Letters in favour from members holding more than half of all shares execute it at
  once.
- **Committee.** Letters from `threshold` committee members (two of three by default) pass it. It
  can be executed once the **veto window** has run, unless in that time it is vetoed: letters of
  veto from at least two members who together hold at least 20% of the shares.

Before any shares exist only the committee route is open, which is how a society admits its first
members and opens its first round. A veto can still be overridden by a majority.

A decision lives for 30 days from its proposal. After that it takes no more letters and cannot be
executed; the question has to be put again. A decision proposed before there were any shares
cannot be used once shares exist, because nobody would hold the weight to veto it.

In both letter types `society` is the Partnership's address, so a letter written for one society
means nothing to another. The letter programs are `souspli/societas-voice.html` and
`souspli/works-attest.html`; the contracts accept only letters whose program hash the timelock has
allowed, so changing one byte of either file means a timelocked `setProgram`.

## Parameters (defaults)

| | |
|---|---|
| Timelock delay | 1 day (1 hour on Sepolia) |
| Veto window | 1 day (10 minutes on Sepolia) |
| Veto | 20% of shares and at least 2 members |
| Committee | 2 of 3 |
| Custodian's bond | 10% of the asset's cost |
| Attestation period, quorum | 30 days (15 minutes on Sepolia), 2 members |
| Claim window for units | 7 days (10 minutes on Sepolia) |
| Grace before forfeit | 14 days |
| Members | at most 200 |
| Life of a decision | 30 days (fixed) |

The timelock can change most of these, within bounds the contracts enforce: veto window 5 minutes
to 30 days, veto share at most 50%, veto head count at most 10, attestation period 10 minutes to
366 days, attestation quorum at most 10, claim window 5 minutes to 90 days, grace before forfeit
1 to 365 days.

While the Workshop is paused nobody can claim units, so `sweep` is refused too, and stays refused
for one claim window after the pause is lifted.

## Differences from the first plan

- There is no cap below which the committee alone approves an expense. Every expense is an
  ordinary decision.
- Unclaimed and left-over units are sold for the society by `sweep`, rather than being paid out
  directly.
- A forfeited assessment is written off against cancelled shares; it is not paid into the
  operating fund.
- One decision, `SettleBond`, both slashes and returns a bond.
- Admission needs only the decision; the eligibility verifier is an optional address on the
  Partnership rather than a contract of its own.
- Expenses, like assets and periods, are numbered from 1.

## Known limits

- **The chain cannot see the equipment.** An attestation is a member's word. What stands behind it
  is the custodian's bond, which is a fraction of the asset's worth: a custodian who walks off
  with the kit loses the bond and their standing, not the kit's value.
- **A unit is a promise.** `use` and `redeem` record that somebody is owed a bottle or an hour; the
  operator hands it over off chain. A dishonest operator is replaced by decision.
- **A large shareholder can decide alone.** More than half of the shares carries any decision at
  once. The veto's head count protects small holders only from the committee.
- **Buyers and custodians are trusted with money.** The buyer of an asset collects the capital
  before anything arrives; their locked shares are the only security.
- Idle capital earns nothing; it is not lent out as Suiiuris' pool is.
- Proceeds are divided with integer arithmetic, rounding down; the dust stays in the contracts.
- Letters are verified for EOA authors (EIP-191) and contract wallets (ERC-1271), which Souspli's
  own specification does not allow. This is an experiment.
- A forfeit cancels whole shares, so the last share cancelled may be worth more than the debt it covers.
- A custodian cannot resign: the bond comes back only by attestation under a successor or by decision.
- Nobody is paid to call `sweep`, `forfeit`, `settleSale`, `closeOut` or `execute`.
- Not independently audited. A self-review in December 2026 found and fixed the defects listed in
  [the review report](https://claude.ai/artifact/8JberDCFy4hg6Ym5R4byNp). Sepolia only.
