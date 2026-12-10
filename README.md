# TECHDOLLAR

**Lock NVDA. Mint TECHDOLLAR. Keep the NVDA.**

TECHDOLLAR is a collateralized debt position (CDP) protocol on Robinhood Chain: Solidity contracts, a TypeScript SDK and a keeper that let you lock a tokenized equity such as NVDA, mint a dollar against it, and unlock the shares when you repay. It is unaudited and not deployed (see [Status](#status)).

MakerDAO proved you can build a dollar onchain: lock ETH, mint DAI, repay, unlock. TECHDOLLAR
applies the same machine to Robinhood's tokenized real-world assets. Dollar liquidity against your
equities, without selling them, without a broker, and without giving up the upside.

Maker proved it with crypto collateral. Robinhood Chain lets it be proved with the world's assets.

```
deposit   ──→  lock a tokenized equity in a vault only you can withdraw from
mint      ──→  draw TECHDOLLAR against it, inside a ratio and a ceiling
repay     ──→  burn the dollars, unlock the shares, keep every dollar the shares gained
liquidate ──→  if you fall below the line, a public Dutch auction retires your debt
```

## The part that is not MakerDAO

A Robinhood equity can be **halted by its issuer**, and while it is, every transfer reverts. That
means liquidation is not slow or expensive, it is impossible: the seizure is the transaction that
reverts. A keeper with unlimited capital and a 100% discount cannot act, for an interval nobody can
bound in advance.

No mainnet collateral has ever had that property, so three mechanisms price it:

- **A halt buffer** on every collateral, on top of the liquidation ratio. NVDA at 150% + 25% means
  $17,000 of collateral supports $9,714 rather than $11,333. The difference is the price of an
  option the issuer holds and the borrower sold.
- **Flagging.** Any keeper can mark a position unsafe the moment before a halt and is paid a share
  of the penalty when it is finally liquidated. A halt is not an escape from the penalty, and
  keepers are paid to watch rather than only to act.
- **Ceilings sized to on-chain depth**, not to conviction. A debt ceiling is 15% of measured pool
  liquidity, because what a liquidator could actually sell on this chain is the only thing that
  makes a liquidation solvent.

[docs/halts.md](docs/halts.md) has the full table of what works and what does not during a halt.
Every row of it is a test.

## What is in here

```
contracts/          Foundry. Six contracts, 51 tests, four of them against live Robinhood Chain
  src/VaultEngine.sol          the CDP: ratios, ceilings, per-second fees, flagging, liquidation
  src/LiquidationAuction.sol   a falling-price auction that burns the dollars it raises
  src/PegStabilityModule.sol   USDG in and out, one for one, so the peg is arbitrageable on day one
  src/SavingsTechDollar.sol    sTECHD, paid only out of fees the protocol actually collected
  src/SherwoodPriceSource.sol  the adapter onto the only equity oracle this chain has
packages/sdk/       @techdollar/sdk: positions, health, liquidation prices, auctions, halt state
apps/keeper/        flags, liquidates, bids, and knows to do none of those during a halt
docs/               architecture, halts, risk parameters, operating
```

## Run it

```bash
pnpm install
cd contracts && forge test                                  # 47 local tests plus a stateful invariant suite
RHC_RPC_URL=https://rpc.mainnet.chain.robinhood.com forge test   # plus 4 against the live chain
cd .. && pnpm abis && pnpm -r build && pnpm -r test
```

The fork tests are the ones worth reading. They check that the deployed NVDA token still looks the
way this protocol assumes (18 decimals, a `uiMultiplier` of 1e18, a readable halt surface), run a
full borrow and repay against it at the real pool price, and run a **complete liquidation**: a real
seizure moving real NVDA into the auction, a bidder taking it as the price decays, and the leftover
shares going back to the borrower. Mocks cannot prove that path, because the thing being proved is
the token's own transfer behaviour. If Robinhood upgrades the beacon behind all 254 equities, these
go red.

## Design decisions worth arguing with

**The manager of a vault is its owner, and nobody else can move the collateral.** There is no
instruction anywhere that lets governance, the deployer, or a keeper take a position's collateral
except through a liquidation that pays for it or a withdrawal by its owner.

**Repayment always works.** Not while paused, not while frozen, not while the oracle is dark:
always. A borrower whose collateral has been halted by its issuer still has one lever, and it is the
one that reduces risk.

**An unusable price is not a licence to liquidate.** The engine refuses to seize a position it
cannot value, and says which of the ten price statuses stopped it. An oracle outage that liquidated
the book would be a far worse failure than one that paused it.

**Bad debt is visible.** There is no MKR-style debt auction that dilutes a token to paper over a
loss. Shortfalls net against the surplus buffer and whatever remains sits on the books as `badDebt`
for anyone to read.

## Status

Unaudited and deployed nowhere. `deployments/` is empty for exactly that reason, and every app reads
its addresses from a file the deploy script writes rather than from a constant nobody can verify.

Related work on the same chain: [Sherwood](https://github.com/nirholas/sherwood) (the equity oracle
and halt-aware lending this depends on), [Quiver](https://github.com/nirholas/quiver) (intent-based
swaps), [Loxley](https://github.com/nirholas/loxley) (x402 payments).

## FAQ

### What is TECHDOLLAR?

A dollar-denominated ERC-20 (`TechDollar.sol`, with permit) that only the protocol's contracts can mint and burn. You mint it by locking a tokenized equity in `VaultEngine.sol`, inside a collateral ratio and a per-collateral debt ceiling, and you burn it to repay and unlock the shares. A fully reserved USDG peg module and a savings token (sTECHD, ERC-4626) sit alongside.

### Is it live? Can I use it on mainnet?

No. It is unaudited and deployed nowhere; `deployments/` is empty and every app reads addresses from a file the deploy script writes. The fork tests do run against the live Robinhood Chain (chain id 4663) to check the real NVDA token's behaviour.

### What happens if the issuer halts the collateral token?

While a Robinhood equity token is paused every transfer reverts, so liquidation cannot happen. The protocol charges a halt buffer on top of the liquidation ratio, pays keepers to flag positions before a halt, and sizes debt ceilings to measured on-chain liquidity. Repayment always works during a halt, and the keeper only watches until it lifts. Every row of the behaviour table in [docs/halts.md](docs/halts.md) is a test.

### How does liquidation work?

A position that falls below its ratio is seized by `VaultEngine` and sold in `LiquidationAuction`, a falling-price Dutch auction that burns the TECHDOLLAR it raises and returns leftover collateral to the borrower. The engine refuses to liquidate any position it cannot price and reports which of the ten `PriceStatus` values stopped it.

### Where does the price come from?

`SherwoodPriceSource.sol` adapts the Sherwood oracle on Robinhood Chain to a two-function `IPriceSource` interface. Any feed that answers those two questions can replace it.

### How do I run the tests?

`pnpm install`, then `cd contracts && forge test` for the 47 local tests and the stateful invariant suite in `contracts/test/invariant/` (seven protocol-wide invariants over 256 random runs of 500 calls each: every dollar backed by debt or recognised bad debt, collateral conserved, the peg module fully reserved, flags and dust consistent). Setting `RHC_RPC_URL=https://rpc.mainnet.chain.robinhood.com` adds the 4 fork tests. `pnpm abis && pnpm -r build && pnpm -r test` builds and tests the SDK and keeper. You need [Foundry](https://getfoundry.sh) installed.

### How do I read a position from code?

`new TechDollarClient(deployment).position(collateralAddress, borrower)` from `@techdollar/sdk` returns debt, health factor, liquidation price, halt state and price status. See [packages/sdk/README.md](packages/sdk/README.md).

### What license is it under?

MIT is declared in the SDK and keeper manifests and in every contract's SPDX header. The repository has no root `LICENSE` file, and `plugins/techdollar/` ships its own Apache-2.0 `LICENSE`.

## Star History

[![Star History Chart](https://api.star-history.com/svg?repos=nirholas/techdollar&type=Date)](https://www.star-history.com/#nirholas/techdollar&Date)

<!-- nirholas:watermark -->

---

<p align="center">
  Built by <a href="https://github.com/nirholas"><b>nirholas</b></a> · <a href="https://x.com/nichxbt">@nichxbt</a> · <a href="https://github.com/nirholas">github.com/nirholas</a>
</p>

<!-- /nirholas:watermark -->
