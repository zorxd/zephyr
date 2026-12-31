# zorxd/zephyr main: how it is maintained

`main` on the fork is not developed on directly. It is **rebuilt** from scratch:
upstream `main`, plus every entry of [integration.txt](integration.txt) merged in order
with `--no-ff`. Nothing exists only in `main`: every change lives in a PR branch or in a
`topic/*` branch.

## Rebuild

```bash
./rebuild.sh status      # PRs merged or closed upstream? topics whose deps changed?
./rebuild.sh build       # branch "integration" in ~/zephyrproject/scratch/wt-integ
./rebuild.sh twister     # build-only check on the Microchip boards
./rebuild.sh push        # force-push to fork main, tag integ/<date>, push the topics
```

`build` stops on a conflict that git rerere does not know yet: resolve it in the
worktree, `git add`, `git commit --no-edit`, then `./rebuild.sh continue`. rerere
(enabled in `~/zephyrproject/zephyr`) records the resolution, so the next rebuild
replays it.

The old `main` is never needed again: each push is also tagged `integ/<date>`. Point
anything that must stay stable (the testsg41 Zephyr worktree, a west manifest) at a
tag, not at `main`.

## Day-to-day

- **PR merged upstream or closed:** `status` says so; delete its line.
- **New PR:** add a `pr <number>` line.
- **New work without a PR:** commit it on a `topic/<name>` branch, add a `topic` line.
  If it needs PRs that are not upstream yet, list them as deps (`pr:<number>`, or
  another topic). Opening a PR for a topic later: push the branch, open the PR, and turn
  the `topic` line into a `pr` line.
- **A dep changed** (PR amended or rebased): `./rebuild.sh refresh topic/<name>` puts the
  topic's own commits on current upstream `main` plus its deps (stops on a conflict like
  `git rebase`). Run it from time to time anyway to keep topics on a recent upstream.
- **Someone else's PR you need:** add it as a `pr` line, like #124535 or #125995.

## Notes

- `hal_microchip`: the manifest uses the official c8e4857, which has the CA70 files
  (`topic/pic32cz-ca70-official-hal`); upstream Zephyr still uses an older one. For a local
  build, the module checkout in `~/zephyrproject/modules/hal/microchip` must be at that
  revision. Drop the topic with #125849, once #127818 is merged.
- A topic's "own commits" are its first-parent commits above upstream, without merge
  commits. Keep the dep merges at the bottom of the topic (which `refresh` does).
- History, 2026-12-16: `main` was rebuilt from upstream by cherry-picking; the previous
  `main` is on the fork as `backup/main-2026-11-24`.
