#!/bin/bash
# Builds an Anthropic API key into Rollcall for testing: asks for the key (input hidden) and writes it to
# Secrets.xcconfig, which is git-ignored. Run it, paste the key, press Return, then press Run in Xcode.
set -euo pipefail
cd "$(dirname "$0")/.."

read -rsp "Paste your Anthropic API key, then press Return: " key
echo
key="$(printf '%s' "$key" | tr -d '[:space:]')"
if [[ "$key" != sk-ant-* ]]; then
    echo "That doesn't look like an Anthropic key (they start with sk-ant-). Nothing saved."
    exit 1
fi

umask 077
printf 'ANTHROPIC_API_KEY = %s\n' "$key" > Secrets.xcconfig
unset key
git check-ignore -q Secrets.xcconfig && echo "Saved to Secrets.xcconfig (git-ignored). Now press Run in Xcode."
