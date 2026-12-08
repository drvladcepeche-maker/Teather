# Hiddify coexistence on Lenovo S10

**Status: proposed; not implemented or live-tested.** This document records
invariants and the evidence required before implementation. It is separate from
the Debian i386 packaging work.

## Known topology

- Debian 13 i386 on Lenovo S10 (Intel Atom N270).
- `eth0`: LAN, `192.168.10.1/24`.
- `eth1`: physical WAN and current primary direct uplink.
- `tun0`: Hiddify VPN.
- Hiddify uses policy routing and packet marks `0x2023` (VPN) and `0x2024`
  (direct/bypass). A further rule/mark `0x2025` exists but its purpose has not
  yet been established.
- `wan-route-guard` currently assumes `eth1` and is part of the live routing
  control plane.

The exact rule priorities, routing table IDs/names, route contents, and the
meaning of `0x2025` are not established in the repository. They must be read
from the actual Lenovo configuration before any route plan is generated. Do not
derive table IDs from mark values.

## Required invariants

1. `tun0`, its VPN policy table, and the existing Hiddify policy rules remain
   intact. Teather must not replace, flush, renumber, or reorder them.
2. `eth1` remains the preferred direct uplink whenever healthy.
3. `teather0` is an alternate direct uplink, not a replacement for `tun0`.
4. VPN-marked application traffic (`0x2023`) continues through Hiddify.
5. Direct/bypass traffic (`0x2024`) uses the selected direct uplink and must
   not leak into the VPN path unless that is already the configured Hiddify
   policy.
6. Hiddify's own VPN-server endpoint must remain reachable through the direct
   uplink, never recursively through `tun0`.
7. The unknown `0x2025` policy is opaque and must remain unchanged until its
   owner and semantics are identified.
8. No default route, DNS, firewall, or policy-rule mutation is permitted unless
   the change is journaled, bounded, and demonstrably reversible.

## Proposed separation of responsibilities

- Teather continues to own the Android relay, ADB forward, `tun2proxy`, and the
  lifecycle of the `teather0` interface.
- Hiddify continues to own `tun0`, VPN selection, packet marking, and VPN
  policy.
- The existing `wan-route-guard` remains the sole owner of direct-uplink
  selection for Hiddify. Extend it only after inspecting its actual source,
  unit files, state files, and rollback behavior; do not disable or replace it.
- A Hiddify-specific integration mode must be opt-in and fail closed. The
  generic Teather P1 preflight must remain conservative for ordinary hosts.

The direct-uplink selector should discover the existing rule/table mapping from
the live configuration and use that mapping rather than hard-coded table
numbers. It should change only the direct/bypass route target and the
VPN-endpoint exception that the guard already owns. The precise route commands
are intentionally unspecified until the live state is captured.

## Failure and recovery behavior

- **Normal state:** direct traffic uses `eth1`; VPN traffic uses `tun0`.
- **WAN failure:** only the existing direct-uplink owner may switch its direct
  route to `teather0`. VPN traffic continues to enter `tun0`; the VPN
  endpoint itself reaches the phone relay through the direct path.
- **WAN recovery:** restore direct traffic to `eth1` after health checks, then
  remove the temporary `teather0` route from the Hiddify-owned table.
- **Teather failure:** withdraw the `teather0` direct route and fail closed;
  do not leave a stale route or send the VPN endpoint into `tun0`.
- **Hiddify restart/update:** detect changed rule/table state and refuse to
  reconcile automatically if ownership or the captured baseline no longer
  matches.
- **Teardown:** restore the exact pre-test route/rule/DNS state. A cleanup
  mismatch is a failed test even if connectivity succeeded.

## Required read-only capture before implementation

Capture and redact on Lenovo:

- `ip -j -4 rule show` and `ip -j -6 rule show`;
- `ip -j -4 route show table all` and `ip -j -6 route show table all`;
- `ip -d -j link show`, `ip -j address show`, and interface state for
  `eth0`, `eth1`, `tun0`, and later `teather0`;
- `ip route get` results for the VPN endpoint, a VPN-marked destination, and a
  direct/bypass destination, with marks applied only in read-only queries;
- the `wan-route-guard` script, systemd unit/timer, configuration, state and
  journal files;
- Hiddify's effective routing configuration, including endpoint address and
  current mark/table mapping (redact credentials and tokens).

Do not run ADB or connect/pass through the phone as part of this capture.

## Isolated test matrix

Use a disposable Debian i386 VM or network namespace with dummy interfaces and
synthetic marks/tables; do not replay commands on the live Lenovo.

1. Direct path: `eth1` selected, `tun0` unchanged.
2. VPN path: mark `0x2023` resolves through the VPN table and `tun0`.
3. Bypass path: mark `0x2024` resolves through the direct table and selected
   uplink.
4. Unknown mark: `0x2025` is observed but not modified.
5. VPN endpoint: route lookup selects the direct uplink, not `tun0`.
6. WAN loss: direct path switches to `teather0`; VPN table/rules remain
   byte-for-byte unchanged.
7. WAN recovery: direct path fails back to `eth1`.
8. Teather loss during failover: no stale `teather0` route remains and no
   recursive VPN endpoint route appears.
9. Hiddify restart/rule drift: integration stops without rewriting foreign
   state.
10. SIGTERM, process crash, reboot recovery, and repeated start/stop restore the
    captured baseline exactly.

Acceptance requires route lookups for each traffic class, packet-path tests
against controlled endpoints, and byte-for-byte comparison of all state not
owned by the integration. No live Lenovo route changes are part of this phase.
