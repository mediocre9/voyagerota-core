#!/usr/bin/env bash
# one time setup on the droplet so github actions can deploy, run it as root....
# usage: sudo bash ci-access.sh <host>     the domain or ip github actions connects to
# it creates a "deployer" user whose key can only run voyager-deploy, prints the
# private key and the host key for the github secrets, then deletes the private key....
set -Eeuo pipefail

HOST="${1:-}"
CI_USER="deployer"
GATE="/usr/local/bin/voyager-deploy"
SRC="/opt/voyagerota/core/deploy/voyager-deploy"

[[ $EUID -eq 0 ]] || { echo "Run it with sudo: sudo bash ci-access.sh <host>"; exit 1; }
[[ -n "$HOST" ]] || { echo "usage: sudo bash ci-access.sh <host>"; exit 1; }
[[ -f "$SRC" ]] || { echo "$SRC not found, deploy once by hand first"; exit 1; }

# the gate is root owned so the deployer user can't change what it allows....
install -o root -g root -m 755 "$SRC" "$GATE"

id "$CI_USER" >/dev/null 2>&1 || useradd --create-home --shell /bin/bash "$CI_USER"
passwd -l "$CI_USER" >/dev/null

# sudo for the gate only, nothing else....
echo "$CI_USER ALL=(root) NOPASSWD: $GATE" > /etc/sudoers.d/voyagerota-deployer
chmod 440 /etc/sudoers.d/voyagerota-deployer
visudo -cf /etc/sudoers.d/voyagerota-deployer >/dev/null

# a fresh key, the server keeps only the public half....
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
ssh-keygen -q -t ed25519 -N "" -C "github-actions-deploy" -f "$TMP/key"
SSH_DIR="/home/$CI_USER/.ssh"
install -d -o "$CI_USER" -g "$CI_USER" -m 700 "$SSH_DIR"
# restrict: no shell, no forwarding, no tty, the key can only start the gate....
echo "restrict,command=\"$GATE\" $(cat "$TMP/key.pub")" > "$SSH_DIR/authorized_keys"
chown "$CI_USER:$CI_USER" "$SSH_DIR/authorized_keys"
chmod 600 "$SSH_DIR/authorized_keys"

echo
echo "Add these as secrets of the production environment in both GitHub repos"
echo "(Settings, Environments, production, Environment secrets):"
echo
echo "DEPLOY_HOST"
echo "$HOST"
echo
echo "DEPLOY_KNOWN_HOSTS"
echo "$HOST $(awk '{print $1" "$2}' /etc/ssh/ssh_host_ed25519_key.pub)"
echo
echo "DEPLOY_SSH_KEY (everything between the lines, including them)"
cat "$TMP/key"
echo
echo "The private key is not kept on this server. Run this script again to make a new one,"
echo "that also cuts off the old key."
