#!/usr/bin/env bash
#
# naive-installer / uninstall.sh
#
# Reverses what install.sh did. By default keeps the caddy system user;
# pass --purge-user to remove it as well.
#
# Usage:
#   sudo bash uninstall.sh [--purge-user] [--yes]
#

set -euo pipefail

PURGE_USER=0
ASSUME_YES=0

for arg in "$@"; do
    case "$arg" in
        --purge-user) PURGE_USER=1 ;;
        --yes|-y)     ASSUME_YES=1 ;;
        -h|--help)
            sed -n '1,20p' "$0"
            exit 0
            ;;
        *) echo "unknown option: $arg" >&2; exit 1 ;;
    esac
done

if [[ $EUID -ne 0 ]]; then
    echo "run as root: sudo bash $0" >&2
    exit 1
fi

confirm() {
    if [[ $ASSUME_YES -eq 1 ]]; then return 0; fi
    read -rp "$1 [y/N] " ans
    [[ "$ans" =~ ^[Yy]$ ]]
}

echo "This will remove Caddy + NaiveProxy artifacts installed by install.sh."
if ! confirm "Continue?"; then
    echo "aborted"
    exit 0
fi

echo "==> stopping caddy"
systemctl disable --now caddy 2>/dev/null || true

echo "==> removing files"
rm -f /etc/systemd/system/caddy.service
systemctl daemon-reload

rm -rf /etc/caddy
rm -rf /var/log/caddy
rm -f  /usr/bin/caddy
rm -f  /usr/local/bin/naive

# /var/www/html is a common path; only remove if it was a bare marker dir
if [[ -d /var/www/html ]] && [[ -z "$(ls -A /var/www/html 2>/dev/null)" ]]; then
    rmdir /var/www/html 2>/dev/null || true
fi

if [[ $PURGE_USER -eq 1 ]]; then
    echo "==> removing caddy user"
    userdel -r caddy 2>/dev/null || true
    groupdel caddy 2>/dev/null || true
    rm -rf /var/lib/caddy
else
    echo "==> keeping caddy system user (pass --purge-user to remove)"
fi

echo "==> keeping UFW rules and installer log ($/var/log/naive-installer.log) intact"
echo "done."
