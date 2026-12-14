# Societas

A society for owning equipment together, as a DAO, for use with [Souspli](../souspli). A group
pools USDT to buy something physical — a server for running language models privately, a brewing
kit, bread ovens and freezers, a CNC machine — keeps it in one member's custody, pays for its
running, and splits the access, the produce, or the money from selling either. Ownership is by
shares; every vote and every equipment check is a signed Souspli letter verified on chain.

**Experimental. Unaudited. Testnet only.** The design is in [docs/DESIGN.md](docs/DESIGN.md).
It is a sibling of [Suiiuris](../suiiuris), a mutual aid society built the same way.

There is a talk that explains the idea, the protocol, the contracts and each transaction of the
Sepolia run: [Societas: owning equipment together](https://claude.ai/artifact/MMhsZ4rvF95syUd8yR66wD).
Its source is in `talk/`.

Every transaction of that run, with its decoded arguments and the letters it carried, is listed in
[Societas Sepolia transactions](https://claude.ai/artifact/EXM23fK6FuYcCTsbeuTD86). Its source is
in `transactions/`.

## How it goes

1. The committee admits the first members and opens a **funding round**: so many shares at a price.
   When the round is met the shares are issued and the money is the society's capital.
2. By letter, the members release capital to one of them to **buy** the equipment. Two others
   attest that it arrived.
3. A member takes **custody** and posts a bond. Each period, other members attest by letter that
   the equipment is there and working; if it is not, the bond can be slashed and custody moved.
4. The operator declares each period's **output** in the society's own unit. Members claim units
   by share and use them, pass them on, or leave them for sale; outsiders can buy what is for sale.
5. A fee on each unit feeds an **operating fund**, from which expenses are paid by decision. If it
   runs short, the members assess themselves by share.
6. Money from sales and hire is **split by share**.

## Layout

| Path | |
|---|---|
| `src/Partnership.sol` | Members, shares, funding rounds, capital, assessments, proceeds |
| `src/Workshop.sol` | Assets, custody and bonds, equipment checks, periods and units, sales, operating fund, expenses |
| `src/Assembly.sol` | Decisions by Souspli letter: committee, share-weighted veto and majority |
| `src/lib/SouspliLetter.sol` | On-chain verification of a Souspli envelope |
| `souspli/societas-voice.html` | The Souspli letter type that is a vote |
| `souspli/works-attest.html` | The Souspli letter type that is an equipment check |
| `souspli/make-letter.ts` | Builds a signed letter of either type with Souspli's format library |
| `souspli/rebuild-letters.ts` | Rebuilds letters as Souspli bundles from envelopes relayed on chain |
| `script/Deploy.s.sol` | Deployment from a Safe |
| `script/Verify.s.sol` | Checks a live deployment's roles and wiring |
| `script/GenerateUpgradeTxData.s.sol` | Calldata for a timelocked upgrade, for the Safe |
| `script/scenario.sh` | End-to-end run against a live deployment: a brewing group |
| `souspli/letters-input.py` | Names the letters a scenario run relayed, as input for the rebuild |
| `letters/` | The 33 letters of the Sepolia run (votes and equipment checks), rebuilt as Souspli bundles |
| `talk/` | Source of the slide deck; `python3 talk/gen.py` regenerates `talk/project/` |
| `transactions/` | Source of the transactions page; `python3 transactions/gen.py` renders `index.html` from `txs.json` |

## Use

    make test                 # unit + invariant tests
    make fixtures             # rebuild the test letters (needs ../souspli installed)
    make verify-deployment    # check the Sepolia deployment

Deploy (the key only signs as owner of the Safe; see the header of `script/Deploy.s.sol`):

    COMMITTEE=0x…,0x…,0x… forge script script/Deploy.s.sol --rpc-url sepolia \
      --account <name> --password-file <file> --sender <address> --broadcast --slow

Run the scenario (four throwaway keys in `.scenario/keys.env`, which is not committed):

    RPC=<url> FUNDER="--account <name> --password-file <file>" script/scenario.sh

## Sepolia deployment

| Contract | Address |
|---|---|
| Partnership (proxy) | [`0x5c2C3695F68af486b6Cf43a1AD0aF6D6fe1DC2E2`](https://sepolia.etherscan.io/address/0x5c2C3695F68af486b6Cf43a1AD0aF6D6fe1DC2E2) |
| Workshop (proxy) | [`0x44Fd8E1d6cd88266EB2232F99b43f589eB95B207`](https://sepolia.etherscan.io/address/0x44Fd8E1d6cd88266EB2232F99b43f589eB95B207) |
| Assembly (proxy) | [`0xB47966a9819dCb3Ae9d8385A5f5caa28a95A84d8`](https://sepolia.etherscan.io/address/0xB47966a9819dCb3Ae9d8385A5f5caa28a95A84d8) |
| Timelock (1 hour) | [`0x3D37Af3f8313fc75165a517b15Ef90acd6c6D41B`](https://sepolia.etherscan.io/address/0x3D37Af3f8313fc75165a517b15Ef90acd6c6D41B) |
| Admin Safe | [`0x9eF0BdD688B53bE540fFaaAAf6e6a8f41456448a`](https://sepolia.etherscan.io/address/0x9eF0BdD688B53bE540fFaaAAf6e6a8f41456448a) |
| Partnership implementation | [`0x184dC379a300D24B61D0fdB07E510614F146B6Ca`](https://sepolia.etherscan.io/address/0x184dC379a300D24B61D0fdB07E510614F146B6Ca) |
| Workshop implementation | [`0xF4455D51502b11Dc5Cb0f4A4eAee0844ed753aCE`](https://sepolia.etherscan.io/address/0xF4455D51502b11Dc5Cb0f4A4eAee0844ed753aCE) |
| Assembly implementation | [`0x5A495E516fFb4805e189ecdF44A5b600625273Bd`](https://sepolia.etherscan.io/address/0x5A495E516fFb4805e189ecdF44A5b600625273Bd) |
| Partnership ProxyAdmin | [`0xA37782f8Ff7e8be04667c50fa13218cA10Ddd724`](https://sepolia.etherscan.io/address/0xA37782f8Ff7e8be04667c50fa13218cA10Ddd724) |
| Workshop ProxyAdmin | [`0x456921ff24C94C34A0995F6712a396B70038Df06`](https://sepolia.etherscan.io/address/0x456921ff24C94C34A0995F6712a396B70038Df06) |
| Assembly ProxyAdmin | [`0xe1F90bEfe1D70A0dc0A711CdA381EB9572E34B2F`](https://sepolia.etherscan.io/address/0xe1F90bEfe1D70A0dc0A711CdA381EB9572E34B2F) |

The source is verified on Etherscan and Sourcify. To call the contracts from Etherscan, open a
proxy's page and use the "Read as Proxy" and "Write as Proxy" tabs. The same addresses are in
`deployments/societas-11155111.json`. On Sepolia the veto window is 10 minutes and the attestation
period 15 minutes, so that a scenario can be run in one sitting; the USDT is Aave's test token.
