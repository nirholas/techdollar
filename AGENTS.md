# AGENTS.md

Operating notes for AI coding agents (Claude Code, Codex, Cursor, Copilot and others) working in this repository. Everything here is derived from the files actually in the tree, so trust it over guesses, and update it when the facts change.

## What this repository is

TECHDOLLAR: a collateralized debt position protocol on Robinhood Chain. Solidity contracts (Foundry) let a user lock a tokenized equity such as NVDA, mint TECHDOLLAR against it and unlock the shares on repayment, with Dutch-auction liquidation and explicit handling of issuer halts. A viem-based SDK and a report-only-by-default keeper sit on top. Unaudited, not deployed.

- Source: https://github.com/nirholas/techdollar
- Languages: Solidity 0.8.28 (`via_ir`), TypeScript, pnpm workspace

## Repository layout

- `contracts/src/`: `TechDollar`, `VaultEngine`, `LiquidationAuction`, `PegStabilityModule`, `SavingsTechDollar`, `SherwoodPriceSource`; `contracts/test/` and `contracts/script/`
- `contracts/lib/`: vendored forge-std and solady. Do not edit.
- `packages/sdk/`: `@techdollar/sdk`; `src/abis.ts` is generated from the forge build (`pnpm abis`)
- `apps/keeper/`: `@techdollar/keeper`; decisions are pure functions in `src/planner.ts`
- `docs/`: architecture, halts, risk parameters, operating
- `plugins/techdollar/`: Claude Code plugin and skill

## Setup

```bash
pnpm install
```

## Commands

| Task | Command |
|---|---|
| contract tests (47 local plus the invariant suite in `contracts/test/invariant/`) | `cd contracts && forge test` |
| plus 4 fork tests on Robinhood Chain | `RHC_RPC_URL=https://rpc.mainnet.chain.robinhood.com forge test` (in `contracts/`) |
| regenerate ABIs after a contract change | `forge build --root contracts && pnpm abis` |
| build and test SDK and keeper | `pnpm -r build && pnpm -r test` |

Run the tests above before you consider a change finished. If a command fails on code you did not touch, say so in your report instead of silently skipping it.

## Rules specific to this repository

- Advance time in Foundry tests with `skip(n)`, never `vm.warp(block.timestamp + n)`: under `via_ir` the second such warp silently does nothing.
- Every width reduction in contracts goes through `SafeCastLib`.
- Nothing may let governance, the deployer or a keeper move a position's collateral except a liquidation that pays for it or a withdrawal by its owner. Repayment must keep working while paused, frozen or without a price.
- `docs/halts.md` has a row per halt behaviour and `contracts/test/Halt.t.sol` a test per row. Change both together.
- Do not hardcode deployed addresses. Apps read them from the deployment file the deploy script writes.

## Conventions

- `.env` files are gitignored; never commit credentials, and read configuration from environment variables.
- Commit messages follow Conventional Commits (`type(scope): summary`), matching the existing history.
- Read the surrounding code before adding to it, and match its naming, file organisation and error-handling style.
- Keep `README.md` accurate: if a change alters behaviour, commands or configuration, update the docs in the same commit.
- Do not leave TODO comments, stub functions, placeholder data or commented-out code behind. Finish what you start or leave it out.
- Small, focused commits with a subject line that describes the change, not the act of committing.

## Where to raise things

- Bugs and feature requests: https://github.com/nirholas/techdollar/issues
- Questions and ideas: https://github.com/nirholas/techdollar/discussions
- Security issues: report privately at https://github.com/nirholas/techdollar/security/advisories/new, never in a public issue.
