# Workers on pi — bounded memory, files on disk

`nvwa spawn` runs a worker on **pi** (pi-coding-agent) whenever `pi` is on PATH —
that is the default since this backend landed; pass `--agent claude` for deep work, or
set `NVWA_AGENT=claude` to restore the old default for a whole shell. Same tmux
substrate, same `say` / `listen` / `kill`; only the process in the pane changes.

## Why

Measured on this host (2026-12-29):

| | Claude Code pane | pi pane (this backend) |
|---|---|---|
| RSS after a task | median **359 MB**, max 528 MB (11 panes) | **~130 MB** |
| Context growth | grows with the window; a 1M window means ~1M-token contexts | compacts at `contextWindow − 33000` (default 200K window → ~167K) |
| Temp files | shell snapshots and heredocs land under `$TMPDIR`, often the RAM-backed `/tmp` | `TMPDIR` is forced to `$ROOT/tmp` on disk; sessions live in `$ROOT/agents/<name>/` |
| Left-over processes | panes stay resident | `nvwa run` is one-shot: the process exits when the mission is done |

A Claude Code pane is the right tool for deep work; a pi pane is the right tool for
the many mechanical workers a swarm dispatches. Mix them: `--agent claude` for the
reviewer, `--agent pi` for the eight workers.

## What it does

For each worker, nvwa writes an agent directory `$ROOT/agents/<name>/`:

- `settings.json` — compaction on: `reserveTokens` 33000, `keepRecentTokens` 20000,
  tools `read bash edit write grep find ls`. This is the whole memory trick: the
  context is bounded, so the process is bounded.
- `models.json` — one provider built from the environment (default: `kimi` at
  `https://hub.oaifree.com`, model `kimi-k3.2-flash`, `contextWindow` 200000,
  `maxTokens` 32768). The API key is **referenced by name** (`"${NVWA_PI_API_KEY}"`)
  and resolved from the process environment at run time — nvwa never writes a key
  to disk.
- `launch.sh` — sourced channel env (0600 file), `PI_CODING_AGENT_DIR`, `TMPDIR`,
  `PI_OFFLINE=1` (skips the update banner that otherwise swallows the first Enter),
  then `exec pi --model <provider>/<model>`.
- `mission.md` — the mission text. tmux mangles sends over ~3k chars and pi folds
  long pastes, so the pane only receives a one-line pointer: *Read mission.md …*.

Readiness and submission checks are pi-aware: pi has no `❯` prompt, so a pane is
ready when its status line shows the model id and the context gauge
(`0.0%/200k (auto) … kimi-k3.2-flash`), and the input is empty when the area between
the two bottom border lines is blank.

## Environment

| Variable | Default | Meaning |
|---|---|---|
| `NVWA_PI_PROVIDER` | `kimi` | provider id in `models.json` |
| `NVWA_PI_BASE_URL` | `https://hub.oaifree.com` | Anthropic-compatible endpoint |
| `NVWA_PI_MODEL` | `kimi-k3.2-flash` | model id on that endpoint |
| `NVWA_PI_API_KEY` | — | the key; `models.json` references it by name |
| `NVWA_PI_CONTEXT_WINDOW` | `200000` | effective window; compaction at window − reserve |
| `NVWA_PI_MAX_TOKENS` | `32768` | per-turn output cap |
| `NVWA_PI_RESERVE` / `NVWA_PI_KEEP` | `33000` / `20000` | compaction reserve / tokens kept verbatim |
| `NVWA_CHANNEL_ENV` | `$ROOT/channel.env`, else `~/.nvwa/channel.env` | 0600 file sourced in the pane before launch (`NVWA_PI_API_KEY=…`); explicit path wins, then project, then user-level |
| `NVWA_PI_BIN` | `pi` | pi binary (needs pi ≥ 1.8 on PATH) |

Setup once per user (a project may override with its own `$ROOT/channel.env`):

```bash
umask 077; mkdir -p ~/.nvwa
printf 'NVWA_PI_API_KEY=%s\n' "<key>" > ~/.nvwa/channel.env
```

Then, from any project:

```bash
nvwa spawn --name w1 --mission "read the graph, work on intent i001"      # pi worker
nvwa say w1 "what did you find?"
nvwa run --name once --mission "summarize docs/ into one page"     # exits when done
```

## Boundary with the product

This backend carries **no product logic**: no sapper CLI, no doctrine, no missions,
nothing from the Sapper images. It reuses only the generic idea the product's
pi-overlay validated — a bounded context window with compaction is what keeps a pi
worker small — and implements it in ~130 lines of plain bash. Keep it that way.

## Tests

`bash tests/test_pi_agent.sh` — offline: generated settings/models, no key on disk,
override handling, readiness and input-empty predicates on captured pane shapes.
