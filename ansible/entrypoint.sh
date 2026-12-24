#!/usr/bin/env bash
# Start of the container: copies the SSH key into memory with the rights ssh
# asks for (a file mounted from Windows is readable by all, which it refuses),
# then runs the command.
set -euo pipefail
umask 077

mkdir -p /root/.ssh
if [ -f /run/in/ssh-key ]; then
  cat /run/in/ssh-key > /root/.ssh/key
  # A key with a passphrase: asked once, kept by an agent in this container.
  if ! ssh-keygen -y -P '' -f /root/.ssh/key >/dev/null 2>&1; then
    eval "$(ssh-agent -s)" >/dev/null
    ssh-add /root/.ssh/key
  fi
fi
[ ! -f /run/in/known_hosts ] || cat /run/in/known_hosts > /root/.ssh/known_hosts
[ ! -f /run/in/vault-password ] || cat /run/in/vault-password > /root/vault-password

exec "$@"
