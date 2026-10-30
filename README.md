# GnoSwap Order Protocol

Smart contracts for dollar-cost averaging (DCA) and limit orders on
[GnoSwap](https://github.com/gnoswap-labs/gnoswap), built on Gno.land.

- **DCA orders** split an escrowed token amount into scheduled swaps, with orders
  sharing a schedule executed together through the GnoSwap router.
- **Limit orders** escrow input tokens for fills subject to the owner's output
  target and expiry.
- **Shared controls** provide keeper authorization and execution/withdrawal halts.

## Directory Structure

```text
.
├── contracts/
│   ├── p/gnoswap/order/           # Shared types, interfaces, and pure helpers
│   │   ├── dca/v0/               # DCA domain and arithmetic
│   │   ├── limit/v0/             # Limit-order domain and arithmetic
│   │   └── access/manager/v0/    # Role and permission model
│   └── r/gnoswap/order/           # Stateful contract realms
│       ├── dca/                  # DCA proxy, storage, and impl/v0/
│       ├── limit/                # Limit-order proxy, storage, and impl/v0/
│       ├── keeper/               # Shared keeper roles and selector policies
│       └── halt/                 # Shared execution and withdrawal switches
├── tests/
│   ├── scenario/                 # DCA and limit-order filetests
│   └── integration/testdata/     # Txtar tests on an in-process Gno.land node
├── docs/                         # Contract module guides
├── misc/                         # Toolchain, linking, IDE, and test utilities
├── Makefile
├── gnowork.toml
├── AGENTS.md                     # Shared coding-agent instructions
├── CLAUDE.md -> AGENTS.md         # Claude instruction symlink
├── CONTRIBUTING.md               # Development and contribution guide
├── LICENSE                       # GNU AGPL v3.0
└── README.md
```

The DCA and limit-order realms follow GnoSwap's proxy/implementation pattern.
Permanent proxies own custody and persistent storage; versioned implementations
provide business logic through shared interfaces in pure packages.

## Documentation

- [DCA Order](docs/dca-order.md): scheduling, group execution, claims, and fees.
- [Limit Order](docs/limit-order.md): partial fills, price constraints, and expiry.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md) for prerequisites, development environment
setup, IDE configuration, testing, and contribution guidelines.

## License

Licensed under the GNU Affero General Public License v3.0. See [LICENSE](LICENSE) for details.
