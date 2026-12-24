#!/usr/bin/env bash
# Set up a Telegram bot on a Raspberry Pi Zero 2 W: ZeroClaw + free-llm-proxy-router.
#
#   bash setup.sh          install, or update an existing install
#   bash setup.sh --help
#
# Safe to run again: it updates the two programs and never overwrites your keys
# (~/.free-llm-proxy-router/.env) or your bot config (~/.zeroclaw/config.toml).
#
# It asks for what it needs. To run without questions, set these first:
#   GROQ_API_KEY GEMINI_API_KEY OPENROUTER_API_KEY   at least one
#   TELEGRAM_BOT_TOKEN TELEGRAM_USER_ID
#   VOICE=yes|no         voice messages; "yes" sends recordings to Groq
#   ZEROCLAW_VERSION     default 0.9.1, the version this config was tested with
#   PROXY_VERSION        default: latest release
set -euo pipefail
umask 022

ZEROCLAW_VERSION=${ZEROCLAW_VERSION:-0.9.1}
PROXY_VERSION=${PROXY_VERSION:-}
PORT=8080

# Paths and URLs can be overridden for tests.
ZEROCLAW_RELEASES=${ZEROCLAW_RELEASES:-https://github.com/zeroclaw-labs/zeroclaw/releases}
PROXY_RELEASES=${PROXY_RELEASES:-https://github.com/kaiser-data/free-llm-proxy-router/releases}
BIN_DIR=${BIN_DIR:-/usr/local/bin}
PROXY_ROOT=${PROXY_ROOT:-/opt/free-llm-proxy-router}
UNIT_DIR=${UNIT_DIR:-/etc/systemd/system}
SUDO=${SUDO-sudo}
SYSTEMCTL=${SYSTEMCTL:-systemctl}
WAIT=${WAIT:-60}
ENV_FILE=$HOME/.free-llm-proxy-router/.env
ZC_DIR=$HOME/.zeroclaw
ZC_CONFIG=$ZC_DIR/config.toml

say()  { printf '%s\n' "$*"; }
step() { printf '\n== %s\n' "$*"; }
die()  { printf 'setup: %s\n' "$*" >&2; exit 1; }

ask() { # variable prompt [secret]: keep a value from the environment, else ask
  local value=${!1:-}
  if [ -z "$value" ] && [ -t 0 ]; then
    if [ "${3:-}" = secret ]; then read -rsp "$2: " value; echo; else read -rp "$2: " value; fi
  fi
  printf -v "$1" '%s' "$value"
}

# Values end up in config files, so only accept characters that cannot break out.
check() { # name value pattern
  [[ $2 =~ $3 ]] || die "$1 does not look right, nothing was changed"
}

fetch() { curl -fsSL --retry 3 -m 900 -o "$2" "$1" || die "download failed: $1"; }

verify() { # file sums-file
  local want have
  want=$(awk -v f="$(basename "$1")" '$2 == f || $2 == "*" f {print $1}' "$2")
  [ -n "$want" ] || die "$(basename "$1") is not listed in the checksums"
  have=$(sha256sum "$1" | cut -d' ' -f1)
  [ "$want" = "$have" ] || die "checksum mismatch for $(basename "$1"), nothing was installed"
}

swap_in() { # new-file name: replace by rename, so a running program is not disturbed
  $SUDO install -m 755 "$1" "$BIN_DIR/$2.new"
  $SUDO mv -f "$BIN_DIR/$2.new" "$BIN_DIR/$2"
}

wait_for_proxy() {
  local end=$((SECONDS + WAIT))
  while [ $SECONDS -lt $end ]; do
    curl -fsS -m 3 -o /dev/null "http://127.0.0.1:$PORT/v1/models" 2>/dev/null && return 0
    sleep 1
  done
  return 1
}

case "${1:-}" in
  "") ;;
  -h|--help) sed -n '2,16s/^# \{0,1\}//p' "$0"; exit 0 ;;
  *) die "unknown argument '$1' (try --help)" ;;
esac

step "Checks"
[ "$(id -u)" -ne 0 ] || die "run this as your normal user, not as root (it calls sudo itself)"
[ "$(uname -s)" = Linux ] || die "this is for Raspberry Pi OS (Linux)"
[ "$(uname -m)" = aarch64 ] || die "needs the 64-bit Raspberry Pi OS, this is $(uname -m)"
for tool in curl tar awk sha256sum "$SYSTEMCTL"; do
  command -v "$tool" >/dev/null || die "missing: $tool"
done
if "$SYSTEMCTL" is-active --quiet picoclaw-agent.service 2>/dev/null; then
  die "picoclaw-agent.service is running. Telegram allows one program per bot token. Stop it first:
  sudo systemctl disable --now picoclaw-agent.service"
fi
say "OK"

step "Your keys"
new_env=no new_config=no
if [ -f "$ENV_FILE" ]; then
  say "Keeping $ENV_FILE"
else
  new_env=yes
  say "At least one free key. Press Enter to skip one. Input stays hidden."
  ask GROQ_API_KEY       "Groq key       (https://console.groq.com/keys)" secret
  ask GEMINI_API_KEY     "Gemini key     (https://aistudio.google.com/app/apikey)" secret
  ask OPENROUTER_API_KEY "OpenRouter key (https://openrouter.ai/keys)" secret
  [ -n "$GROQ_API_KEY$GEMINI_API_KEY$OPENROUTER_API_KEY" ] || die "need at least one key"
  for name in GROQ_API_KEY GEMINI_API_KEY OPENROUTER_API_KEY; do
    [ -z "${!name}" ] || check "$name" "${!name}" '^[A-Za-z0-9._-]+$'
  done
fi

if [ -f "$ZC_CONFIG" ]; then
  say "Keeping $ZC_CONFIG"
else
  new_config=yes
  ask TELEGRAM_BOT_TOKEN "Telegram bot token (from @BotFather)" secret
  ask TELEGRAM_USER_ID   "Your numeric Telegram user ID (only this person can use the bot)"
  check TELEGRAM_BOT_TOKEN "$TELEGRAM_BOT_TOKEN" '^[0-9]+:[A-Za-z0-9_-]+$'
  check TELEGRAM_USER_ID "$TELEGRAM_USER_ID" '^[0-9]+$'
  # Voice needs a Groq key: the one just entered, or the one in an existing .env.
  voice_key=${GROQ_API_KEY:-}
  if [ $new_env = no ]; then
    voice_key=$(sed -n 's/^\(export \)\{0,1\}GROQ_API_KEY=//p' "$ENV_FILE" | tail -n 1 | tr -d "\"' \r")
  fi
  if [ -n "$voice_key" ]; then
    check GROQ_API_KEY "$voice_key" '^[A-Za-z0-9._-]+$'
    ask VOICE "Voice messages? Recordings are sent to Groq to become text (yes/no)"
  else
    VOICE=no
  fi
fi

step "Download"
# /var/tmp is on the SD card; /tmp can be RAM, and this board has little of it.
tmp=$(mktemp -d "${TMPDIR:-/var/tmp}/zeroclaw-setup.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
if [ -z "$PROXY_VERSION" ]; then
  PROXY_VERSION=$(curl -fsSLI -m 30 -o /dev/null -w '%{url_effective}' "$PROXY_RELEASES/latest" | sed -n 's#.*/tag/v##p') || true
  [ -n "$PROXY_VERSION" ] || die "could not find the latest proxy release (network?)"
fi
zc_file=zeroclaw-aarch64-unknown-linux-musl.tar.gz
px_file=free-llm-proxy-router_${PROXY_VERSION}_linux_arm64.tar.gz
say "ZeroClaw $ZEROCLAW_VERSION (about 38 MB)"
fetch "$ZEROCLAW_RELEASES/download/v$ZEROCLAW_VERSION/$zc_file" "$tmp/$zc_file"
fetch "$ZEROCLAW_RELEASES/download/v$ZEROCLAW_VERSION/SHA256SUMS" "$tmp/zc.sums"
say "free-llm-proxy-router $PROXY_VERSION (about 10 MB)"
fetch "$PROXY_RELEASES/download/v$PROXY_VERSION/$px_file" "$tmp/$px_file"
fetch "$PROXY_RELEASES/download/v$PROXY_VERSION/checksums.txt" "$tmp/px.sums"
verify "$tmp/$zc_file" "$tmp/zc.sums"
verify "$tmp/$px_file" "$tmp/px.sums"
say "Checksums OK"
mkdir "$tmp/zc" "$tmp/px"
tar xzf "$tmp/$zc_file" -C "$tmp/zc" zeroclaw
tar xzf "$tmp/$px_file" -C "$tmp/px" free-llm-proxy configs

step "Install"
user=$(id -un)
$SUDO mkdir -p "$BIN_DIR" "$PROXY_ROOT" "$UNIT_DIR"
swap_in "$tmp/zc/zeroclaw" zeroclaw
swap_in "$tmp/px/free-llm-proxy" free-llm-proxy
$SUDO rm -rf "$PROXY_ROOT/configs.new"
$SUDO cp -R "$tmp/px/configs" "$PROXY_ROOT/configs.new"
$SUDO rm -rf "$PROXY_ROOT/configs"
$SUDO mv "$PROXY_ROOT/configs.new" "$PROXY_ROOT/configs"

if [ $new_env = yes ]; then
  mkdir -p "$(dirname "$ENV_FILE")" && chmod 700 "$(dirname "$ENV_FILE")"
  (umask 077
   for name in GROQ_API_KEY GEMINI_API_KEY OPENROUTER_API_KEY; do
     [ -z "${!name}" ] || printf '%s=%s\n' "$name" "${!name}"
   done >"$ENV_FILE")
  say "Wrote $ENV_FILE"
fi

if [ $new_config = yes ]; then
  mkdir -p "$ZC_DIR" && chmod 700 "$ZC_DIR"
  case "$VOICE" in [yY]*) voice=yes ;; *) voice=no ;; esac
  (umask 077
   {
     cat <<TOML
schema_version = 4

[providers.models.openai.flpr]
uri = "http://127.0.0.1:$PORT/v1"
api_key = "local-proxy"           # the proxy holds the real keys
model = "auto"
wire_api = "chat_completions"     # the default (Responses API) does not fit the proxy
timeout_secs = 120

[channels.telegram.pizero]
enabled = true
bot_token = "$TELEGRAM_BOT_TOKEN"
rich_messages = true
stream_mode = "multi_message"     # with "off", text written before a tool call never arrives

[peer_groups.telegram_pizero]
channel = "telegram.pizero"
agents = ["flpr"]
external_peers = ["$TELEGRAM_USER_ID"]

[agents.flpr]
model_provider = "openai.flpr"
channels = ["telegram.pizero"]
risk_profile = "chat"
runtime_profile = "chat"
TOML
     [ $voice = no ] || echo 'transcription_provider = "groq.voice"'
     cat <<'TOML'

[agents.flpr.precheck]
enabled = false

# No shell and no file tools. Add tools here only if you trust the bot with them.
[risk_profiles.chat]
allowed_tools = ["calculator", "web_search_tool", "web_fetch", "memory_store", "memory_recall"]
auto_approve = ["calculator", "web_search_tool", "web_fetch", "memory_store", "memory_recall"]

[runtime_profiles.chat]
max_tool_iterations = 12
TOML
     [ $voice = no ] || cat <<TOML

[transcription]
enabled = true

[providers.transcription.groq.voice]
api_key = "$voice_key"
TOML
   } >"$ZC_CONFIG")
  say "Wrote $ZC_CONFIG (voice messages: $voice)"
fi

$SUDO tee "$UNIT_DIR/free-llm-proxy.service" >/dev/null <<UNIT
[Unit]
Description=Free LLM Proxy Router (OpenAI-compatible, free providers)
Documentation=https://github.com/kaiser-data/free-llm-proxy-router
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=$user
# The proxy reads configs/ relative to this folder.
WorkingDirectory=$PROXY_ROOT
EnvironmentFile=$ENV_FILE
Environment=GOMEMLIMIT=48MiB
ExecStart=$BIN_DIR/free-llm-proxy --host 127.0.0.1 --port $PORT
Restart=always
RestartSec=5
MemoryMax=200M
CPUQuota=75%

[Install]
WantedBy=multi-user.target
UNIT

$SUDO tee "$UNIT_DIR/zeroclaw.service" >/dev/null <<UNIT
[Unit]
Description=ZeroClaw (Telegram bot on free-llm-proxy)
After=network-online.target free-llm-proxy.service
Wants=network-online.target free-llm-proxy.service

[Service]
Type=simple
User=$user
WorkingDirectory=$ZC_DIR
ExecStart=$BIN_DIR/zeroclaw --config-dir $ZC_DIR channel start
Restart=always
RestartSec=10
MemoryMax=200M
CPUQuota=75%

[Install]
WantedBy=multi-user.target
UNIT

step "Start"
$SUDO "$SYSTEMCTL" daemon-reload
$SUDO "$SYSTEMCTL" enable free-llm-proxy.service zeroclaw.service
$SUDO "$SYSTEMCTL" restart free-llm-proxy.service
# Both checks: another program on this port could answer in its place.
{ wait_for_proxy && "$SYSTEMCTL" is-active --quiet free-llm-proxy.service; } ||
  die "the proxy does not answer. See: journalctl -u free-llm-proxy -n 30"
say "Proxy answers on 127.0.0.1:$PORT"
$SUDO "$SYSTEMCTL" restart zeroclaw.service
sleep "${SETTLE:-10}"
"$SYSTEMCTL" is-active --quiet zeroclaw.service || die "ZeroClaw did not stay up. See: journalctl -u zeroclaw -n 30"
say "ZeroClaw is running"

cat <<DONE

Done. Open Telegram and write to your bot.

  Logs      journalctl -u zeroclaw -f
  Keys      nano $ENV_FILE, then: sudo systemctl restart free-llm-proxy
  Bot       nano $ZC_CONFIG, then: sudo systemctl restart zeroclaw
  Update    run this script again
DONE
