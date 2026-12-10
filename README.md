# t3code with per-thread harness instructions

An unofficial fork of [T3 Code](https://github.com/pingdotgg/t3code) that adds one option and otherwise
tracks upstream releases. It is not affiliated with the T3 Code project.

## What it adds

`thread.create` takes an optional `harnessInstructions` setting that the thread keeps:

- absent or `{ "mode": "default" }`: upstream behaviour.
- `{ "mode": "none" }`: the thread's Codex turns carry none of T3 Code's own developer instructions.
- `{ "mode": "custom", "text": "..." }`: your text (up to 16,000 characters) replaces them, split into entries
  under Codex's per-entry size cap.

Only the instruction text changes. The T3 Code MCP session and all its tools stay available in every mode.
Other providers ignore the setting, and subagent or fork child threads do not inherit it.

```json
{
  "type": "thread.create",
  "commandId": "...",
  "threadId": "...",
  "projectId": "...",
  "title": "Example",
  "modelSelection": { "instanceId": "codex", "model": "..." },
  "runtimeMode": "full-access",
  "interactionMode": "default",
  "branch": null,
  "worktreePath": null,
  "harnessInstructions": { "mode": "none" }
}
```

## Branches and releases

- `harness-instructions/<upstream tag>`: the upstream tag plus one commit, the patch.
- `harness-instructions/main`: the same commit on upstream `main`; the source the next tag is picked from.
- `fork-tools` (default branch): this README, `update.sh` and `build-in-container.sh`.
- `main`: a plain copy of upstream; not used.
- Releases `<upstream tag>-harness.<n>` carry the linux-x64 CLI archive under the upstream asset name
  (`t3-<version>-linux-x64.tar.gz`) and a `SHA256SUMS`, so a script that fetches the upstream release can point
  at a fork release instead:

  ```sh
  release=https://github.com/yuriyward/t3code/releases/download/v0.1.9-harness.1
  curl -fLO "$release/SHA256SUMS" -fLO "$release/t3-0.1.9-linux-x64.tar.gz"
  sha256sum -c SHA256SUMS
  ```

Releases are built locally in an `ubuntu:24.04` container the way the upstream release workflow builds the CLI
archive. GitHub Actions are disabled on this fork.

## Updating to a new upstream release

```sh
git clone -b fork-tools https://github.com/yuriyward/t3code.git t3code-fork-tools
cd t3code-fork-tools
./update.sh v0.1.10 --dry-run   # cherry-pick, checks, build; publishes nothing
./update.sh v0.1.10             # the same, then pushes the branch and publishes v0.1.10-harness.1
./update.sh main                # move harness-instructions/main onto upstream main (checks only)
```

`update.sh <tag>` fetches upstream, creates `harness-instructions/<tag>` by cherry-picking the patch commit
(tip of `harness-instructions/main`) onto the tag, runs `vp run check:changed <tag>` and builds and smoke-tests
the CLI archive in a podman container, then pushes the branch and publishes the release with short notes.
A rerun for a tag that already has a release publishes the next `-harness.<n>`.
If the cherry-pick conflicts it stops, names the files and the worktree to resolve them in, and prints the
command to continue with the resolved commit (`--patch <sha>`). Afterwards, move `harness-instructions/main`
with `./update.sh main` so the next update starts from a commit that applies.

Needs git, podman and gh logged in to the fork's owner. Working files go to `~/.cache/t3code-fork`
(`T3FORK_WORK`); see `./update.sh --help` for options.

## Retirement

Upstream discussion of the same option: https://github.com/pingdotgg/t3code/discussions/52183.
If upstream adds it, this fork stops publishing releases and points to the upstream ones.

## License

T3 Code's license applies: see `LICENSE` on any `harness-instructions/*` branch.
