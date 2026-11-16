# Settlement Conduit

Draft on-chain conduit to execute settlements between Sky Core and the Primes outside of ordinary executive spells.
It implements the execution paths proposed in the Dewiz
[technical requirements note](https://hackmd.io/@dewiz/B16wZAaufl).

**Status: draft for technical review.** Where the requirements leave a decision open, this draft picks one; those
picks are listed under [Draft decisions](#draft-decisions).

## Overview

Today every settlement is booked by a Core executive: `_takeAllocatorPayment` (Prime-to-Core, via `Vat.suck` and
`Vat.grab`) and `_transferUsds` (Core-to-Prime, via `DssExecLib.sendPaymentFromSurplusBuffer` and a DAI to USDS
conversion). `SettlementConduit` replaces that recurring execution dependency with two bounded operations, keeps the
amounts gross and leaves calculation, challenges and approval off-chain.

| Leg | On-chain steps | Accounting effect |
| --- | --- | --- |
| `PrimeToCore` | The conduit pulls `wad` USDS from the Prime's buffer with `transferFrom` and calls `UsdsJoin.join(vow, wad)`. When the route has a vault, `AllocatorVault.draw(wad)` mints that USDS into the buffer first | `dai[vow]` `+wad`. With a vault: Prime Allocator debt `+wad`, USDS supply unchanged. Without: USDS supply `-wad`, the Prime funded it |
| `CoreToPrime` | `Vat.suck(vow, conduit, wad * RAY)` then `UsdsJoin.exit(recipient, wad)` | `sin[vow]`, `vice` and `debt` `+wad`; recipient receives `wad` USDS; `dai[vow]` unchanged |

Contracts:

- `src/SettlementConduit.sol`: the conduit.
- `src/SettlementConduitMom.sol`: lets the Chief hat stop the conduit without the governance delay.

Deployment, under `deploy/` so that spells can import the libraries:

- `SettlementConduitDeploy.sol`: deploys both contracts and hands them to the PauseProxy.
- `SettlementConduitInit.sol`: `init` wires the conduit into Core, `initRoute` sets one counterparty's route and caps.
  Both are meant to be called by the PauseProxy from a Core executive.
- `SettlementConduitPrimeInit.sol`: grants the conduit draw-only access and the buffer allowance. Meant to be called by
  the Prime's SubProxy from its own spell.
- `SettlementConduitInstance.sol`: the two deployed addresses.

## Roles

| Role | Managed with | Can |
| --- | --- | --- |
| Wards (PauseProxy, Mom) | `rely` / `deny` | set routes, caps, `delay`, `window` and `stopped`; manage approvers and operators; cancel legs |
| Approvers (e.g. Core Facilitator) | `addApprover` / `removeApprover` | `approve` and `cancel` settlement legs |
| Operators (settlement executors) | `addOperator` / `removeOperator` | `exec` approved legs |
| Chief hat | `SettlementConduitMom.setAuthority` | `stop` |

Operators cannot pick amounts, recipients or routes. Approvers cannot change routes or limits. Only wards restart.

## Settlement lifecycle

1. Off-chain: the Final Calculation is published, the dispute window closes and the execution instructions are
   approved.
2. An approver calls `approve(ilk, leg, wad, ref, prior)` once per gross leg. `ref` identifies the obligation
   (for example the settlement period) and can be used only once per `(ilk, leg)` unless that leg is cancelled.
   `prior` names a leg that must execute first. Prime-to-Core goes first, so when a settlement has both legs the
   `CoreToPrime` leg names the `PrimeToCore` leg as `prior`. A `CoreToPrime` leg without a Prime-to-Core counterpart,
   as for recipients without an allocator vault, has `prior = 0`.
3. After `delay` seconds an operator calls `exec(id)`. The leg completes atomically, or the call reverts and the
   leg stays pending. Core-side failures such as missing debt-ceiling headroom are safe to retry later.
4. An approver or ward can `cancel(id)` a pending leg at any time, which frees its `ref`.

## Controls

| Requirement | Mechanism |
| --- | --- |
| Recipient allowlist and fixed accounting route | Per-ilk `Route { vault, buffer, recipient }` set by wards. When a vault is filed, its `ilk()` must match the key and `buffer` is read from it; a `buffer` can be filed directly only without a vault. Legs reference an ilk, never an address. The Vat, Vow and UsdsJoin are immutable. |
| Approved amounts | Recorded on-chain by approvers and executed verbatim. |
| Cumulative caps | `cap[ilk][leg]` bounds the total executed within each `window`-long period, aligned to multiples of `window` since the Unix epoch. Splitting a payment cannot bypass it. Periods are fixed, so up to twice the cap can execute across a period boundary; caps are sized with that in mind. `window = 0` turns it into a lifetime cap. Changing `window` does not grant a fresh cap: the counter restarts only when an execution falls in a different period than the previous one, under the window in force. Caps default to 0, so nothing executes until governance sets them. |
| Duplicate and replay protection | A leg executes once (`Pending` to `Done`). `(ilk, leg, ref)` cannot be approved again while a leg with it is pending or done, so a correction needs a new `ref`. |
| Ordering | `prior` dependency, enforced at execution: Prime-to-Core before Core-to-Prime when a settlement has both legs. A standalone Core-to-Prime leg has none. |
| Review window | `delay` between approval and earliest execution. |
| Configuration changes | A leg stores the hash of its route at approval. Any route change makes it non-executable until the route is restored or the leg is cancelled and re-approved. |
| Freeze and restart | `file("stopped", 1)` halts approvals and executions; cancellation stays available. The Mom lets the hat do this without delay. Restarting needs an executive. |
| Shutdown | Nothing executes while `Vat.live() == 0`. |
| Public evidence | `Approve`, `Exec` and `Cancel` events carry id, ilk, leg, amount, reference and destination. |

## Permissions to set up

`SettlementConduitInit.init` and `initRoute` perform the Core side below and `SettlementConduitPrimeInit.init` the
Prime side, with sanity checks on every address. Spelled out:

Core, through an executive:

- `Vat.rely(conduit)` so the conduit can `suck` for Core-to-Prime payments.
- `conduit.rely(MCD_PAUSE_PROXY)`, `conduit.rely(mom)`, `mom.setOwner(MCD_PAUSE_PROXY)`, `mom.setAuthority(MCD_ADM)`.
- `conduit.file(ilk, "vault", vault)`, `conduit.file(ilk, "recipient", subProxy)`, both caps, `window`, `delay`,
  approvers and operators. A recipient without an allocator vault (Keel, SkyBase, the Demand-side Buffer, the Core
  Council budget) is a route with only `recipient` set.

Per Prime, by the ilk admin and the Buffer wards of its allocation system, one of:

- Conduit-drawn route (`file(ilk, "vault", vault)`):
  `AllocatorRoles.setRoleAction(ilk, role, vault, AllocatorVault.draw.selector, true)` and
  `AllocatorRoles.setUserRole(ilk, conduit, role, true)` for draw-only access without a vault ward, plus
  `AllocatorBuffer.approve(usds, conduit, allowance)`.
- Prime-funded route (`file(ilk, "buffer", buffer)`, no vault): only
  `AllocatorBuffer.approve(usds, conduit, allowance)`. Before each execution the Prime moves the approved amount into
  its buffer under its own controls. For Spark that is `MainnetController.transferAsset(usds, buffer, wad)` by its
  relayer, under a `LIMIT_ASSET_TRANSFER` rate limit for that destination, with no change to its controller.

The conduit calls `Vat.hope(usdsJoin)` and `USDS.approve(usdsJoin, max)` in its constructor. Stopping the conduit
does not revoke any of the permissions above; that remains a governance action.

## Draft decisions

- **Join route.** The conduit pulls exactly `wad` from the buffer and calls `UsdsJoin.join(vow, wad)` itself, instead
  of routing through DssBlow2. Attribution is exact, nothing unrelated is swept and the leg is atomic.
- **One contract for both legs.** Shared routes, roles, caps and freeze, and `prior` ordering across legs. The
  trade-off is that the Vat-ward contract also contains the draw leg; the legs can be split if preferred.
- **Verifiable approval.** Amounts are approved on-chain (two steps) rather than trusted from operators.
- **Ordering.** Prime-to-Core executes before Core-to-Prime. The approver expresses it with `prior` on the
  `CoreToPrime` leg; the contract does not require `prior` on every `CoreToPrime` leg because such a leg can stand
  alone, for a recipient without an allocator vault or a Prime with nothing to collect in a period.
- **Caps** are per ilk and per leg over fixed windows, aligned to the Unix epoch. Two full caps can execute back to
  back across a window boundary, which is accepted: the cap bounds one period and governance sizes it accordingly.
  A rolling limit would instead block two legitimate full settlements less than a window apart. There is no
  system-wide cap yet.
- **Non-Prime recipients** (Demand-side Buffer, Core Council budget in the July 2026 spell) are routes with only a
  `recipient`.
- **Precision** is wad; there is no whole-token restriction.
- **Rounding.** `draw` rounds the debt increment up, so a remainder below one wei of USDS stays as internal dai at the
  vault. It is not tracked.
- **Prime-funded routes.** A Prime whose vault is operated by an ALM controller (Spark) does not have to grant the
  conduit draw access. Its route has a `buffer` and no `vault`; the Prime moves the approved amount into the buffer
  under its own rate limits and the conduit only pulls and joins it. Core's surplus increases exactly as with a
  draw. The Prime's allocator debt is not touched in that leg, so the Prime decides how it funds the payment.
- **Not covered.** Recovery of unrelated tokens sent to the conduit, TMF streams and burns.

## Open questions

- Who holds the approver and operator roles, and whether approval covers both legs together.
- Whether Spark funds its buffer itself or grants the conduit a draw role. With a draw role, settlement draws sit
  outside Spark's `LIMIT_USDS_MINT`, as the `Vat.grab` in today's executives already does.
- Cap values, window length and delay.
- Headroom: `draw` needs debt-ceiling room while `suck` ignores `Line`, so execution order matters operationally.

## Development

```shell
forge build
forge test
```

`test/SettlementConduitInit.t.sol` forks mainnet and needs `ETH_RPC_URL`, from the environment or from a `.env` file
that Foundry loads itself. It deploys with the real Core, initializes as the PauseProxy and Spark's SubProxy would,
and runs one full settlement against the production Vat, UsdsJoin and Spark allocator vault. The unit tests in
`test/SettlementConduit.t.sol` run against mocks and need no RPC.

## Deployment

Copy `.env.example` to `.env` and fill in `ETH_RPC_URL`, `FOUNDRY_ROOT_CHAINID` and, for verification,
`ETHERSCAN_API_KEY`. Then:

```shell
forge script script/SettlementConduitDeploy.s.sol:SettlementConduitDeployScript \
    --rpc-url mainnet --sender <deployer> --broadcast --verify <signer flags, e.g. --ledger or --account>
```

The script reads the PauseProxy, UsdsJoin and Vow from the chainlog, deploys the conduit and the Mom, relies the
PauseProxy and denies the deployer on the conduit, and sets the PauseProxy as the Mom's owner. The addresses are
written to `script/output/1/settlement-conduit-deploy-<timestamp>.json`. Everything else, Vat authority, the Chief
as the Mom's authority, parameters, roles, routes, caps and chainlog keys, happens in the onboarding executive through
`SettlementConduitInit`, and each Prime grants its side through `SettlementConduitPrimeInit`.

## Formal verification

Certora specs live in `certora/`. `SettlementConduit.spec` is verified against `certora/harness/SettlementConduitHarness.sol`,
which only adds two view helpers for the route hash and the lookup key, and `SettlementConduitMom.spec` against the Mom
itself. Both link the mocks in `test/mocks` for the Vat, USDS, UsdsJoin, AllocatorVault and Chief.

```shell
make certora-conduit
make certora-mom
make certora-conduit rule=exec_primeToCore_vault
```

Requires `certora-cli`, `solc-select install 0.8.24`, a Java runtime and `CERTORAKEY` in the environment. Appending
`--compilation_steps_only` to the `certoraRun` call in the `Makefile` typechecks the specs locally without a key.
