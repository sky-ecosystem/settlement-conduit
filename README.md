# Settlement Conduit

On-chain conduit to execute settlements between Sky Core and its counterparties, the Primes first among them,
outside of ordinary executive spells. It implements the execution paths proposed in the Dewiz
[technical requirements note](https://hackmd.io/@dewiz/B16wZAaufl). Where the requirements leave a decision open,
this implementation picks one; the picks are listed under [Design decisions](#design-decisions).

## Overview

Today every settlement is booked by a Core executive: `_takeAllocatorPayment` (Prime-to-Core, via `Vat.suck` and
`Vat.grab`) and `_transferUsds` (Core-to-Prime, via `DssExecLib.sendPaymentFromSurplusBuffer` and a DAI to USDS
conversion). `SettlementConduit` replaces that recurring execution dependency with bounded operations, keeps the
amounts gross and leaves calculation, challenges and approval off-chain.

Directions are relative to Sky Core: an inflow (`Dir.In`) pays Core, an outflow (`Dir.Out`) pays the counterparty.
Every leg runs through one of three execution paths. Governance configures the paths of each counterparty per ilk,
and the approver selects one per leg. `Draw` and `Pull` are inflows, `Send` is an outflow.

| Path | Direction | On-chain steps | Accounting effect |
| --- | --- | --- | --- |
| `Draw` | `In` | `AllocatorVault.draw(wad)` mints `wad` USDS into the vault's buffer, the conduit pulls it with `transferFrom` and calls `UsdsJoin.join(vow, wad)` | `dai[vow]` increases by `wad * RAY`; the counterparty's vault debt increases; USDS supply is unchanged |
| `Pull` | `In` | The conduit pulls `wad` USDS the counterparty has placed in its buffer with `transferFrom` and calls `UsdsJoin.join(vow, wad)` | `dai[vow]` increases by `wad * RAY`; USDS supply decreases by `wad`; no debt changes |
| `Send` | `Out` | `Vat.suck(vow, conduit, wad * RAY)` then `UsdsJoin.exit(recipient, wad)` | `sin[vow]`, `vice` and `debt` each increase by `wad * RAY`; the recipient receives `wad` USDS; `dai[vow]` is unchanged |

Contracts:

- `src/SettlementConduit.sol`: the conduit.
- `src/SettlementConduitMom.sol`: lets the Chief hat stop the conduit without the governance delay.

Deployment, under `deploy/` so that spells can import the libraries:

- `SettlementConduitDeploy.sol`: deploys both contracts and hands them to the PauseProxy.
- `SettlementConduitInit.sol`: `init` wires the conduit into Core, `initRoute` sets one counterparty's paths and caps.
  Both are meant to be called by the PauseProxy from a Core executive.
- `SettlementConduitAllocatorInit.sol`: `init` sets the buffer allowance and, when a vault is configured, grants
  draw-only access on the counterparty's Allocator contracts; `revoke` undoes both. Meant to be called by the
  counterparty's SubProxy from its own spell, after the Core executive has filed the paths.
- `SettlementConduitInstance.sol`: the two deployed addresses.

## Roles

The permission names follow the RWA conduits: `can` / `hope` / `nope` for the approvers, `may` / `mate` / `hate`
for the executors. The settlement lifecycle follows DSPause: `plot`, `drop`, `exec`.

| Role | Managed with | Can |
| --- | --- | --- |
| Wards (PauseProxy, Mom) | `rely` / `deny` | set paths, caps, `delay`, `tau` and `stopped`; manage approvers and executors; drop legs; close obligations settled elsewhere |
| Approvers (`can`, e.g. Core Facilitator) | `hope` / `nope` | `plot` and `drop` settlement legs |
| Executors (`may`) | `mate` / `hate` | `exec` plotted legs |
| Chief hat | `SettlementConduitMom.setAuthority` | `stop` |

Executors cannot pick amounts, recipients or paths. Approvers cannot change paths or limits. Only wards restart.

## Settlement lifecycle

1. Off-chain: the Final Calculation is published, the dispute window closes and the execution instructions are
   approved.
2. An approver calls `plot(ilk, path, wad, ref, prior)` once per gross leg. `ref` identifies the obligation (for
   example the settlement period) and can be used only once per `(ilk, dir)`, across both inflow paths, unless that
   leg is dropped. A correction of a settled leg therefore needs its own `ref`, for example the period plus a
   suffix. `prior` names a leg that must settle first; the contract checks the dependency but the approver chooses
   it. Inflows go first, so when a settlement has both legs the `Send` leg names the `Draw` or `Pull` leg as
   `prior`. A `Send` leg without an inflow counterpart, as for recipients without an allocator vault, has
   `prior = 0`.
3. After `delay` seconds an executor calls `exec(id)`. The leg completes atomically and its instructions leave
   storage, or the call reverts and the leg stays plotted. Core-side failures such as missing debt-ceiling headroom
   are safe to retry later.
4. An approver or ward can `drop(id)` a plotted leg at any time, which frees its `ref` and deletes its
   instructions. A leg that depends on a dropped one stays blocked until it is dropped too and plotted again with
   the replacement as `prior`.
5. If an executive settles an obligation directly, a ward calls `close(ilk, path, wad, ref)`. The call names the
   obligation and not a leg id, so a drop or a new plot under the same `ref` while the executive waits for the
   GSM delay cannot defeat it: the plotted leg that holds the `ref` becomes `Closed` and its instructions are
   deleted, or a new id is closed under the `ref` when no leg holds it. Either way no funds move, the `ref` stays
   consumed and the legs that depend on the closed id can execute. A `ref` held by an executed or closed leg makes
   the call revert, because that obligation already settled through the conduit.

## Controls

| Requirement | Mechanism |
| --- | --- |
| Recipient allowlist and fixed accounting route | Per-ilk paths `routes[ilk][path]` set by wards: the AllocatorVault of `Draw`, whose `ilk()` must match the key, the pre-funded buffer of `Pull` and the recipient of `Send`. Legs reference an ilk and a path, never an address. The Vat, Vow and UsdsJoin are immutable. |
| Approved amounts | Plotted on-chain by approvers and executed verbatim. |
| Cumulative caps | `cap[ilk][dir]` bounds the total executed within each `tau`-long period, aligned to multiples of `tau` since the Unix epoch, across both paths of the direction. Splitting a payment cannot bypass it. Periods are fixed, so up to twice the cap can execute across a period boundary; caps are sized with that in mind. `tau = 0` turns it into a lifetime cap. Changing `tau` does not grant a fresh cap: the counter restarts only when an execution falls in a different period than the previous one, under the `tau` in force. A longer `tau` counts only the running period's spend, and a `tau` that is not a multiple of the previous one can move the next restart earlier; both stay within the caps that were in force, and governance files a new `tau` at a boundary of the new length together with its cap. Caps default to 0, so nothing executes until governance sets them. |
| Duplicate and replay protection | A leg executes once (`Plotted` to `Executed`). `(ilk, dir, ref)` cannot be plotted again while a leg with it is plotted, executed or closed, so a correction needs a new `ref`. A ward consumes the `ref` of an obligation settled outside the conduit with `close`, whether or not a leg holds it. |
| Ordering | `prior` dependency, enforced at execution: inflow before outflow when a settlement has both legs. A standalone outflow has none. |
| Review window | `delay` between plotting and earliest execution. |
| Configuration changes | A leg stores the address of its path when plotted. Changing that path makes the leg non-executable until the path is restored or the leg is dropped and plotted again. Changing another path of the same ilk does not affect it. |
| Freeze and restart | `file("stopped", 1)` halts plotting and execution; dropping and closing stay available. The Mom lets the hat do this without delay. Restarting needs an executive. |
| Shutdown | Nothing executes while `Vat.live() == 0`. |
| Public evidence | Storage keeps only the status of every `id`, the `lookup` entry of every consumed `ref` and the instructions of the plotted legs; the history of executed, dropped and closed legs is in the events, matched by `id`. `Plot` carries the ilk, path, amount, `eta`, `prior` and reference; `Exec` carries the ilk, path, amount and destination; `Close` carries the ilk, path, amount and reference of the external settlement as the ward asserted them, which can differ from the closed leg's `Plot`; `Drop` carries only the `id`. |

## Permissions to set up

`SettlementConduitInit.init` and `initRoute` perform the Core side below and `SettlementConduitAllocatorInit.init`
the counterparty side. `init` checks that the conduit's Vat, UsdsJoin, USDS and Vow are the chainlog's, that the
PauseProxy is a ward and that the Mom points at the conduit and is owned by the PauseProxy. `initRoute` checks a
vault's `ilk()` against the key, that the ilk is initialized in the Vat and that the vault's buffer, or a pre-funded
buffer, is the one the AllocatorRegistry holds for the ilk. The Allocator-side `init` checks that the conduit is the
chainlog's, that the vault's `ilk()` and `buffer()` match the config, and that the conduit's `Draw` or `Pull` path
for the ilk already names the vault or buffer. Spelled out:

Core, through an executive:

- `Vat.rely(conduit)` so the conduit can `suck` for outflows.
- `conduit.rely(MCD_PAUSE_PROXY)`, `conduit.rely(mom)`, `mom.setOwner(MCD_PAUSE_PROXY)`, `mom.setAuthority(MCD_ADM)`.
- `conduit.file(ilk, "draw", vault)`, `conduit.file(ilk, "pull", buffer)`, `conduit.file(ilk, "send", subProxy)`,
  `capIn`, `capOut`, `tau`, `delay`, approvers (`hope`) and executors (`mate`). A zero address disables a path. A
  recipient without an allocator vault (Keel, SkyBase, the Demand-side Buffer, the Core Council budget) has only the
  `send` path.

Per counterparty, by the ilk admin and the Buffer wards of its allocation system, for the configured paths:

- `Draw` (`file(ilk, "draw", vault)`):
  `AllocatorRoles.setRoleAction(ilk, role, vault, AllocatorVault.draw.selector, true)` and
  `AllocatorRoles.setUserRole(ilk, conduit, role, true)` for draw-only access without a vault ward, plus
  `AllocatorBuffer.approve(usds, conduit, allowance)` on the vault's buffer. `role` must be reserved for the conduit:
  `AllocatorRoles` cannot list a role's members or actions, so reusing one would hand its members `draw` access and
  give the conduit whatever the role already allows. The onboarding spell review reconstructs the role's history
  from `SetUserRole` and `SetRoleAction` events and confirms it with `hasUserRole` and `hasActionRole`.
- `Pull` (`file(ilk, "pull", buffer)`): only `AllocatorBuffer.approve(usds, conduit, allowance)`. Before each
  execution the counterparty moves the approved amount into its buffer under its own controls. For Spark that is
  `MainnetController.transferAsset(usds, buffer, wad)` by its relayer, under a `LIMIT_ASSET_TRANSFER` rate limit
  for that destination, with no change to its controller.

The conduit calls `Vat.hope(usdsJoin)` and `USDS.approve(usdsJoin, max)` in its constructor. Stopping the conduit
does not revoke any of the permissions above; that remains a governance action.

### Migration and offboarding

Changing a counterparty's paths does not touch the Allocator side, so obsolete permissions are revoked explicitly:

1. Core files the new paths with `initRoute`, which clears the paths left at zero. Plotted legs on a changed path
   revert with `route-changed`; the approver drops them and plots them again on the new path once it is ready.
2. The counterparty calls `SettlementConduitAllocatorInit.revoke` with the old configuration, which removes the
   draw role and sets the buffer allowance to zero, and then `init` with the new one when an inflow path remains.
   The fork test `testRouteMigration` runs this sequence against Spark's production contracts.
3. For a full offboarding Core files all three paths to zero and both caps to zero, and the counterparty calls
   `revoke` only.

## Design decisions

- **Join route.** The conduit pulls exactly `wad` from the buffer and calls `UsdsJoin.join(vow, wad)` itself, instead
  of routing through DssBlow2. Attribution is exact, nothing unrelated is swept and the leg is atomic.
- **One contract for both directions.** Shared paths, roles, caps and freeze, and `prior` ordering across legs. The
  trade-off is that the Vat-ward contract also contains the draw leg; the directions can be split if preferred.
- **Verifiable approval.** Amounts are recorded on-chain in two steps, `plot` then `exec`, rather than trusted from
  executors.
- **Paths per ilk.** The funding mechanism is a property of the leg, not of the ilk: a counterparty can have `Draw`
  and `Pull` configured at once, the approver picks one per leg, and both share the inflow cap and reference
  namespace. Artificial ilks for a second mechanism are therefore unnecessary. Replay protection stays per ilk, so a
  counterparty with two allocator ilks and one recipient has its `capOut` set on one ilk only.
- **Ordering.** Inflows execute before outflows. The approver expresses it with `prior` on the `Send` leg; the
  contract does not require `prior` on every `Send` leg because such a leg can stand alone, for a recipient without
  an allocator vault or a counterparty with nothing to collect in a period. `prior` is an id rather than an
  obligation, so a dependent leg whose `prior` was dropped is dropped and plotted again; see the lifecycle.
- **Independent execution.** Legs execute one by one, each subject to its own `prior`. There is no atomic
  execution of a pair: `Vat.suck` ignores `Line` while `AllocatorVault.draw` needs headroom, so executors may need
  all collections before any payout. Batched plotting is left to the approvers' tooling for now.
- **External settlement.** When a fallback executive pays an obligation, a ward closes it by key instead of
  dropping the leg, so the `ref` stays consumed and the record says how the obligation was met. `close` takes the
  obligation key rather than a leg id because any approver can drop a leg at once while the ward's call waits for
  the GSM delay; a drop followed by a new plot under the same `ref` would otherwise free the reference for a
  second payment. Closing by key also records obligations that were paid before anyone plotted them.
- **Minimal state.** Storage holds what later calls read and nothing else: the status of every id, for `prior`
  dependencies; the `lookup` entry of every consumed `ref`, for replay protection; and the instructions of the
  plotted legs, for `exec`. The instructions are deleted when a leg is executed, dropped or closed, and an obligation
  closed before it was plotted gets a status and a `lookup` entry only, much as DSPause keeps only the hash of a
  plan. The `settlements` getter is therefore empty for any id that is not plotted; past legs are read from the
  events, which is where the public evidence lives anyway.
- **Caps** are per ilk and per direction over fixed periods of `tau` seconds, aligned to the Unix epoch. Two full
  caps can execute back to back across a period boundary, which is accepted: the cap bounds one period and
  governance sizes it accordingly. A rolling limit would instead block two legitimate full settlements less than a
  period apart. A change of `tau` is rare and its two transitional effects, described under Controls, stay within
  the caps that were in force; a prospective cutover was judged not worth the extra state. There is no system-wide
  cap yet.
- **Counterparties.** The contracts speak of counterparties and Allocator infrastructure rather than Primes, since
  nothing in them is specific to Primes. Non-Prime recipients (Demand-side Buffer, Core Council budget in the July
  2026 spell) have only a `send` path. The contract cannot tell a settlement payment from any other payment to a
  filed recipient; the scope of what is paid through it is set by which recipients governance files and by the
  approvers' mandate.
- **Precision** is wad; there is no whole-token restriction.
- **Rounding.** `draw` rounds the normalized debt increment up and sends exactly `wad` USDS to the buffer. The
  remainder is less than `rate` rad per draw and stays in the vault as internal dai. The conduit does not track it.
- **Pre-funded path.** A Prime whose vault is operated by an ALM controller (Spark) does not have to grant the
  conduit draw access. It has a `pull` path and moves the approved amount into its buffer under its own rate
  limits; the conduit only pulls and joins it. Core's surplus increases exactly as with a draw. The allocator debt
  is not touched in that leg, so the Prime decides how it funds the payment. The pre-funded buffer must be the
  ilk's registered AllocatorBuffer; collecting from another address is not supported by `initRoute`.
- **Not covered.** Recovery of unrelated tokens sent to the conduit, TMF streams and burns.

## Open questions

- Who holds the approver and executor roles.
- Whether Spark funds its buffer itself or grants the conduit a draw role. With a draw role, settlement draws sit
  outside Spark's `LIMIT_USDS_MINT`, as the `Vat.grab` in today's executives already does.
- Cap values, `tau` and `delay`.
- Headroom: `draw` needs debt-ceiling room while `suck` ignores `Line`, so execution order matters operationally.

## Development

```shell
forge build
forge test
```

`test/SettlementConduitInit.t.sol` forks mainnet and needs `ETH_RPC_URL`, from the environment or from a `.env` file
that Foundry loads itself. It deploys with the real Core, initializes as the PauseProxy and Spark's SubProxy would,
and runs full settlements against the production Vat, UsdsJoin and Spark allocator vault, drawn and pre-funded,
plus a migration between the two. The unit tests in `test/SettlementConduit.t.sol` run against mocks and need no RPC.

## Deployment

Copy `.env.example` to `.env` and fill in `ETH_RPC_URL`, `FOUNDRY_ROOT_CHAINID` and, for verification,
`ETHERSCAN_API_KEY`. Then:

```shell
forge script script/SettlementConduitDeploy.s.sol:SettlementConduitDeployScript \
    --rpc-url mainnet --sender <deployer> --broadcast --verify <signer flags, e.g. --ledger or --account>
```

The script reads the PauseProxy, UsdsJoin and Vow from the chainlog and deploys the conduit and the Mom. It grants
the PauseProxy admin access to the conduit, revokes the deployer's access to the conduit, and sets the PauseProxy as
the Mom's owner. The addresses are written to `script/output/1/settlement-conduit-deploy-<timestamp>.json`. Everything
else, Vat authority, the Chief as the Mom's authority, parameters, roles, paths, caps and chainlog keys, happens in the
onboarding executive through `SettlementConduitInit`, and each counterparty grants its side through
`SettlementConduitAllocatorInit`.

## Formal verification

Certora specs live in `certora/`. `SettlementConduit.spec` is verified against the conduit itself and
`SettlementConduitMom.spec` against the Mom. Both link the mocks in `test/mocks` for the Vat, USDS, UsdsJoin,
AllocatorVault and Chief. The vault mock models a draw as a `suck`, so the `Draw` rules assert only what holds against
the production AllocatorVault as well; its own accounting is covered by the fork tests.

```shell
make certora-conduit
make certora-mom
make certora-conduit rule=exec_draw
```

Requires `certora-cli`, `solc-select install 0.8.24`, a Java runtime and `CERTORAKEY` in the environment. Appending
`--compilation_steps_only` to the `certoraRun` call in the `Makefile` typechecks the specs locally without a key.
