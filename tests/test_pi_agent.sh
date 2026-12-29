#!/usr/bin/env bash
# test_pi_agent.sh — offline checks for the pi worker backend (no network, no tmux).
# Usage: bash tests/test_pi_agent.sh   (exit 0 = all pass)
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(mktemp -d)"
trap 'rm -rf "$ROOT"' EXIT
pass=0; fail=0
ok()   { pass=$((pass+1)); echo "PASS $1"; }
bad()  { fail=$((fail+1)); echo "FAIL $1"; }

# the lib expects ROOT in the environment (nvwa sets it before sourcing)
source "$HERE/../lib/agent-pi.sh"

# 1. pi_prepare materializes settings/models/launch with bounded context and no key on disk
NVWA_PI_API_KEY="secret-should-not-leak" pi_prepare w1
d="$ROOT/agents/w1"
[[ -f "$d/settings.json" && -f "$d/models.json" && -x "$d/launch.sh" ]] && ok "files created" || bad "files missing"
python3 - "$d/settings.json" <<'PY' && ok "settings: compaction bounded" || bad "settings: compaction"
import json,sys; s=json.load(open(sys.argv[1])); c=s.get("compaction",{})
sys.exit(0 if c.get("enabled") is True and c.get("reserveTokens")==33000 and c.get("keepRecentTokens")==20000 else 1)
PY
python3 - "$d/models.json" <<'PY' && ok "models: providers.<kimi> with bounded window" || bad "models: schema"
import json,sys; m=json.load(open(sys.argv[1])); p=m["providers"]["kimi"]
sys.exit(0 if p["api"]=="anthropic-messages" and p["apiKey"]=="${NVWA_PI_API_KEY}" and p["models"][0]["contextWindow"]==200000 else 1)
PY
grep -rq "secret-should-not-leak" "$ROOT" && bad "key leaked to disk" || ok "no key on disk (referenced by name only)"
grep -q 'PI_CODING_AGENT_DIR=.* TMPDIR=.* PI_OFFLINE=1' "$d/launch.sh" && ok "launch: agent dir + tmp on disk, offline (no update banner)" || bad "launch: env"
grep -q 'exec pi --model kimi/kimi-k3.2-flash' "$d/launch.sh" && ok "launch: provider/model" || bad "launch: model line"
[[ "$(stat -c %a "$d")" == "700" ]] && ok "agent dir is 700" || bad "agent dir mode"

# 2. overrides
NVWA_PI_MODEL="other-model" NVWA_PI_CONTEXT_WINDOW=100000 NVWA_PI_RESERVE=10000 pi_prepare w2
grep -q '"contextWindow": 100000' "$ROOT/agents/w2/models.json" && ok "override: context window" || bad "override: context window"
grep -q '"reserveTokens": 10000' "$ROOT/agents/w2/settings.json" && ok "override: reserve" || bad "override: reserve"
grep -q 'kimi/other-model' "$ROOT/agents/w2/launch.sh" && ok "override: model" || bad "override: model"
( NVWA_PI_CONTEXT_WINDOW=abc pi_prepare w3 ) 2>/dev/null && bad "non-integer window accepted" || ok "non-integer window refused"

# 3. readiness / input-empty predicates on captured pane shapes
pi_ready "$(printf '%s\n' '~/.x/work' '0.0%/200k (auto)          kimi-k3.2-flash • medium')" && ok "pi_ready: idle status line" || bad "pi_ready: idle"
pi_ready "$(printf '%s\n' 'Warning: models.json error' 'NVWA_PANE_EXITED')" && bad "pi_ready: dead pane counted ready" || ok "pi_ready: dead pane not ready"
pi_input_empty "$(printf '%s\n' '── ⠹ Working ──────�' '────────────' '~/w' '0.0%/200k (auto)')" && ok "input_empty: busy, nothing typed" || bad "input_empty: busy"
pi_input_empty "$(printf '%s\n' '──────�' 'Read mission.md please' '────────────' '~/w' '0.0%/200k (auto)')" && bad "input_empty: typed text counted empty" || ok "input_empty: typed text detected"
pi_input_empty "$(printf '%s\n' '────────────' '' '────────────' '~/w' '0.0%/200k (auto)')" && ok "input_empty: idle, nothing typed" || bad "input_empty: idle"
pi_input_empty "$(printf '%s\n' 'no borders here')" && bad "input_empty: no borders counted empty" || ok "input_empty: no borders -> not empty"

# 3b. channel env resolution: explicit > $ROOT/channel.env > ~/.nvwa/channel.env
( unset NVWA_CHANNEL_ENV; ROOT="$ROOT"
  [[ "$(pi_channel_env)" == "$HOME/.nvwa/channel.env" ]] ) && ok "channel env: falls back to user-level" || bad "channel env: fallback"
( export NVWA_CHANNEL_ENV=/tmp/x.env; [[ "$(pi_channel_env)" == /tmp/x.env ]] ) && ok "channel env: explicit wins" || bad "channel env: explicit"
touch "$ROOT/channel.env"; ( unset NVWA_CHANNEL_ENV; [[ "$(pi_channel_env)" == "$ROOT/channel.env" ]] ) && ok "channel env: project-level wins over user-level" || bad "channel env: project-level"; rm -f "$ROOT/channel.env"

# 4. agent detection + mission pointer
pi_is_agent pi && pi_is_agent "pi --model x" && ok "pi_is_agent" || bad "pi_is_agent"
pi_is_agent claude && bad "claude detected as pi" || ok "claude is not pi"
[[ "$(pi_mission_text w1)" == Read\ mission.md* ]] && ok "mission pointer is short" || bad "mission pointer"

# 5. launch command shape mirrors the claude one (exit marker + sleep infinity)
cmd="$(pi_launch_cmd w1)"
[[ "$cmd" == *"NVWA_PANE_EXITED"* && "$cmd" == *"sleep infinity"* ]] && ok "launch cmd keeps exit marker" || bad "launch cmd"

echo "PASS=$pass FAIL=$fail"
(( fail == 0 ))
