#!/usr/bin/env bash
# Runs inside an ubuntu:24.04 container with the build directory mounted at /work:
#   /work/src    git checkout of the branch to build (the upstream tag is present)
#   /work/tools  caches (Node, Rust, npm, pnpm store), kept between runs
#   /work/out    the CLI archive, written here
# Env: T3_BASE  upstream ref the patch sits on (checks compare against it)
#      T3_VERSION  version without the leading v (build only)
#      T3_CHECKS=1 run the repo's checks for the changed files
#      T3_BUILD=1  build and smoke-test the linux-x64 CLI archive the way the
#                  upstream release workflow does
set -euo pipefail
base="${T3_BASE:?}"
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y -qq curl ca-certificates git xz-utils patchelf libatomic1 build-essential python3 >/dev/null
git config --global --add safe.directory /work/src

node_version="$(sed -n 's/.*"node": "\([0-9.]*\)".*/\1/p' /work/src/package.json | head -1)"
mkdir -p /work/tools
if [ ! -x "/work/tools/node-v$node_version-linux-x64/bin/node" ]; then
  curl -fsSL -o /tmp/node.tar.xz "https://nodejs.org/dist/v$node_version/node-v$node_version-linux-x64.tar.xz"
  curl -fsSL -o /tmp/SHASUMS256.txt "https://nodejs.org/dist/v$node_version/SHASUMS256.txt"
  (cd /tmp && grep " node-v$node_version-linux-x64.tar.xz\$" SHASUMS256.txt | sed 's/node-v.*/node.tar.xz/' | sha256sum -c -)
  tar -xJf /tmp/node.tar.xz -C /work/tools
fi
export PATH="/work/tools/node-v$node_version-linux-x64/bin:$PATH"
export RUSTUP_HOME=/work/tools/rustup CARGO_HOME=/work/tools/cargo
if [ "${T3_BUILD:-0}" = 1 ] && [ ! -x /work/tools/cargo/bin/cargo ]; then
  curl -fsSL https://sh.rustup.rs | sh -s -- -y --profile minimal --default-toolchain stable --no-modify-path
fi
export PATH="/work/tools/cargo/bin:$PATH"

cd /work/src
export npm_config_cache=/work/tools/npm-cache
# The store lives in the cache; passing it per install keeps pnpm-workspace.yaml untouched.
pnpm() { npx -y "$(node -p 'require("./package.json").packageManager')" "$@"; }
export PATH="/work/src/node_modules/.bin:$PATH"

if [ "${T3_CHECKS:-0}" = 1 ]; then
  echo "== install (all workspaces, for the checks)"
  pnpm install --frozen-lockfile --store-dir /work/tools/pnpm-store
  git diff --quiet || { git status --short; echo "install changed tracked files" >&2; exit 1; }
  echo "== checks: vp run check:changed $base"
  vp run check:changed "$base"
fi

if [ "${T3_BUILD:-0}" = 1 ]; then
  version="${T3_VERSION:?}"
  echo "== install (release filters)"
  pnpm install --frozen-lockfile --store-dir /work/tools/pnpm-store --filter=t3... --filter=@t3tools/web... --filter=@t3tools/desktop... --filter=@t3tools/scripts...
  echo "== build t3 $version linux-x64"
  node scripts/update-release-package-versions.ts "$version"
  export T3CODE_TELEMETRY_CHANNEL=dev
  vp run build:desktop:bundle
  node scripts/apply-web-brand-assets.ts production apps/server/dist/client
  cargo build --locked --release --manifest-path native/resource-monitor/Cargo.toml --target x86_64-unknown-linux-gnu
  rm -rf /work/resource-monitor /work/out
  mkdir -p /work/resource-monitor/linux-x64
  cp native/resource-monitor/target/x86_64-unknown-linux-gnu/release/t3-resource-monitor /work/resource-monitor/linux-x64/
  node apps/server/scripts/cli.ts build-exe --verbose
  node scripts/build-cli-archive.ts --platform linux --arch x64 --version "$version" \
    --resource-monitor-dir /work/resource-monitor --output-dir /work/out
  node scripts/smoke-cli-archive.ts --archive /work/out/* --expect-version "$version"
  git checkout -- .
fi
