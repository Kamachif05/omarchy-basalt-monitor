# Basalt Monitor

Monitor Basalt and switch models from the Omarchy bar, locally or over SSH.
Click the widget to see the last minute of decode speed, GPU load, VRAM,
temperature, power, expert cache, queue and request totals.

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

## Switch models

When Basalt lists multiple models, the card marks the loaded model with a
check. Select another model, review its name and choose **Switch**. Choose
**Cancel** or close the card to keep the current model.

**Switching affects everyone using the server.** The widget disables switching
while it sees active or queued requests. It does not change how Basalt handles
requests from other clients.

The card reads `/v1/models` when opened and refreshes the list every five
seconds while visible. Register new models in Basalt, not in the widget.
Scroll the list or use the arrow keys to reach models beyond the first four.
The picker shows up to 256 distinct models and skips blank IDs, IDs longer
than 128 characters and IDs containing control characters.
Only **Switch** sends `POST /v1/load`. Both endpoints must be available on
the configured port. Monitoring uses `/metrics` independently.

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

- `curl` on the Basalt host (7.82 or newer for `--json` when switching models).
- `ssh` (OpenSSH client) — only when an SSH target is configured.

The widget runs no separate background service.

## Remove

```sh
omarchy plugin remove io.github.kamachif05.basalt
```

## License

MIT — see [LICENSE](LICENSE).