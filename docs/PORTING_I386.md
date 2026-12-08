# Debian i386 build

**Status (2026-12-09):** cross-build support is being added on
`feature/i386-debian-build`. The package and runtime are not yet declared
supported until the CI artifact passes ABI checks and is installed and exercised
on the Lenovo S10.

## Scope

This port changes the Linux package's CPU architecture and the bundled
`tun2proxy` executable. The Android APK remains architecture-independent.
The Python/GTK/D-Bus client is not compiled to machine code.

Supported package architectures in the build script:

- `amd64` → `x86_64-unknown-linux-gnu`
- `i386` → `i686-unknown-linux-gnu`

The i386 build keeps the pinned tun2proxy v0.8.3 source archive, checked-in
Cargo.lock, all three local patches, Rust 1.90.0, and the existing checksum
verification. It does not update the dependency graph or switch upstream
versions.

## Build on amd64

Install the cross linker and build prerequisites:

```bash
sudo apt-get update
sudo apt-get install gcc-i686-linux-gnu binutils dpkg-dev
```

Install the pinned Rust target and build the Android APK:

```bash
rustup target add --toolchain 1.90.0 i686-unknown-linux-gnu
./gradlew --no-daemon :app:assembleDebug
```

Build the i386 package:

```bash
DEB_HOST_ARCH=i386 ./packaging/scripts/build-deb.sh
```

The output is `build/p1/teather_0.1.0-21_i386.deb`. The script selects the
i686 cross linker, builds tun2proxy for the requested Rust target, checks the
ELF class and machine, writes `Architecture: i386` into the package control
metadata, and checks the resulting package architecture. It deliberately does
not execute a foreign-architecture binary on the amd64 build host.

The native i386 build uses the host `gcc` linker instead. The ordinary
`make p1-package` path continues to select the build host architecture.

## Required verification

Before treating an artifact as installable:

```bash
dpkg-deb -f build/p1/teather_0.1.0-21_i386.deb Package Version Architecture Depends
dpkg-deb --contents build/p1/teather_0.1.0-21_i386.deb
dpkg-deb --extract build/p1/teather_0.1.0-21_i386.deb /tmp/teather-i386
file /tmp/teather-i386/usr/lib/teather/tun2proxy
readelf -h /tmp/teather-i386/usr/lib/teather/tun2proxy
sha256sum build/p1/teather_0.1.0-21_i386.deb
```

Expected tunnel ABI: ELF32, Intel 80386. Also verify the package's dependency
closure on Debian 13 i386, install and uninstall in a disposable i386 VM, and
run the existing host unit tests there. A green cross-build alone does not prove
runtime compatibility or correct routing on the Lenovo.

## Hiddify coexistence is a separate change

This package port does not relax `preflight`, alter policy rules, or install
routes. The current Teather preflight intentionally rejects active VPN defaults
and nonstandard policy routing. Hiddify integration must be implemented and
tested separately, preserving the existing VPN tables and rules.

The planned topology keeps `eth1` as primary WAN, `teather0` as backup WAN,
and `tun0` as Hiddify's VPN interface. Direct/bypass routing, Hiddify endpoint
reachability, DNS, MTU, failover/failback, and rollback need isolated network
namespace or disposable-VM tests before any Lenovo network changes. Do not
install this package or apply route changes on the Lenovo as part of the build
test.
