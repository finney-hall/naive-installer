# naive-installer

One-command NaiveProxy server for Ubuntu 22.04 / 24.04.

The script builds a fresh Caddy with the `klzgrad/forwardproxy@naive` plugin, obtains a Let's Encrypt certificate for your domain, sets up a systemd unit, opens the firewall, and prints a ready-to-use client URL:

```
naive+https://user:password@your.domain:443
```

- **Русская версия:** [README.ru.md](README.ru.md)
- **Companion video:** *link TBD*

---

## What is NaiveProxy?

[NaiveProxy](https://github.com/klzgrad/naiveproxy) reuses the Chromium network stack to make proxy traffic indistinguishable from ordinary Chrome browsing. Same TLS fingerprint, same HTTP/2 behaviour, same padding profile. On the server side, a normal Caddy web server exposes a plain HTTPS site to the world; requests that carry the right `basic_auth` header get tunneled outbound via [`klzgrad/forwardproxy`](https://github.com/klzgrad/forwardproxy).

This installer just automates the setup described in the [official wiki](https://github.com/klzgrad/naiveproxy/wiki/Run-Caddy-as-a-daemon), with sensible defaults and a bit of hand-holding.

---

## Requirements

- Ubuntu **22.04** or **24.04** LTS (fresh VPS is easiest)
- Root access (`sudo`)
- A domain name with an **A-record** already pointing to this server's public IP
- Ports **80** and **443** available (installer refuses to run otherwise)
- Outbound access to GitHub, `go.dev`, and Let's Encrypt

The installer downloads Go 1.23 into `/usr/local/go`, builds Caddy with `xcaddy`, and downloads the latest `naive` client binary from [naiveproxy releases](https://github.com/klzgrad/naiveproxy/releases).

---

## Install

```bash
git clone https://github.com/finney-hall/naive-installer.git
cd naive-installer
sudo bash install.sh
```

The script will ask you interactively for:

| Field         | Example              | Notes                                                 |
|---------------|----------------------|-------------------------------------------------------|
| Domain        | `vpn.example.com`    | Must resolve to this machine                          |
| Email         | `you@example.com`    | Used by Let's Encrypt for expiry warnings             |
| Proxy user    | `alice`              | 3-32 chars, `[a-zA-Z0-9_]`                            |
| Proxy pass    | *(empty to generate)*| Enter your own or press Enter for a random 16-char PW |

The whole run takes 3-5 minutes (Caddy build + cert issuance).

### Non-interactive mode

```bash
sudo NON_INTERACTIVE=1 \
    DOMAIN=vpn.example.com \
    EMAIL=you@example.com \
    PROXY_USER=alice \
    PROXY_PASS='s3cret-please-change' \
    bash install.sh
```

### Pinning versions

```bash
sudo NAIVE_VERSION=v150.0.7871.63-1 GO_VERSION=1.23.4 bash install.sh
```

---

## After it's done

The script prints something like:

```
┌──────────────────────────────────────────────────────────────
│  NaiveProxy is up and running
├──────────────────────────────────────────────────────────────
│  Domain    : vpn.example.com
│  User      : alice
│  Password  : hUnter2/nice+try
│
│  Client URL:
│    naive+https://alice:hUnter2%2Fnice%2Btry@vpn.example.com:443
│
│  Full log: /var/log/naive-installer.log
└──────────────────────────────────────────────────────────────
```

Copy that `naive+https://…` string — that's what you paste into any client.

---

## Client setup

The `naive+https://` URL is understood by these clients:

| Client              | Platform       | How                                                     |
|---------------------|----------------|---------------------------------------------------------|
| [v2rayN](https://github.com/2dust/v2rayN) | Windows | Add server → paste URL                        |
| [NekoBox](https://github.com/MatsuriDayo/NekoBoxForAndroid) | Android | Add profile → paste URL |
| [sing-box](https://sing-box.sagernet.org) | Linux/macOS/router | Convert URL to `type: naive` outbound in JSON config |
| `naive` CLI itself  | any            | `naive --listen=socks://127.0.0.1:1080 --proxy='naive+https://…'` |

### Quick local sanity check on the server itself

The client-facing URL uses the `naive+https://` scheme (v2rayN / NekoBox
understand it). The `naive` CLI itself takes a plain `https://` URL — same
credentials, different prefix:

```bash
naive --listen=socks://127.0.0.1:1080 \
      --proxy='https://alice:PASS@vpn.example.com:443' &
curl -sx socks5h://127.0.0.1:1080 https://ifconfig.me/ip
# should print the VPS public IP
kill %1
```

---

## Uninstall

```bash
sudo bash uninstall.sh          # keeps caddy user
sudo bash uninstall.sh --purge-user   # removes user and /var/lib/caddy
```

UFW rules and `/var/log/naive-installer.log` are kept on purpose — the firewall may protect other services.

---

## Troubleshooting

**Certificate not issued**
- Confirm `getent hosts your.domain` returns the server's public IP.
- `journalctl -u caddy -f` while the script is running.
- Let's Encrypt rate-limits 5 attempts per hour per domain; wait or use a subdomain.

**502 / connection refused on the client**
- `systemctl status caddy` — is it active?
- Verify UFW allows 443: `ufw status`.
- Cloud provider firewall (Hetzner Cloud Firewall, AWS security group…) may block 443 independently of UFW.

**Slow build**
- xcaddy needs to pull the Go module cache; first run is 2-4 minutes, subsequent runs use the cache.

**Where are logs?**
- Installer log: `/var/log/naive-installer.log`
- Caddy log:     `journalctl -u caddy`

---

## Security notes

- The client URL contains the password in plaintext. **Never** paste it in chat / issue tracker / gist.
- Rotate the password periodically: edit `/etc/caddy/Caddyfile`, then `systemctl reload caddy`.
- Consider fail2ban if you expect brute-force attempts on 443.
- The installer drops a **randomised camouflage landing page** into `/var/www/html/index.html` — a small "personal notes" site with a rotating theme (five variants), a random palette, and a self-contained tic-tac-toe game. Each install looks different, so probes see a real site instead of `403 Forbidden` or `It works!`. Feel free to replace it with your own `index.html`.

---

## What this project is not

- Not a client. Use `naive`, v2rayN, NekoBox, or sing-box on your device.
- Not a general Caddy config manager. If you already run Caddy for a real site, adapt the installer manually.
- Not audited for hostile environments. It's an educational companion to a YouTube video.

## License

MIT — see [LICENSE](LICENSE).
