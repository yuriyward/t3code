#!/usr/bin/env bash
# Puts the harness-instructions patch on an upstream T3 Code tag (or main),
# runs the repo's checks, builds the linux-x64 CLI archive in a container and
# publishes a fork release. See README.md.
#
#   ./update.sh <upstream-tag>             e.g. ./update.sh v0.1.10
#   ./update.sh main                       move harness-instructions/main to upstream main (checks only)
#
# Options:
#   --dry-run       do everything locally; push nothing, publish nothing
#   --repick        cherry-pick again even if harness-instructions/<tag> already exists
#                   (reports whether the result matches the existing branch)
#   --patch <ref>   commit to cherry-pick (default: tip of origin/harness-instructions/main)
#   --no-checks     skip the repo's checks
#
# Env: T3FORK_WORK    working directory (default ~/.cache/t3code-fork)
#      T3FORK_REPO    fork on GitHub (default yuriyward/t3code)
#      T3FORK_MEMORY  container memory cap (default 24g)
# Needs git, gh (logged in, for publishing), podman.
set -euo pipefail

usage() { sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'; exit "${1:-0}"; }
die() { echo "update.sh: $*" >&2; exit 1; }
say() { echo "== $*"; }

target="" dry_run=0 repick=0 patch="" checks=1
while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run) dry_run=1 ;;
    --repick) repick=1 ;;
    --patch) patch="${2:?--patch needs a ref}"; shift ;;
    --no-checks) checks=0 ;;
    -h|--help) usage ;;
    -*) die "unknown option $1" ;;
    *) [ -z "$target" ] || die "one target only"; target="$1" ;;
  esac
  shift
done
[ -n "$target" ] || usage 1

tools_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
work="${T3FORK_WORK:-$HOME/.cache/t3code-fork}"
fork="${T3FORK_REPO:-yuriyward/t3code}"
memory="${T3FORK_MEMORY:-24g}"
repo="$work/repo"
branch="harness-instructions/$target"

# 1. Working clone with both remotes, fresh refs.
if [ ! -d "$repo/.git" ]; then
  say "clone $fork into $repo"
  git clone -q --no-checkout "https://github.com/$fork.git" "$repo"
  git -C "$repo" remote add upstream https://github.com/pingdotgg/t3code.git
fi
g() { git -C "$repo" "$@"; }
say "fetch upstream and fork"
g fetch -q --tags upstream main
g fetch -q --prune origin '+refs/heads/harness-instructions/*:refs/remotes/origin/harness-instructions/*'

if [ "$target" = main ]; then
  base_ref=upstream/main
  build=0
else
  g rev-parse -q --verify "refs/tags/$target^{commit}" >/dev/null || die "upstream has no tag $target"
  base_ref="refs/tags/$target"
  build=1
fi
base="$(g rev-parse "$base_ref^{commit}")"
patch="${patch:-origin/harness-instructions/main}"
patch_commit="$(g rev-parse "$patch^{commit}")"

# 2. The patch branch: reuse the fork's, or cherry-pick the patch onto the base.
existing=""
if g rev-parse -q --verify "refs/remotes/origin/$branch" >/dev/null; then
  existing="$(g rev-parse "refs/remotes/origin/$branch")"
fi
if [ -n "$existing" ] && [ "$repick" = 0 ] && [ "$(g rev-parse "$existing^")" = "$base" ]; then
  head="$existing"
  say "using the fork's $branch ($head), one commit on $target"
else
  say "cherry-pick $patch ($patch_commit) onto $base_ref ($base)"
  pick="$work/pick"
  rm -rf "$pick"
  g worktree prune
  g worktree add -q --detach "$pick" "$base"
  if ! git -C "$pick" -c core.hooksPath=/dev/null cherry-pick --allow-empty "$patch_commit" >"$work/cherry-pick.log" 2>&1; then
    echo
    echo "CONFLICT: the patch does not apply cleanly to $target. Files:"
    git -C "$pick" diff --name-only --diff-filter=U | sed 's/^/  /'
    echo
    echo "Resolve in $pick:"
    echo "  cd $pick && \$EDITOR <files> && git add <files> && git cherry-pick --continue"
    echo "then rerun: $0 $target --patch \$(git -C $pick rev-parse HEAD)"
    exit 2
  fi
  head="$(git -C "$pick" rev-parse HEAD)"
  g worktree remove --force "$pick"
  if [ -n "$existing" ]; then
    if [ "$(g rev-parse "$head^{tree}")" = "$(g rev-parse "$existing^{tree}")" ]; then
      say "cherry-pick result matches the fork's $branch tree"
    else
      say "cherry-pick result differs from the fork's $branch ($existing)"
    fi
  fi
fi
g branch -f "$branch" "$head"

# 3. Checks and build in the container.
build_dir="$work/build-${target//\//-}"
mkdir -p "$work/tools"
rm -rf "$build_dir"
mkdir -p "$build_dir"
git clone -q --no-checkout "$repo" "$build_dir/src"
git -C "$build_dir/src" fetch -q "$repo" "$base_ref:refs/remotes/base/$target" "+$head:refs/heads/build"
git -C "$build_dir/src" checkout -q build
[ "$target" = main ] || git -C "$build_dir/src" tag -f "$target" "$base" >/dev/null
version="${target#v}"
if [ "$checks" = 1 ] || [ "$build" = 1 ]; then
  say "container: checks=$checks build=$build (log: $build_dir/container.log)"
  runner=()
  export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
  if command -v systemd-run >/dev/null && systemd-run --user --scope -q true 2>/dev/null; then
    runner=(systemd-run --user --scope -q -p "MemoryMax=${memory^^}")
  fi
  "${runner[@]}" podman run --rm --memory="$memory" \
    -e "T3_BASE=$( [ "$target" = main ] && echo "base/main" || echo "$target")" \
    -e "T3_VERSION=$version" -e "T3_CHECKS=$checks" -e "T3_BUILD=$build" \
    -v "$build_dir:/work" -v "$work/tools:/work/tools" -v "$tools_dir/build-in-container.sh:/build.sh:ro" \
    docker.io/library/ubuntu:24.04 bash /build.sh >"$build_dir/container.log" 2>&1 \
    || { tail -40 "$build_dir/container.log"; die "container step failed; full log: $build_dir/container.log"; }
  grep -A12 '^check:changed summary' "$build_dir/container.log" || true
fi

if [ "$build" = 0 ]; then
  if [ "$dry_run" = 1 ]; then
    say "dry run: would push $branch = $head"
  else
    g push -q --force-with-lease="$branch:${existing}" origin "$branch:refs/heads/$branch"
    say "pushed $branch = $head"
  fi
  exit 0
fi

# 4. Release assets under the upstream names.
asset="t3-$version-linux-x64.tar.gz"
[ -f "$build_dir/out/$asset" ] || die "build did not produce $asset"
(cd "$build_dir/out" && sha256sum "$asset" >SHA256SUMS && cat SHA256SUMS)

n=1
while gh release view "$target-harness.$n" -R "$fork" >/dev/null 2>&1 || g rev-parse -q --verify "refs/tags/$target-harness.$n" >/dev/null; do
  n=$((n + 1))
done
tag="$target-harness.$n"
notes="$build_dir/notes.md"
cat >"$notes" <<EOF
T3 Code $target (upstream release: https://github.com/pingdotgg/t3code/releases/tag/$target) with one addition:
\`thread.create\` takes an optional \`harnessInstructions\` setting, \`{ "mode": "default" | "none" }\` or
\`{ "mode": "custom", "text": "..." }\`, that keeps, drops or replaces T3 Code's own developer instructions on
the thread's Codex turns. Everything else is upstream $target.

- Source: branch \`$branch\`, commit $head (one commit on $target).
- Asset: \`$asset\` (linux-x64 CLI), same name and layout as upstream; check with \`sha256sum -c SHA256SUMS\`.
- Built in an ubuntu:24.04 container with \`build-in-container.sh\` from the \`fork-tools\` branch.

Unofficial build, not affiliated with the T3 Code project. See the fork README for details.
EOF

if [ "$dry_run" = 1 ]; then
  say "dry run: would push $branch = $head, tag $tag and publish:"
  ls -l "$build_dir/out"
  cat "$notes"
  exit 0
fi

if [ "$existing" != "$head" ]; then
  g push -q --force-with-lease="$branch:${existing}" origin "$branch:refs/heads/$branch"
  say "pushed $branch = $head"
fi
gh release create "$tag" -R "$fork" --target "$head" --title "$tag" --notes-file "$notes" \
  "$build_dir/out/$asset" "$build_dir/out/SHA256SUMS"
say "released https://github.com/$fork/releases/tag/$tag"
