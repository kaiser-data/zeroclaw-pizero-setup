# zeroclaw-pizero-setup

**Your own Telegram AI bot on a Raspberry Pi Zero 2 W, running on free models.**

One script installs [ZeroClaw](https://github.com/zeroclaw-labs/zeroclaw) (the agent) and [free-llm-proxy-router](https://github.com/kaiser-data/free-llm-proxy-router) (the free models) on a board with 512 MB of memory. Nothing is compiled on the Pi, and you need no paid API key.

[![License: MIT](https://img.shields.io/badge/license-MIT-blue)](LICENSE)
[![ZeroClaw 0.9.1](https://img.shields.io/badge/ZeroClaw-0.9.1-orange)](https://github.com/zeroclaw-labs/zeroclaw/releases/tag/v0.9.1)
[![Pi Zero 2 W](https://img.shields.io/badge/board-Pi%20Zero%202%20W-red)](https://www.raspberrypi.com/products/raspberry-pi-zero-2-w/)

> This repo used to be `picoclaw-pizero-setup`. It now sets up ZeroClaw instead. See [Coming from PicoClaw](#coming-from-picoclaw).

## Quick start

You need:

- a Raspberry Pi Zero 2 W with the **64-bit** Raspberry Pi OS Lite
- a bot token from [@BotFather](https://t.me/BotFather)
- your numeric Telegram user ID, for example from [@userinfobot](https://t.me/userinfobot)
- at least one free key: [Groq](https://console.groq.com/keys), [Gemini](https://aistudio.google.com/app/apikey) or [OpenRouter](https://openrouter.ai/keys)

On the Pi:

```bash
curl -fsSL https://raw.githubusercontent.com/kaiser-data/zeroclaw-pizero-setup/main/setup.sh -o setup.sh
bash setup.sh
```

The script asks for the token, your ID and the keys. Then write to your bot.

## What you get

| | |
|---|---|
| **Always on** | Two systemd services that start at boot and restart after a crash |
| **Only for you** | The bot answers one Telegram user ID: yours |
| **Falls back by itself** | If a free model is rate-limited or down, the proxy tries the next one |
| **Voice messages** | Optional. Groq turns the recording into text; the bot answers in text |
| **A short tool list** | Calculator, web search, web fetch and memory. No shell and no file access |

## Measured on the board

Pi Zero 2 W (416 MB visible to the system), 23 December 2026, ZeroClaw 0.9.1 and proxy 0.1.23:

| | |
|---|---|
| ZeroClaw memory | 29 MB after a restart, 33 MB after a chat session |
| Proxy memory | 15 MB |
| Memory still available | 259 MB |
| Model calls in the first chat session | 29 of 29 answered, 0.29 to 1.12 s each |

The call times are from one evening with one person. Free providers can be slower.

## How it works

```
You (Telegram)
   │
   ▼
ZeroClaw                  zeroclaw.service
   │  http://127.0.0.1:8080/v1, model "auto"
   ▼
free-llm-proxy-router     free-llm-proxy.service
   │
   ├── Groq
   ├── Gemini
   ├── OpenRouter
   └── more, if you add keys
```

The proxy only listens on the Pi itself. Your provider keys stay in one file, and ZeroClaw only sees the local address. If you turn on voice, the Groq key is also stored in the ZeroClaw config.

The script:

1. checks the system and asks for your keys
2. downloads both programs and compares them with the published checksums
3. installs them to `/usr/local/bin`
4. writes the two config files, readable only by you
5. starts both services and checks that they stay up

## Settings

| What | Where | Then run |
|---|---|---|
| Provider keys | `~/.free-llm-proxy-router/.env` | `sudo systemctl restart free-llm-proxy` |
| Bot, tools, voice | `~/.zeroclaw/config.toml` | `sudo systemctl restart zeroclaw` |

**Update:** run `bash setup.sh` again. It installs the latest proxy and the tested ZeroClaw version, and leaves your keys and bot config alone.

**Turn on voice later:** add `transcription_provider = "groq.voice"` under `[agents.flpr]`, and this at the end of `~/.zeroclaw/config.toml`:

```toml
[transcription]
enabled = true

[providers.transcription.groq.voice]
api_key = "gsk_..."
```

**Install without questions:** set the variables listed by `bash setup.sh --help`.

## If something does not work

| Problem | Cause |
|---|---|
| The bot does not answer | `journalctl -u zeroclaw -n 30`. Check your user ID and token |
| The bot answers only sometimes | A second program uses the same bot token. Telegram allows one per token |
| The bot only says "saved to memory" | `stream_mode` is off. Put `stream_mode = "multi_message"` under `[channels.telegram.pizero]` |
| Voice messages are ignored | Voice is off. ZeroClaw then drops them without a message |
| A picture arrives as a link | Telegram could not load that address, so ZeroClaw sent the link |
| `needs the 64-bit Raspberry Pi OS` | Reinstall with the 64-bit image |

## Good to know

- Your messages go to the free providers you added keys for. Some may use free-tier data for training, so check their terms and don't send secrets.
- Voice recordings go to Groq, up to 120 seconds each.
- Free limits change often. More keys from different providers make the bot more reliable. Several accounts at one provider can break its terms.

## Coming from PicoClaw

Telegram allows one program per bot token, so stop the old bot first:

```bash
sudo systemctl disable --now picoclaw-agent.service
bash setup.sh
```

Your proxy keys in `~/.free-llm-proxy-router/.env` are kept. The script does not touch `~/.picoclaw`, and old chats are not moved over. The last PicoClaw version is commit [`0133392`](https://github.com/kaiser-data/zeroclaw-pizero-setup/tree/0133392).

## Remove it

```bash
sudo systemctl disable --now zeroclaw free-llm-proxy
sudo rm /etc/systemd/system/zeroclaw.service /etc/systemd/system/free-llm-proxy.service
sudo rm /usr/local/bin/zeroclaw /usr/local/bin/free-llm-proxy
```

Your keys and chats stay in `~/.free-llm-proxy-router` and `~/.zeroclaw` until you delete them.

## Development

```bash
./tests/test-setup.sh    # offline, 11 cases, a few seconds
```

Tested on 23 December 2026 with the real downloads in an ARM64 Debian 13 container limited to 512 MB. The config is the one running on a real Pi Zero 2 W.

## Related

- [free-llm-proxy-router](https://github.com/kaiser-data/free-llm-proxy-router), the proxy
- [openclaw-pi-setup](https://github.com/kaiser-data/openclaw-pi-setup), OpenClaw on a Pi 4

If this is useful to you, you can [buy me a coffee](https://buymeacoffee.com/kaiserdata).
