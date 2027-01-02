#!/usr/bin/env bash
# Builds our SideStore into SideStore-prova.ipa, unsigned. Run on a Mac from the root of the repository, with submodules.
# Used by the workflow of this fork (GitHub's Macs) and by the one in the private repository that owns the home Mac:
# a self-hosted runner must never serve this public repository. Missing tools go to $TOOLS, nothing is installed on the Mac.
set -euo pipefail
TOOLS=${TOOLS:-${RUNNER_TEMP:-/tmp}/sidestore-tools}
mkdir -p "$TOOLS/bin" build/logs
export PATH="$TOOLS/bin:$PATH"

if ! command -v ldid > /dev/null; then
  curl -fsSL -o "$TOOLS/bin/ldid" "https://github.com/ProcursusTeam/ldid/releases/download/v2.1.5-procursus7/ldid_macosx_$(uname -m)"
  chmod +x "$TOOLS/bin/ldid"
fi
if ! command -v rustup > /dev/null; then
  export CARGO_HOME="$TOOLS/cargo" RUSTUP_HOME="$TOOLS/rustup" PATH="$TOOLS/cargo/bin:$PATH"
  command -v rustup > /dev/null || curl -fsSL https://sh.rustup.rs | sh -s -- -y --no-modify-path --profile minimal
fi

# em_proxy, in the version minimuxer asks for, with our patch
tag=$(sed -nE 's#^ *url: "https://github.com/SideStore/em_proxy/releases/download/([^/]+)/.*#\1#p' Dependencies/minimuxer/Package.swift)
echo "em_proxy: $tag"; [ -n "$tag" ]
rm -rf em_proxy Dependencies/minimuxer/EMProxy.xcframework
git clone -q --depth 1 --branch "$tag" https://github.com/SideStore/em_proxy
(
  cd em_proxy
  git apply ../prova/em_proxy.patch
  rustup target add aarch64-apple-ios
  BINDGEN_EXTRA_CLANG_ARGS="--sysroot=$(xcrun --sdk iphoneos --show-sdk-path)" \
    IPHONEOS_DEPLOYMENT_TARGET=15.0 cargo build --release --target aarch64-apple-ios
  xcodebuild -create-xcframework \
    -library target/aarch64-apple-ios/release/libem_proxy.a -headers include \
    -output ../Dependencies/minimuxer/EMProxy.xcframework
)
python3 - <<'PY'
import re
p = 'Dependencies/minimuxer/Package.swift'
s = open(p).read()
s, n = re.subn(r'url: "https://github.com/SideStore/em_proxy/[^"]*",\s*checksum: "[0-9a-f]+"', 'path: "EMProxy.xcframework"', s)
assert n == 1, n
open(p, 'w').write(s)
PY

# Say which app signs in (-20970)
git -C Dependencies/SideSign apply "$PWD/prova/sidesign.patch"

# The time, so that a later build is always an update, whichever Mac made it
version="$(python3 scripts/ci/workflow.py get-marketing-version)-prova.$(date -u +%Y%m%d%H%M)+$(git rev-parse --short HEAD)"
python3 scripts/ci/workflow.py set-marketing-version "$version"
NSUnbufferedIO=YES make -B build > build/logs/build.log 2>&1 || { grep -E "error:|\*\* " build/logs/build.log | sort -u | head -40; exit 1; }
make fakesign
make ipa

app=SideStore.xcarchive/Products/Applications/SideStore.app
grep -q "EMP socket rebound" -r "$app"
grep -q "cirolosapio/SideStore/salotto/prova/catalogo.json" -r "$app"
[ "$(plutil -extract BGTaskSchedulerPermittedIdentifiers.0 raw "$app/Info.plist")" = com.SideStore.SideStore.renew ]
# Without it, a SideStore that signs itself can no longer read the account saved by the one the PC signed
ldid -e "$app/SideStore" | grep -F "XYZ0123456.*" > /dev/null
mv SideStore.ipa SideStore-prova.ipa
echo "$version"
shasum -a 256 SideStore-prova.ipa
