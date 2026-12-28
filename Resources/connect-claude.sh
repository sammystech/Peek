#!/bin/bash
# Connects Peek to Claude using Anthropic's own Claude Code. Peek never sees your password or key.
export PATH="$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"; clear
echo "Connect Claude to Peek"; echo
if ! command -v claude >/dev/null; then
  echo "Installing Claude Code from claude.ai (about a minute)…"
  curl -fsSL https://claude.ai/install.sh | bash || { echo; echo "The install didn't finish. Check your internet, then click Connect in Peek again."; exit 1; }
fi
echo "Your browser will open. Sign in there, then come back to Peek."; echo
if [ -n "${PEEK_PLAN:-}" ]; then HOW=--claudeai; else HOW=--console; fi
claude auth login $HOW && { echo; echo "Claude is connected. You can close this window."; } || { echo; echo "Sign-in didn't finish. Click Connect in Peek to try again."; }
