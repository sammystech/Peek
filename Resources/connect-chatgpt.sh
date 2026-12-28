#!/bin/bash
# Connects Peek to your ChatGPT plan using OpenAI's own Codex. Peek never sees your password.
export PATH="$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:$HOME/.npm-global/bin:$PATH"; clear
echo "Connect ChatGPT to Peek"; echo
if ! command -v codex >/dev/null; then
  if command -v brew >/dev/null; then echo "Installing Codex with Homebrew…"; brew install codex
  elif command -v npm >/dev/null; then echo "Installing Codex with npm…"; npm install -g --prefix "$HOME/.npm-global" @openai/codex
  else echo "Codex needs Homebrew (brew.sh) or Node.js (nodejs.org). Install one of them, then click Connect in Peek again."; exit 1; fi
  command -v codex >/dev/null || { echo; echo "The install didn't finish. Click Connect in Peek to try again."; exit 1; }
fi
echo "Your browser will open. Sign in there, then come back to Peek."; echo
codex login && { echo; echo "ChatGPT is connected. You can close this window."; } || { echo; echo "Sign-in didn't finish. Click Connect in Peek to try again."; }
