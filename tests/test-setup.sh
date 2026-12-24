#!/usr/bin/env bash
# Offline test of setup.sh: fake releases, fake systemctl, a throwaway HOME per case.
# Needs bash, curl, python3 >= 3.11. Cases run in parallel; takes a few seconds.
# shellcheck disable=SC2329  # the t_* functions are called by name
set -euo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
real_curl=$(command -v curl)

mkdir -p "$work/stub" "$work/rel/download/v0.9.1" "$work/rel/download/v1.2.3" "$work/src/configs"
echo 'echo fake zeroclaw' >"$work/src/zeroclaw"; echo 'echo fake proxy' >"$work/src/free-llm-proxy"
echo '{}' >"$work/src/configs/catalog.json"; chmod +x "$work/src/zeroclaw" "$work/src/free-llm-proxy"
zc=zeroclaw-aarch64-unknown-linux-musl.tar.gz px=free-llm-proxy-router_1.2.3_linux_arm64.tar.gz
tar czf "$work/rel/download/v0.9.1/$zc" -C "$work/src" zeroclaw
tar czf "$work/rel/download/v1.2.3/$px" -C "$work/src" free-llm-proxy configs
(cd "$work/rel/download/v0.9.1" && sha256sum "$zc" >SHA256SUMS)
(cd "$work/rel/download/v1.2.3" && sha256sum "$px" >checksums.txt)
cp -R "$work/rel" "$work/badrel"; echo x >>"$work/badrel/download/v0.9.1/$zc"

cat >"$work/stub/uname" <<'S'
#!/bin/sh
[ "$1" = -m ] && echo aarch64 || echo Linux
S
cat >"$work/stub/systemctl" <<'S'
#!/bin/sh
echo "$*" >>"$HOME/systemctl.log"
case "$*" in is-active*picoclaw*) [ "${PICO:-}" = running ] ;; *) true ;; esac
S
cat >"$work/stub/curl" <<S
#!/bin/sh
case "\$*" in *127.0.0.1*) [ "\${PROXY_DEAD:-}" != yes ] ;; *) exec "$real_curl" "\$@" ;; esac
S
chmod +x "$work/stub/"*

run() { # case-name VAR=value...: run setup.sh in its own HOME, no terminal, no inherited keys
  local h=$work/$1; shift; mkdir -p "$h"
  env -i PATH="$work/stub:$PATH" HOME="$h" TMPDIR="$h" SUDO='' BIN_DIR="$h/bin" PROXY_ROOT="$h/opt" \
    UNIT_DIR="$h/units" ZEROCLAW_RELEASES="file://$work/rel" PROXY_RELEASES="file://$work/rel" \
    PROXY_VERSION=1.2.3 WAIT=2 SETTLE=0 "$@" bash "$here/setup.sh" >>"$h/out" 2>&1 </dev/null
}
fails() { ! run "$@"; }
untouched() { [ ! -e "$work/$1/.zeroclaw" ] && [ ! -e "$work/$1/.free-llm-proxy-router" ] && [ ! -e "$work/$1/bin" ]; }
toml() { python3 -c 'import sys,tomllib; d=tomllib.load(open(sys.argv[1],"rb")); assert eval(sys.argv[2]), d' "$work/$1/.zeroclaw/config.toml" "$2"; }
private() { [ -z "$(find "$1" -perm +077 2>/dev/null || find "$1" -perm /077)" ]; }
ok=(GROQ_API_KEY=gsk_test TELEGRAM_BOT_TOKEN=123456:abc_DEF-9 TELEGRAM_USER_ID=42)

t_voice_on() {
  run voice_on "${ok[@]}" VOICE=yes
  toml voice_on 'd["agents"]["flpr"]["transcription_provider"]=="groq.voice" and d["transcription"]["enabled"] and d["providers"]["transcription"]["groq"]["voice"]["api_key"]=="gsk_test"'
  toml voice_on 'd["peer_groups"]["telegram_pizero"]["external_peers"]==["42"] and "shell" not in d["risk_profiles"]["chat"]["allowed_tools"]'
  toml voice_on 'd["channels"]["telegram"]["pizero"]["stream_mode"]=="multi_message"'
  [ "$(cat "$work/voice_on/.free-llm-proxy-router/.env")" = GROQ_API_KEY=gsk_test ]
  private "$work/voice_on/.zeroclaw/config.toml"; private "$work/voice_on/.free-llm-proxy-router/.env"
  [ -x "$work/voice_on/bin/zeroclaw" ]; [ -f "$work/voice_on/opt/configs/catalog.json" ]
  grep -q 'restart zeroclaw.service' "$work/voice_on/systemctl.log"
  ! grep -qE 'gsk_test|abc_DEF' "$work/voice_on/out"
}
t_voice_off() { run voice_off "${ok[@]}" VOICE=no; toml voice_off '"transcription" not in d and "transcription_provider" not in d["agents"]["flpr"]'; }
t_voice_unset() { run voice_unset "${ok[@]}"; toml voice_unset '"transcription" not in d'; }
t_rerun_keeps_files() {
  run rerun "${ok[@]}" VOICE=no
  echo '# mine' >>"$work/rerun/.zeroclaw/config.toml"; echo 'GEMINI_API_KEY=mine' >>"$work/rerun/.free-llm-proxy-router/.env"
  run rerun GROQ_API_KEY=other
  grep -q '# mine' "$work/rerun/.zeroclaw/config.toml"; grep -q GEMINI_API_KEY=mine "$work/rerun/.free-llm-proxy-router/.env"
  ! grep -q other "$work/rerun/.free-llm-proxy-router/.env"
}
t_existing_env_gives_voice_key() {
  mkdir -p "$work/envkey/.free-llm-proxy-router"; echo 'export GROQ_API_KEY="gsk_old"' >"$work/envkey/.free-llm-proxy-router/.env"
  run envkey "${ok[@]:1}" VOICE=yes; toml envkey 'd["providers"]["transcription"]["groq"]["voice"]["api_key"]=="gsk_old"'
}
t_bad_checksum() { fails badsum "${ok[@]}" ZEROCLAW_RELEASES="file://$work/badrel"; grep -q 'checksum mismatch' "$work/badsum/out"; untouched badsum; }
t_bad_token() { fails badtoken GROQ_API_KEY=gsk_test TELEGRAM_BOT_TOKEN='1:a" evil="b' TELEGRAM_USER_ID=42; untouched badtoken; }
t_bad_user_id() { fails badid "${ok[@]:0:2}" TELEGRAM_USER_ID=@name; untouched badid; }
t_no_keys() { fails nokeys "${ok[@]:1}"; grep -q 'at least one key' "$work/nokeys/out"; untouched nokeys; }
t_picoclaw_running() { fails pico "${ok[@]}" PICO=running; grep -q 'one program per bot token' "$work/pico/out"; untouched pico; }
t_proxy_dead() { fails dead "${ok[@]}" PROXY_DEAD=yes; grep -q 'proxy does not answer' "$work/dead/out"; ! grep -q 'restart zeroclaw' "$work/dead/systemctl.log"; }

names=() pids=() bad=0
for t in $(compgen -A function t_); do (set -e; "$t") >"$work/$t.log" 2>&1 & names+=("$t"); pids+=($!); done
for i in "${!pids[@]}"; do
  if wait "${pids[$i]}"; then echo "ok    ${names[$i]#t_}"; else echo "FAIL  ${names[$i]#t_}"; cat "$work/${names[$i]}.log"; bad=1; fi
done
[ $bad = 0 ] && echo "${#pids[@]} passed"
exit $bad
