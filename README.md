# Basalt Monitor

An Omarchy bar widget for the Basalt LLM server:
the decode speed in the bar while a request is generating, dimmed while idle,
and a details card on click with live sparklines — decode speed and GPU load
over the last 60 seconds — plus the model, GPU load/VRAM/temperature/power,
the expert cache, the queue, the last request, and lifetime totals.

The widget speaks to Basalt's `/metrics` endpoint, either over plain HTTP on
this machine or through SSH on a remote one, so the server can live anywhere
you can reach passwordlessly.

![preview](preview.png)

## Install

```sh
omarchy plugin add https://github.com/Kamachif05/omarchy-basalt-monitor.git --enable
```

## Usage

- **Left click** opens or closes the details card.
- **Right click** re-polls the server immediately.
- The bar shows the brain glyph dimmed while the server is idle, and the
  current decode speed in the urgent colour while a request is generating.
  When the server is unreachable the glyph stays dimmed.

The widget uses English by default, regardless of the desktop language.
Choose `ru` for Russian or `system` to follow Omarchy as in earlier versions.
Unsupported languages fall back to English.

## Configure

Click the widget, then the gear in the card's header: the card grows a
**Settings** form (server address, port, refresh interval) with a Save
button. When the server is not reachable the card offers to open it for
you. Everything can also be set from a terminal — settings live on the
bar's widget entry:

```sh
omarchy bar set io.github.kamachif05.basalt host user@server   # SSH target (empty = this machine)
omarchy bar set io.github.kamachif05.basalt port 8080          # Basalt port
omarchy bar set io.github.kamachif05.basalt refreshSec 1       # poll interval, 1-60 s
omarchy bar set io.github.kamachif05.basalt language en        # en, ru, or system
omarchy bar set io.github.kamachif05.basalt icon 󰒋            # bar glyph (any Nerd Font glyph)
```

### Remote server over SSH

Basalt listens on loopback only, so from another machine the metrics are
fetched with `ssh <host> curl …`. Set the SSH target to e.g. `user@server`
and make sure passwordless SSH works for it.

The widget runs ssh with `BatchMode=yes`: it never asks for a password and
stores nothing but the host address. Without key authentication the fetch
simply fails and the widget shows “unreachable”. To set the keys up once:

```sh
ssh-keygen -t ed25519          # skip if you already have ~/.ssh/id_ed25519
ssh-copy-id user@server        # asks for the password exactly once
ssh user@server 'curl -s http://127.0.0.1:8080/health'   # must print JSON
```

The first connection also accepts the server's host key automatically
(`StrictHostKeyChecking=accept-new`), so no yes/no prompt ever appears.

Over SSH, raise the refresh interval (for example `refreshSec 3`) to keep
the round-trips light.

## Dependencies

- `curl` — fetches the metrics over plain HTTP.
- `ssh` (OpenSSH client) — only when an SSH target is configured.

No other external dependencies; the widget only reads the JSON Basalt
already serves. It runs no background services and writes nothing to disk.

## Remove

```sh
omarchy plugin remove io.github.kamachif05.basalt
```

## License

MIT — see [LICENSE](LICENSE).