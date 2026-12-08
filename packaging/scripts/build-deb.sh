#!/bin/sh
set -eu

repo=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
version=0.1.0-21
source_date_epoch=1787788800
stage=$(mktemp -d)
trap 'rm -rf -- "$stage"' EXIT HUP INT TERM

# DEB_HOST_ARCH selects the package architecture. It can differ from the build
# host for an intentional cross-build (e.g. amd64 -> i386).
deb_arch=${DEB_HOST_ARCH:-$(dpkg --print-architecture)}
case "$deb_arch" in
  amd64)
    rust_target=x86_64-unknown-linux-gnu
    ;;
  i386)
    rust_target=i686-unknown-linux-gnu
    ;;
  *)
    echo "unsupported Debian package architecture: $deb_arch (supported: amd64, i386)" >&2
    exit 1
    ;;
esac

root="$stage/teather_${version}_${deb_arch}"
tunnel="$repo/build/p1/tun2proxy-${deb_arch}"
package="$repo/build/p1/teather_${version}_${deb_arch}.deb"

# The desktop package bundles the matching Android APK so the client can install
# or upgrade it on the phone (D-029). Prefer a release-signed build; fall back to
# the debug APK for private testing. The expected version comes straight from the
# Gradle config so this needs no Android SDK tool.
apk_release="$repo/app/build/outputs/apk/release/app-release.apk"
apk_debug="$repo/app/build/outputs/apk/debug/app-debug.apk"
if [ -f "$apk_release" ]; then
  apk="$apk_release"
elif [ -f "$apk_debug" ]; then
  apk="$apk_debug"
  echo "note: bundling the DEBUG-signed APK; build a release APK before distributing" >&2
else
  echo "no APK found — run 'make android-build' (or a release build) first" >&2
  exit 1
fi
apk_version_code=$(sed -n 's/.*versionCode *= *\([0-9][0-9]*\).*/\1/p' "$repo/app/build.gradle.kts")
apk_version_name=$(sed -n 's/.*versionName *= *"\([^"]*\)".*/\1/p' "$repo/app/build.gradle.kts")
[ -n "$apk_version_code" ] && [ -n "$apk_version_name" ] || {
  echo "could not read versionCode/versionName from app/build.gradle.kts" >&2
  exit 1
}
apk_security=$(sed -n 's/.*SECURITY_VERSION *= *\([0-9][0-9]*\).*/\1/p' \
  "$repo/app/src/main/kotlin/io/github/vel71184/teather/service/RelayStatusWire.kt")
[ -n "$apk_security" ] || apk_security=0

# Cross-building i386 on amd64 needs a GNU i686 linker and the matching Rust
# standard library. Native i386 builds may use the host gcc instead.
if [ "$deb_arch" = i386 ]; then
  if [ "$(dpkg --print-architecture)" = i386 ]; then
    linker=${CARGO_TARGET_I686_UNKNOWN_LINUX_GNU_LINKER:-gcc}
  else
    linker=${CARGO_TARGET_I686_UNKNOWN_LINUX_GNU_LINKER:-i686-linux-gnu-gcc}
  fi
  command -v "$linker" >/dev/null 2>&1 || {
    echo "missing i386 cross linker '$linker' (install gcc-i686-linux-gnu or set CARGO_TARGET_I686_UNKNOWN_LINUX_GNU_LINKER)" >&2
    exit 1
  }
  export CARGO_TARGET_I686_UNKNOWN_LINUX_GNU_LINKER="$linker"
fi
command -v rustup >/dev/null 2>&1 || {
  echo "rustup is required to install the pinned Rust target" >&2
  exit 1
}
rustup target add --toolchain 1.90.0 "$rust_target"

# Rebuild unless a cached binary already has the udpgw feature Teather now needs
# (D-024). The build is reproducible, so a rebuild is cheap to verify.
need_build=1
# A foreign-architecture cached executable cannot be run on the build host.
if [ "$deb_arch" = "$(dpkg --print-architecture)" ] &&
   [ -x "$tunnel" ] && "$tunnel" --help 2>&1 | grep -q -- '--udpgw-server'; then
  need_build=0
fi
if [ "$need_build" -eq 1 ]; then
  rm -f "$tunnel"
  "$repo/third_party/tun2proxy/build.sh" "$tunnel" "$rust_target"
fi

# Fail before packaging if the tunnel binary is not the requested ELF ABI.
elf_header=$(readelf -h "$tunnel")
case "$deb_arch" in
  i386)
    printf '%s\n' "$elf_header" | grep -q 'Class:.*ELF32' &&
      printf '%s\n' "$elf_header" | grep -q 'Machine:.*Intel 80386' || {
        echo "tun2proxy is not an ELF32 Intel 80386 binary" >&2
        exit 1
      }
    ;;
  amd64)
    printf '%s\n' "$elf_header" | grep -q 'Class:.*ELF64' &&
      printf '%s\n' "$elf_header" | grep -q 'Machine:.*Advanced Micro Devices X86-64' || {
        echo "tun2proxy is not an ELF64 x86-64 binary" >&2
        exit 1
      }
    ;;
esac

install -d "$root/DEBIAN" "$root/usr/bin" "$root/usr/lib/python3/dist-packages" \
  "$root/usr/lib/teather" "$root/usr/share/applications" \
  "$root/usr/share/icons/hicolor/scalable/apps" "$root/usr/share/dbus-1/services" \
  "$root/usr/lib/systemd/user" \
  "$root/usr/share/doc/teather" "$root/usr/share/man/man1"
sed "s/^Architecture: .*/Architecture: $deb_arch/" \
  "$repo/packaging/debian/control" > "$root/DEBIAN/control"
install -m 0755 "$repo/packaging/debian/postrm" "$root/DEBIAN/postrm"
install -d "$root/usr/lib/python3/dist-packages/teather"
for source in "$repo"/desktop/linux/teather/*.py; do
  install -m 0644 "$source" "$root/usr/lib/python3/dist-packages/teather/"
done
# The source tree exposes the Linux client as Python modules, not checked-in
# launcher binaries. Generate thin, architecture-neutral entry points in the
# package staging tree.
cat > "$root/usr/bin/teather" <<'LAUNCHER'
#!/bin/sh
exec /usr/bin/python3 -m teather.cli "$@"
LAUNCHER
cat > "$root/usr/bin/teatherd" <<'LAUNCHER'
#!/bin/sh
exec /usr/bin/python3 -m teather.daemon "$@"
LAUNCHER
cat > "$root/usr/bin/teather-gtk" <<'LAUNCHER'
#!/bin/sh
exec /usr/bin/python3 -m teather.gui "$@"
LAUNCHER
chmod 0755 "$root/usr/bin/teather" "$root/usr/bin/teatherd" "$root/usr/bin/teather-gtk"
install -m 0755 "$tunnel" "$root/usr/lib/teather/tun2proxy"
strip --remove-section=.comment "$root/usr/lib/teather/tun2proxy"
install -m 0644 "$apk" "$root/usr/lib/teather/Teather.apk"
printf '%s\n%s\n%s\n' "$apk_version_code" "$apk_version_name" "$apk_security" > "$root/usr/lib/teather/Teather.apk.version"
chmod 0644 "$root/usr/lib/teather/Teather.apk.version"
install -m 0644 "$repo/packaging/teather.desktop" "$root/usr/share/applications/teather.desktop"
install -m 0644 "$repo/desktop/linux/resources/icons/teather.svg" \
  "$root/usr/share/icons/hicolor/scalable/apps/teather.svg"
install -m 0644 "$repo/packaging/dbus/io.github.vel71184.Teather1.service" \
  "$root/usr/share/dbus-1/services/io.github.vel71184.Teather1.service"
install -m 0644 "$repo/packaging/systemd/teather.service" "$root/usr/lib/systemd/user/teather.service"
install -m 0644 "$repo/packaging/debian/copyright" "$root/usr/share/doc/teather/copyright"
gzip -n -9 -c "$repo/packaging/debian/changelog" > "$root/usr/share/doc/teather/changelog.Debian.gz"
gzip -n -9 -c "$repo/docs/P1_RECOVERY.md" > "$root/usr/share/doc/teather/RECOVERY.md.gz"
for manual in "$repo"/packaging/man/*.1; do
  gzip -n -9 -c "$manual" > "$root/usr/share/man/man1/$(basename "$manual").gz"
done
find "$root" -type d -exec chmod 0755 {} +
(
  cd "$root"
  find usr -type f -print0 | LC_ALL=C sort -z | xargs -0 md5sum > DEBIAN/md5sums
)
find "$root" -exec touch -h --date="@$source_date_epoch" {} +
export SOURCE_DATE_EPOCH="$source_date_epoch"
mkdir -p "$repo/build/p1"
dpkg-deb --root-owner-group --build "$root" "$package"
actual_arch=$(dpkg-deb -f "$package" Architecture)
[ "$actual_arch" = "$deb_arch" ] || {
  echo "package architecture mismatch: expected $deb_arch, got $actual_arch" >&2
  exit 1
}
echo "$package"
