# Repository Guidelines

## Scope

GnoSwap Order Protocol contains DCA and limit-order contracts for Gno.land,
including shared keeper authorization and halt controls. Read the relevant
contract and test sources before changing behavior or documenting public APIs.

`CLAUDE.md` is a relative symbolic link to this file. Keep shared instructions
here rather than maintaining a separate copy.

## Repository Layout

- `contracts/p/gnoswap/order/`: versioned domain types, interfaces, and helpers.
- `contracts/r/gnoswap/order/`: DCA/limit proxies and implementations, keeper, halt.
- `tests/scenario/`: DCA and limit-order filetests.
- `tests/integration/testdata/`: txtar tests with real node transactions.
- `docs/`: source-backed DCA and limit-order module guides, separate from setup.
- `Makefile`: dependency setup, test runners, formatting, and linting.
- `gnowork.toml`: local Gno workspace configuration.
- `misc/bootstrap/bootstrap.sh`: dependency checkouts and Gno CLI build.
- `misc/setup/setup.py`: dependency reset and package/test linking.
- `misc/ide/setup.py`: IDE-only GNOROOT and editor settings.
- `misc/scenario/run.sh`: individual scenario filetest runner.
- `misc/integration/run.sh`: in-process Gno.land txtar test runner.
- `misc/logrun/logrun.sh`: terminal output and saved test logs.

Package targets discover modules from `gnomod.toml`; do not maintain a separate
hard-coded package list. Shared interfaces live in pure packages, while proxies
own persistent storage and custody.

## Development Workflow

Use [CONTRIBUTING.md](CONTRIBUTING.md) for prerequisites, setup, dependency
versions, IDE configuration, test commands, and log options. Keep developer-facing
instructions there instead of duplicating them in the README or this file.

Run commands from the repository root. Check `make help` for available targets,
then choose verification that exercises the changed path.

## Toolchain Safety

- `make setup` runs `git reset --hard` and `git clean -fdx` on the dependency
  checkouts. Contract test targets invoke setup automatically. Never keep work
  that must be preserved in `tmp/gno` or `tmp/gnoswap`.
- The Makefile reads local `.env` overrides before its fallback dependency
  versions. Follow the contributor guide's ProtocolFee compatibility requirement;
  do not assume the fallback GnoSwap `main` supports order fee collection.
- Branch names are cached after resolution; use commit SHAs for reproducibility.
  `FORCE=1` refreshes and rebuilds dependencies.
- `tmp/`, `logs/`, and generated `.vscode/settings.json` are local artifacts;
  do not commit them or hard-code machine-specific paths.
- Do not change the toolchain or dependency versions as part of unrelated work.

## Change and Verification Guidelines

- Follow the existing GnoSwap proxy, storage, and versioned implementation
  conventions when working on contracts. Confirm them in the available source.
- Keep changes focused. Do not invent contract signatures, deployment addresses,
  test results, or unsupported protocol behavior.
- For tooling changes, exercise the affected command and check its output. For
  contract changes, run the relevant package or scenario tests when available.
- If sources or tools are missing, report the exact verification limitation.
  An empty integration-test list is not evidence that contract tests passed.
- Change documentation when requested or needed by an explicit repository task;
  do not add unrelated documentation or regenerate golden files automatically.
- Keep contributor-guide commands consistent with the Makefile and link only
  existing local files. Preserve the GNU AGPL v3.0 license in `LICENSE`.
