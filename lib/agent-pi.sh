#!/usr/bin/env bash
# agent-pi.sh — run nvwa workers on pi (pi-coding-agent) instead of Claude Code.
#
# Why: a Claude Code pane sits at 350–500 MB RSS and grows with its context; a pi
# pane with a bounded context window sits at ~130 MB and compacts instead of growing.
# pi also keeps its sessions and temp files wherever we point them, so nothing lands
# on a RAM-backed /tmp.
#
# What this file is NOT: it carries no product logic — no sapper CLI, no doctrine,
# no missions. Only the generic pi runtime bits: a bounded-context settings.json and a
# provider models.json generated from the environment. Keys are referenced by name
# ("$NVWA_PI_API_KEY") inside models.json and resolved from the process environment
# at run time, so no key is ever written to disk by nvwa.
#
# Environment (all optional):
#   NVWA_PI_PROVIDER        provider id written to models.json      (default: kimi)
#   NVWA_PI_BASE_URL        Anthropic-compatible endpoint           (default: https://hub.oaifree.com)
#   NVWA_PI_MODEL           model id on that endpoint               (default: kimi-k3.2-flash)
#   NVWA_PI_API_KEY         the key (name is what models.json references)
#   NVWA_PI_CONTEXT_WINDOW  effective context window in tokens      (default: 200000)
#   NVWA_PI_MAX_TOKENS      per-turn output cap                     (default: 32768)
#   NVWA_PI_RESERVE         compaction reserve                      (default: 33000)
#   NVWA_PI_KEEP            tokens kept verbatim after compaction   (default: 20000)
#   NVWA_CHANNEL_ENV        0600 file sourced before launch to export the key
#                           (default: $ROOT/channel.env, else ~/.nvwa/channel.env)
#   NVWA_PI_BIN             pi binary                               (default: pi on PATH)

pi_is_agent() { [[ "$1" == "pi" || "$1" == pi\ * ]]; }

# nvwa defines log/die; when this lib is sourced on its own (tests), provide the same.
command -v die >/dev/null 2>&1 || die() { printf '[nvwa] ERROR: %s\n' "$*" >&2; exit 1; }

pi_agent_dir()  { printf '%s/agents/%s' "$ROOT" "$1"; }
pi_work_dir()   { printf '%s/work/%s'   "$ROOT" "$1"; }
pi_tmp_dir()    { printf '%s/tmp'        "$ROOT"; }

# pi_prepare <name> — materialize the agent dir: settings.json (bounded context),
# models.json (provider from env), work dir, launch script. Prints nothing.
pi_prepare() {
  local name="$1" dir work tmp
  dir="$(pi_agent_dir "$name")"; work="$(pi_work_dir "$name")"; tmp="$(pi_tmp_dir)"
  mkdir -p "$dir" "$work" "$tmp"
  chmod 700 "$dir" "$tmp"

  local cw="${NVWA_PI_CONTEXT_WINDOW:-200000}" mt="${NVWA_PI_MAX_TOKENS:-32768}"
  local reserve="${NVWA_PI_RESERVE:-33000}" keep="${NVWA_PI_KEEP:-20000}"
  [[ "$cw" =~ ^[0-9]+$ && "$mt" =~ ^[0-9]+$ && "$reserve" =~ ^[0-9]+$ && "$keep" =~ ^[0-9]+$ ]] \
    || die "pi: NVWA_PI_CONTEXT_WINDOW/MAX_TOKENS/RESERVE/KEEP must be integers"

  cat > "$dir/settings.json" <<EOF
{
  "_comment": "nvwa pi worker: bounded context — compaction at contextWindow - reserveTokens, keep the newest keepRecentTokens",
  "compaction": { "enabled": true, "reserveTokens": $reserve, "keepRecentTokens": $keep },
  "defaultTools": ["read", "bash", "edit", "write", "grep", "find", "ls"]
}
EOF

  local provider="${NVWA_PI_PROVIDER:-kimi}" base="${NVWA_PI_BASE_URL:-https://hub.oaifree.com}"
  local model="${NVWA_PI_MODEL:-kimi-k3.2-flash}" keyref='${NVWA_PI_API_KEY}'
  cat > "$dir/models.json" <<EOF
{
  "\$schema": "https://pi.dev/schemas/models.schema.json",
  "providers": {
    "$provider": {
      "baseUrl": "$base",
      "api": "anthropic-messages",
      "apiKey": "$keyref",
      "authHeader": true,
      "models": [
        {"id": "$model", "name": "$model", "reasoning": true, "input": ["text"],
         "contextWindow": $cw, "maxTokens": $mt}
      ]
    }
  }
}
EOF

  # Launch script: the channel env file (0600) is sourced here, inside the pane's
  # process — the key lives in that process's environment only.
  local chan; chan="$(pi_channel_env)"
  cat > "$dir/launch.sh" <<EOF
#!/usr/bin/env bash
set -a; [ -f "$chan" ] && source "$chan"; set +a
export PI_CODING_AGENT_DIR="$dir" TMPDIR="$tmp" PI_OFFLINE=1
cd "$work" && exec ${NVWA_PI_BIN:-pi} --model $provider/$model
EOF
  chmod 700 "$dir/launch.sh"
}

# pi_channel_env — where the key lives: an explicit NVWA_CHANNEL_ENV, else the
# project's $ROOT/channel.env, else the user-level ~/.nvwa/channel.env (0600). The file
# is only ever sourced inside the pane's process; nvwa never reads it itself.
pi_channel_env() {
  if [[ -n "${NVWA_CHANNEL_ENV:-}" ]]; then printf '%s' "$NVWA_CHANNEL_ENV"
  elif [[ -f "$ROOT/channel.env" ]]; then printf '%s/channel.env' "$ROOT"
  else printf '%s/.nvwa/channel.env' "$HOME"; fi
}

# pi_launch_cmd <name> — the tmux command for a pi window (mirrors the claude shape).
pi_launch_cmd() {
  printf '%s 2>&1; echo NVWA_PANE_EXITED; exec sleep infinity' "$(pi_agent_dir "$1")/launch.sh"
}

# pi_ready <pane-text> — pi's TUI has no "❯" prompt; it is ready when its status line
# shows the model id and the context gauge, e.g. "0.0%/200k (auto)   kimi-k3.2-flash • medium".
pi_ready() {
  printf '%s' "$1" | grep -qE '[0-9.]+%/[0-9.]+[kKmM]? \(auto\)' \
    && printf '%s' "$1" | grep -qF -- "${NVWA_PI_MODEL:-kimi-k3.2-flash}"
}

# pi_input_empty <pane-text> — pi's input area sits between two border lines at the
# bottom of the pane: an upper border (plain "────" when idle, "── ⠹ Working ────"
# while busy) and the plain separator above the cwd/status lines. Typed text shows
# up between those two lines, so the input is empty iff everything between them is blank.
pi_input_empty() {
  printf '%s\n' "$1" | awk '
    /^──/ { b2 = b1; b1 = NR }
    { line[NR] = $0 }
    END {
      if (!b1 || !b2 || b2 >= b1) { exit 1 }
      for (i = b2 + 1; i < b1; i++) if (line[i] ~ /[^[:space:]]/) exit 1
      exit 0
    }'
}

# pi_mission_text <name> — pi folds long pastes and tmux mangles >3k-char sends, so
# the mission goes to a file and the pane gets a one-line pointer.
pi_mission_file() { printf '%s/mission.md' "$(pi_agent_dir "$1")"; }
pi_mission_text() { printf 'Read mission.md in your working directory and carry it out fully. Report back in one line when done.'; }

# pi_run_one_shot <name> <mission-text> — non-interactive: `pi -p` processes the
# prompt and exits, so the process releases its memory; output goes to stdout and
# $ROOT/agents/<name>/out.log. Same env/launch preparation as the interactive pane.
pi_run_one_shot() {
  local name="$1" mission="$2"
  pi_prepare "$name"
  printf '%s\n' "$mission" > "$(pi_mission_file "$name")"
  local dir; dir="$(pi_agent_dir "$name")"
  local chan; chan="$(pi_channel_env)"
  ( set -a; [ -f "$chan" ] && source "$chan"; set +a
    export PI_CODING_AGENT_DIR="$dir" TMPDIR="$(pi_tmp_dir)"
    cd "$(pi_work_dir "$name")" && ${NVWA_PI_BIN:-pi} -p --model "${NVWA_PI_PROVIDER:-kimi}/${NVWA_PI_MODEL:-kimi-k3.2-flash}" "$(pi_mission_text "$name")" 2>&1 | tee "$dir/out.log" )
}
