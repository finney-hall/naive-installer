#!/usr/bin/env bash
#
# naive-installer / install.sh
#
# Interactive installer for NaiveProxy on Ubuntu 22.04 / 24.04.
# Builds Caddy with klzgrad/forwardproxy@naive via xcaddy, sets up systemd,
# obtains a Let's Encrypt certificate and prints the client URL.
#
# Usage:
#   sudo bash install.sh
#
# Overrides (env vars):
#   NAIVE_VERSION  pin naiveproxy release tag (default: latest via GitHub API)
#   GO_VERSION     pin Go version to download (default: 1.23.4)
#   TEMPLATES_DIR  directory with Caddyfile.tmpl / caddy.service.tmpl
#                  (default: directory of this script + /templates)
#   NON_INTERACTIVE=1  read DOMAIN / EMAIL / PROXY_USER / PROXY_PASS from env
#

set -euo pipefail

# ---------- config ----------
readonly LOG_FILE="/var/log/naive-installer.log"
readonly SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly TEMPLATES_DIR="${TEMPLATES_DIR:-${SCRIPT_DIR}/templates}"
readonly GO_VERSION="${GO_VERSION:-1.23.4}"

# ---------- pretty printing ----------
readonly C_RESET='\033[0m'
readonly C_BOLD='\033[1m'
readonly C_RED='\033[31m'
readonly C_GRN='\033[32m'
readonly C_YEL='\033[33m'
readonly C_BLU='\033[34m'

log()  { printf '%s [INFO ] %s\n' "$(date +'%F %T')" "$*" | tee -a "$LOG_FILE" >&2; }
warn() { printf '%b%s [WARN ] %s%b\n' "$C_YEL" "$(date +'%F %T')" "$*" "$C_RESET" | tee -a "$LOG_FILE" >&2; }
err()  { printf '%b%s [ERROR] %s%b\n' "$C_RED" "$(date +'%F %T')" "$*" "$C_RESET" | tee -a "$LOG_FILE" >&2; }
ok()   { printf '%b%s [ OK  ] %s%b\n' "$C_GRN" "$(date +'%F %T')" "$*" "$C_RESET" | tee -a "$LOG_FILE" >&2; }
step() { printf '\n%b==> %s%b\n' "$C_BOLD$C_BLU" "$*" "$C_RESET" | tee -a "$LOG_FILE" >&2; }

on_error() {
    local ec=$?
    err "installer failed with exit code $ec"
    err "last 30 lines of $LOG_FILE:"
    tail -n 30 "$LOG_FILE" >&2 || true
    exit "$ec"
}
trap on_error ERR

# ---------- prerequisites ----------
require_root() {
    if [[ $EUID -ne 0 ]]; then
        err "run as root: sudo bash $0"
        exit 1
    fi
}

require_ubuntu() {
    if [[ ! -f /etc/os-release ]]; then
        err "/etc/os-release not found; unsupported system"
        exit 1
    fi
    # shellcheck source=/dev/null
    . /etc/os-release
    if [[ "${ID:-}" != "ubuntu" ]]; then
        err "supported OS: Ubuntu; detected: ${ID:-unknown}"
        exit 1
    fi
    case "${VERSION_ID:-}" in
        22.04|24.04|26.04) ok "detected Ubuntu ${VERSION_ID}" ;;
        *) err "supported Ubuntu versions: 22.04, 24.04, 26.04; detected: ${VERSION_ID:-unknown}"; exit 1 ;;
    esac
}

require_ports_free() {
    local busy
    busy=$(ss -Htlnp 2>/dev/null | awk '$4 ~ /:(80|443)$/ {print $4}' || true)
    if [[ -n "$busy" ]]; then
        err "ports 80/443 are busy:"
        echo "$busy" | tee -a "$LOG_FILE" >&2
        err "stop the process holding them and retry (systemctl stop nginx apache2 etc.)"
        exit 1
    fi
    ok "ports 80 and 443 are free"
}

get_public_ip() {
    curl -fsSL --max-time 5 https://api.ipify.org \
        || curl -fsSL --max-time 5 https://ifconfig.me \
        || { err "cannot determine public IP"; return 1; }
}

check_dns() {
    local domain="$1"
    local resolved public
    resolved=$(getent hosts "$domain" | awk '{print $1; exit}' || true)
    public=$(get_public_ip)
    if [[ -z "$resolved" ]]; then
        err "domain '$domain' does not resolve. add A-record to $public and wait a few minutes."
        exit 1
    fi
    if [[ "$resolved" != "$public" ]]; then
        warn "'$domain' resolves to $resolved but this machine has public IP $public"
        warn "Let's Encrypt will fail unless DNS points here"
        read -rp "Continue anyway? [y/N] " ans
        [[ "$ans" =~ ^[Yy]$ ]] || exit 1
    else
        ok "DNS for $domain -> $public matches this machine"
    fi
}

# ---------- interactive input ----------
prompt_value() {
    # prompt_value VAR "prompt text" "regex" "error hint" [default]
    local var="$1" prompt="$2" regex="$3" hint="$4" default="${5:-}" input
    while true; do
        if [[ -n "$default" ]]; then
            read -rp "$prompt [$default]: " input
            input="${input:-$default}"
        else
            read -rp "$prompt: " input
        fi
        if [[ "$input" =~ $regex ]]; then
            printf -v "$var" '%s' "$input"
            return 0
        fi
        err "$hint"
    done
}

prompt_password() {
    # prompt_password VAR
    local var="$1" p1 p2
    while true; do
        read -rsp "Proxy password (leave empty to generate): " p1; echo
        if [[ -z "$p1" ]]; then
            p1=$(openssl rand -base64 12 | tr -d '\n')
            log "generated random password: $p1"
            printf -v "$var" '%s' "$p1"
            return 0
        fi
        if [[ ${#p1} -lt 8 ]]; then
            err "password must be at least 8 characters"
            continue
        fi
        read -rsp "Repeat password: " p2; echo
        if [[ "$p1" != "$p2" ]]; then
            err "passwords do not match"
            continue
        fi
        printf -v "$var" '%s' "$p1"
        return 0
    done
}

read_inputs() {
    if [[ "${NON_INTERACTIVE:-0}" == "1" ]]; then
        : "${DOMAIN:?NON_INTERACTIVE=1 requires DOMAIN env}"
        : "${EMAIL:?NON_INTERACTIVE=1 requires EMAIL env}"
        : "${PROXY_USER:?NON_INTERACTIVE=1 requires PROXY_USER env}"
        : "${PROXY_PASS:?NON_INTERACTIVE=1 requires PROXY_PASS env}"
        ok "non-interactive mode: inputs taken from env"
        return
    fi

    echo
    printf '%b%s%b\n' "$C_BOLD" "This installer will set up NaiveProxy behind Caddy on this machine." "$C_RESET"
    printf '%b%s%b\n\n' "$C_BOLD" "Please provide the following values." "$C_RESET"

    prompt_value DOMAIN     "Server domain (with valid A-record)" \
        '^[a-zA-Z0-9]([a-zA-Z0-9.-]{0,253}[a-zA-Z0-9])?\.[a-zA-Z]{2,}$' \
        "invalid domain format"
    prompt_value EMAIL      "Email for Let's Encrypt (ACME)" \
        '^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$' \
        "invalid email format"
    prompt_value PROXY_USER "Proxy username" \
        '^[a-zA-Z0-9_]{3,32}$' \
        "3-32 chars, alphanumeric and underscore"
    prompt_password PROXY_PASS
}

# ---------- installation steps ----------
install_apt_deps() {
    step "installing apt dependencies"
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -y >>"$LOG_FILE" 2>&1
    apt-get install -y \
        curl tar xz-utils ca-certificates ufw git openssl libcap2-bin \
        >>"$LOG_FILE" 2>&1
    ok "apt deps installed"
}

install_go() {
    step "installing Go ${GO_VERSION}"
    if command -v go >/dev/null 2>&1 && go version | grep -q "go${GO_VERSION}"; then
        ok "Go ${GO_VERSION} already installed at $(command -v go)"
    else
        curl -fsSL -o /tmp/go.tar.gz \
            "https://go.dev/dl/go${GO_VERSION}.linux-amd64.tar.gz"
        rm -rf /usr/local/go
        tar -C /usr/local -xzf /tmp/go.tar.gz
        rm -f /tmp/go.tar.gz
        ok "Go extracted to /usr/local/go"
    fi
    export PATH="/usr/local/go/bin:${PATH}"
    export GOPATH="${GOPATH:-/root/go}"
    export PATH="${GOPATH}/bin:${PATH}"
    log "go version: $(go version)"
}

download_naive() {
    step "downloading naiveproxy client binary"
    local url tag
    if [[ -n "${NAIVE_VERSION:-}" ]]; then
        tag="${NAIVE_VERSION#v}"
        url="https://github.com/klzgrad/naiveproxy/releases/download/v${tag}/naiveproxy-v${tag}-linux-x64.tar.xz"
        log "using pinned NAIVE_VERSION=${tag}"
    else
        url=$(curl -fsSL https://api.github.com/repos/klzgrad/naiveproxy/releases/latest \
            | grep -oE '"browser_download_url"[[:space:]]*:[[:space:]]*"[^"]+linux-x64\.tar\.xz"' \
            | head -1 \
            | sed -E 's/.*"([^"]+)"$/\1/')
        [[ -n "$url" ]] || { err "cannot resolve latest naiveproxy release URL"; exit 1; }
        log "resolved latest release URL: $url"
    fi
    curl -fsSL -o /tmp/naive.tar.xz "$url"
    rm -rf /tmp/naive_extract
    mkdir -p /tmp/naive_extract
    tar -xJf /tmp/naive.tar.xz -C /tmp/naive_extract
    install -m 0755 /tmp/naive_extract/naiveproxy-*-linux-x64/naive /usr/local/bin/naive
    rm -rf /tmp/naive_extract /tmp/naive.tar.xz
    ok "naive installed to /usr/local/bin/naive"
}

build_caddy() {
    step "building Caddy with klzgrad/forwardproxy (this takes 2-4 minutes)"
    if [[ -x /usr/bin/caddy ]] && /usr/bin/caddy list-modules 2>/dev/null | grep -q forward_proxy; then
        ok "existing /usr/bin/caddy already ships forward_proxy; skipping xcaddy build"
        return
    fi
    go install github.com/caddyserver/xcaddy/cmd/xcaddy@latest >>"$LOG_FILE" 2>&1
    "${GOPATH}/bin/xcaddy" build \
        --with github.com/caddyserver/forwardproxy=github.com/klzgrad/forwardproxy@naive \
        --output /usr/bin/caddy >>"$LOG_FILE" 2>&1
    chmod +x /usr/bin/caddy
    setcap cap_net_bind_service=+ep /usr/bin/caddy
    ok "caddy built and installed to /usr/bin/caddy"
    /usr/bin/caddy version | tee -a "$LOG_FILE" >&2
}

create_caddy_user() {
    step "creating caddy system user and directories"
    if ! getent group caddy >/dev/null; then
        groupadd --system caddy
    fi
    if ! id -u caddy >/dev/null 2>&1; then
        useradd --system --gid caddy --create-home \
            --home-dir /var/lib/caddy \
            --shell /usr/sbin/nologin \
            --comment "Caddy web server" \
            caddy
    fi
    mkdir -p /etc/caddy /var/www/html /var/log/caddy
    chown -R caddy:caddy /var/lib/caddy /var/log/caddy
    ok "user caddy ready, directories created"
}

# Drop a plausible-looking landing page into /var/www/html so probes see a
# real site, not "It works!" or an empty listing. Randomised palette + theme +
# tiny embedded tic-tac-toe game so no two installs look identical.
deploy_camouflage_site() {
    step "generating camouflage landing page"

    local themes=(
        "field-notes|Field Notes|Small observations from long walks."
        "kitchen-log|Kitchen Log|Recipes I keep coming back to."
        "reading-corner|Reading Corner|Books I finished, notes I kept."
        "postcode-maps|Postcode Maps|Notes on cartography, one grid at a time."
        "home-lab|Home Lab Diary|Wires, VMs, and small victories."
    )
    local palettes=(
        # bg | text | accent | soft
        "#F5EFE6|#33302A|#B4693C|#EADFCC"
        "#E8F5E9|#1B3A2A|#2E7D32|#C5E1A5"
        "#ECEFF1|#263238|#37474F|#CFD8DC"
        "#FBEAEE|#4A1E2E|#C2185B|#F3D2D9"
        "#EEF2FA|#1A2A44|#3B5998|#D5DEEF"
        "#FFF9E6|#3A2E00|#C79100|#F5E5A8"
        "#F7F0FF|#2A1B45|#7E57C2|#E1D3F5"
    )
    local ttt_headings=(
        "Take a break: play a round"
        "Feeling stuck? Play a game"
        "Warm-up: three in a row"
        "Coffee break: tic-tac-toe"
    )

    local theme_pick="${themes[$((RANDOM % ${#themes[@]}))]}"
    IFS='|' read -r THEME_SLUG THEME_TITLE THEME_SUB <<<"$theme_pick"
    local palette_pick="${palettes[$((RANDOM % ${#palettes[@]}))]}"
    IFS='|' read -r P_BG P_TEXT P_ACCENT P_SOFT <<<"$palette_pick"
    local ttt_heading="${ttt_headings[$((RANDOM % ${#ttt_headings[@]}))]}"

    # Three random "post" titles + one-liner previews per theme
    local post1_title post1_body post2_title post2_body post3_title post3_body
    case "$THEME_SLUG" in
        field-notes)
            post1_title="A frozen puddle at 6:42 AM"
            post1_body="The whole park was one grey lid. Boots sounded like paper."
            post2_title="Signs I'll never learn to read"
            post2_body="Someone leaves chalk marks on the bridge. Different every week."
            post3_title="The pigeon problem"
            post3_body="They know the bakery opens at eight. They wait, they win."
            ;;
        kitchen-log)
            post1_title="Overnight oats, week 14"
            post1_body="Cardamom is cheating. It makes anything taste like a bakery."
            post2_title="A stew that improved on day three"
            post2_body="I added nothing. Time did the work. Time is a chef."
            post3_title="Bread notes"
            post3_body="Cold hydration is the secret nobody mentions loud enough."
            ;;
        reading-corner)
            post1_title="Finished: Piranesi"
            post1_body="A book that keeps quiet until you agree to be quiet with it."
            post2_title="Reread: The Left Hand of Darkness"
            post2_body="Colder, sharper, better than I remembered. Second time is the real time."
            post3_title="DNF at 40%"
            post3_body="Not every book is for me right now. Setting it down is fine."
            ;;
        postcode-maps)
            post1_title="A postcode is a promise"
            post1_body="Five characters that agree to deliver something to somebody."
            post2_title="Old maps of Bristol"
            post2_body="Streets renamed twice, but the grid remembers everything."
            post3_title="Sorting offices at 3 AM"
            post3_body="Nobody thinks about them. They think about everything."
            ;;
        home-lab)
            post1_title="Reflashing the little router"
            post1_body="One serial cable, one afternoon, one very confused DNS."
            post2_title="ZFS scrub notes"
            post2_body="Silent errors are the worst kind. Now they're not silent."
            post3_title="Backup, verify, forget, panic"
            post3_body="The order matters. Especially the 'verify' part."
            ;;
    esac

    local generated_at
    generated_at=$(date +'%Y-%m-%d')

    cat >/var/www/html/index.html <<HTML
<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8" />
<meta name="viewport" content="width=device-width, initial-scale=1" />
<title>${THEME_TITLE}</title>
<meta name="description" content="${THEME_SUB}" />
<link rel="icon" href="data:image/svg+xml;utf8,<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 32 32'><rect width='32' height='32' rx='6' fill='${P_ACCENT}'/><text x='16' y='22' font-size='20' text-anchor='middle' fill='white' font-family='sans-serif'>${THEME_TITLE:0:1}</text></svg>" />
<style>
:root {
  --bg: ${P_BG};
  --text: ${P_TEXT};
  --accent: ${P_ACCENT};
  --soft: ${P_SOFT};
}
* { box-sizing: border-box; }
html, body { margin: 0; padding: 0; background: var(--bg); color: var(--text); font-family: -apple-system, "Segoe UI", Roboto, "Helvetica Neue", sans-serif; line-height: 1.55; }
main { max-width: 720px; margin: 0 auto; padding: 3rem 1.5rem 5rem; }
header h1 { font-size: 2.4rem; margin: 0 0 .25rem; letter-spacing: -0.01em; }
header p.tagline { color: var(--accent); font-weight: 500; margin: 0 0 3rem; }
article { padding: 1.5rem 0; border-top: 1px solid var(--soft); }
article:first-of-type { border-top: none; }
article h2 { margin: 0 0 .3rem; font-size: 1.25rem; }
article time { color: color-mix(in srgb, var(--text) 60%, transparent); font-size: .9rem; }
article p { margin: .6rem 0 0; }
.game { margin-top: 3rem; padding: 1.5rem; background: var(--soft); border-radius: 12px; }
.game h3 { margin: 0 0 1rem; }
.board { display: grid; grid-template-columns: repeat(3, 64px); gap: 6px; margin: 0 auto; width: max-content; }
.cell { width: 64px; height: 64px; background: var(--bg); border: 2px solid var(--accent); border-radius: 8px; font-size: 2rem; font-weight: bold; color: var(--accent); cursor: pointer; display: grid; place-items: center; }
.cell:hover:empty { background: color-mix(in srgb, var(--accent) 10%, var(--bg)); }
.status { text-align: center; margin: 1rem 0 .5rem; min-height: 1.5em; color: var(--text); }
.reset { display: block; margin: 0 auto; padding: .4rem 1rem; background: var(--accent); color: white; border: none; border-radius: 6px; cursor: pointer; font-size: .9rem; }
footer { margin-top: 4rem; padding-top: 1.5rem; border-top: 1px solid var(--soft); font-size: .85rem; color: color-mix(in srgb, var(--text) 60%, transparent); }
</style>
</head>
<body>
<main>
  <header>
    <h1>${THEME_TITLE}</h1>
    <p class="tagline">${THEME_SUB}</p>
  </header>

  <article>
    <h2>${post1_title}</h2>
    <time datetime="${generated_at}">${generated_at}</time>
    <p>${post1_body}</p>
  </article>
  <article>
    <h2>${post2_title}</h2>
    <time datetime="${generated_at}">${generated_at}</time>
    <p>${post2_body}</p>
  </article>
  <article>
    <h2>${post3_title}</h2>
    <time datetime="${generated_at}">${generated_at}</time>
    <p>${post3_body}</p>
  </article>

  <section class="game" aria-label="tic-tac-toe">
    <h3>${ttt_heading}</h3>
    <div class="status" id="status">Your move — you are X.</div>
    <div class="board" id="board">
      <div class="cell" data-i="0"></div>
      <div class="cell" data-i="1"></div>
      <div class="cell" data-i="2"></div>
      <div class="cell" data-i="3"></div>
      <div class="cell" data-i="4"></div>
      <div class="cell" data-i="5"></div>
      <div class="cell" data-i="6"></div>
      <div class="cell" data-i="7"></div>
      <div class="cell" data-i="8"></div>
    </div>
    <button class="reset" id="reset">New round</button>
  </section>

  <footer>
    &copy; ${generated_at} — small notes, no analytics.
  </footer>
</main>

<script>
(function () {
  const board = document.getElementById('board');
  const status = document.getElementById('status');
  const reset  = document.getElementById('reset');
  const cells  = [...board.querySelectorAll('.cell')];
  const LINES  = [[0,1,2],[3,4,5],[6,7,8],[0,3,6],[1,4,7],[2,5,8],[0,4,8],[2,4,6]];
  let state = Array(9).fill(''), gameOver = false;

  function winner(s) {
    for (const [a,b,c] of LINES) if (s[a] && s[a]===s[b] && s[b]===s[c]) return s[a];
    return s.every(v => v) ? 'draw' : null;
  }
  function render() {
    cells.forEach((c,i) => c.textContent = state[i]);
  }
  function aiMove() {
    // Prefer center, then corners, then random empty
    const order = [4, 0, 2, 6, 8, 1, 3, 5, 7];
    for (const i of order) if (!state[i]) { state[i] = 'O'; return; }
  }
  function afterMove() {
    render();
    const w = winner(state);
    if (w === 'X')     { status.textContent = 'You win.'; gameOver = true; }
    else if (w === 'O'){ status.textContent = 'I win. Rematch?'; gameOver = true; }
    else if (w)        { status.textContent = 'Draw.'; gameOver = true; }
    else               { status.textContent = 'Your move — you are X.'; }
  }
  board.addEventListener('click', (e) => {
    if (gameOver) return;
    const i = e.target.dataset.i;
    if (i === undefined || state[i]) return;
    state[i] = 'X';
    if (!winner(state)) aiMove();
    afterMove();
  });
  reset.addEventListener('click', () => {
    state = Array(9).fill(''); gameOver = false;
    status.textContent = 'Your move — you are X.';
    render();
  });
})();
</script>
</body>
</html>
HTML

    chown -R caddy:caddy /var/www/html
    chmod 644 /var/www/html/index.html
    log "camouflage site: theme=${THEME_SLUG} palette=${P_BG}/${P_ACCENT}"
    ok "landing page written to /var/www/html/index.html"
}

render_template() {
    local src="$1" dst="$2"
    [[ -f "$src" ]] || { err "template not found: $src"; exit 1; }
    sed \
        -e "s|__DOMAIN__|${DOMAIN}|g" \
        -e "s|__EMAIL__|${EMAIL}|g" \
        -e "s|__PROXY_USER__|${PROXY_USER}|g" \
        -e "s|__PROXY_PASS__|${PROXY_PASS}|g" \
        "$src" >"$dst"
}

write_configs() {
    step "writing /etc/caddy/Caddyfile and systemd unit"
    render_template "${TEMPLATES_DIR}/Caddyfile.tmpl"   /etc/caddy/Caddyfile
    render_template "${TEMPLATES_DIR}/caddy.service.tmpl" /etc/systemd/system/caddy.service
    chown root:caddy /etc/caddy/Caddyfile
    chmod 640 /etc/caddy/Caddyfile
    /usr/bin/caddy validate --config /etc/caddy/Caddyfile >>"$LOG_FILE" 2>&1 \
        || { err "Caddyfile validation failed; check $LOG_FILE"; exit 1; }
    ok "configs written and validated"
}

configure_firewall() {
    step "configuring UFW"
    ufw --force reset >>"$LOG_FILE" 2>&1
    ufw default deny incoming >>"$LOG_FILE" 2>&1
    ufw default allow outgoing >>"$LOG_FILE" 2>&1
    ufw allow 22/tcp   >>"$LOG_FILE" 2>&1
    ufw allow 80/tcp   >>"$LOG_FILE" 2>&1
    ufw allow 443/tcp  >>"$LOG_FILE" 2>&1
    ufw --force enable >>"$LOG_FILE" 2>&1
    ok "UFW enabled: 22, 80, 443 allowed"
}

start_caddy() {
    step "starting caddy"
    systemctl daemon-reload
    systemctl enable --now caddy
    sleep 2
    if ! systemctl is-active --quiet caddy; then
        err "caddy failed to start; last journal lines:"
        journalctl -u caddy --no-pager -n 40 >&2
        exit 1
    fi
    ok "caddy is active"
}

wait_for_certificate() {
    step "waiting for Let's Encrypt certificate (up to 90 seconds)"
    local end=$(( $(date +%s) + 90 ))
    while (( $(date +%s) < end )); do
        if journalctl -u caddy --since "5 min ago" --no-pager 2>/dev/null \
                | grep -qE "(certificate obtained successfully|serving initial configuration)"; then
            ok "TLS certificate acquired"
            return 0
        fi
        sleep 3
    done
    warn "certificate not confirmed in 90s; check with: journalctl -u caddy -f"
    warn "the service is running, but ACME may still be retrying"
}

print_summary() {
    local client_url="naive+https://${PROXY_USER}:${PROXY_PASS}@${DOMAIN}:443"
    local cli_proxy="https://${PROXY_USER}:${PROXY_PASS}@${DOMAIN}:443"
    cat <<EOF | tee -a "$LOG_FILE"

$(printf '%b' "$C_GRN$C_BOLD")┌──────────────────────────────────────────────────────────────$(printf '%b' "$C_RESET")
$(printf '%b' "$C_GRN$C_BOLD")│  NaiveProxy is up and running$(printf '%b' "$C_RESET")
$(printf '%b' "$C_GRN$C_BOLD")├──────────────────────────────────────────────────────────────$(printf '%b' "$C_RESET")
$(printf '%b' "$C_GRN$C_BOLD")│$(printf '%b' "$C_RESET")  Domain    : ${DOMAIN}
$(printf '%b' "$C_GRN$C_BOLD")│$(printf '%b' "$C_RESET")  User      : ${PROXY_USER}
$(printf '%b' "$C_GRN$C_BOLD")│$(printf '%b' "$C_RESET")  Password  : ${PROXY_PASS}
$(printf '%b' "$C_GRN$C_BOLD")│$(printf '%b' "$C_RESET")
$(printf '%b' "$C_GRN$C_BOLD")│$(printf '%b' "$C_RESET")  Client URL:
$(printf '%b' "$C_GRN$C_BOLD")│$(printf '%b' "$C_RESET")    ${client_url}
$(printf '%b' "$C_GRN$C_BOLD")│$(printf '%b' "$C_RESET")
$(printf '%b' "$C_GRN$C_BOLD")│$(printf '%b' "$C_RESET")  Local smoke test (CLI \`naive\` uses raw https:// not naive+https://):
$(printf '%b' "$C_GRN$C_BOLD")│$(printf '%b' "$C_RESET")    naive --listen=socks://127.0.0.1:1080 --proxy='${cli_proxy}' &
$(printf '%b' "$C_GRN$C_BOLD")│$(printf '%b' "$C_RESET")    curl -sx socks5h://127.0.0.1:1080 https://ifconfig.me/ip
$(printf '%b' "$C_GRN$C_BOLD")│$(printf '%b' "$C_RESET")
$(printf '%b' "$C_GRN$C_BOLD")│$(printf '%b' "$C_RESET")  Full log: ${LOG_FILE}
$(printf '%b' "$C_GRN$C_BOLD")└──────────────────────────────────────────────────────────────$(printf '%b' "$C_RESET")

EOF
}

# ---------- main ----------
main() {
    # Ensure log file exists early
    touch "$LOG_FILE"
    chmod 600 "$LOG_FILE"
    log "=== naive-installer start ==="

    require_root
    require_ubuntu
    require_ports_free

    read_inputs

    check_dns "$DOMAIN"

    install_apt_deps
    install_go
    download_naive
    build_caddy
    create_caddy_user
    deploy_camouflage_site
    write_configs
    configure_firewall
    start_caddy
    wait_for_certificate

    print_summary
    log "=== naive-installer done ==="
}

main "$@"
