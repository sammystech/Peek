#!/bin/bash
# Installs Peek's natural voice (Chatterbox Turbo). It runs on this Mac; nothing you say is sent anywhere.
set -e
DIR="${PEEK_HOME:-$HOME/.peek}/voice-kit"; export PATH="$DIR/bin:$HOME/.local/bin:/opt/homebrew/bin:$PATH"; clear
echo "Install Peek's natural voice (about 2 GB)"; echo
[ "$(uname -m)" = arm64 ] || { echo "The natural voice needs an Apple silicon Mac. Peek will keep using the Mac's own voice."; exit 1; }
trap 'echo; echo "The install did not finish. Click Install in Peek to try again."' ERR
mkdir -p "$DIR"
command -v uv >/dev/null || { echo "Getting uv, which sets up Python…"; curl -LsSf https://astral.sh/uv/install.sh | env UV_INSTALL_DIR="$DIR/bin" UV_NO_MODIFY_PATH=1 sh; }
[ -x "$DIR/env/bin/python" ] || uv venv --python 3.11 "$DIR/env"
uv pip install $UV_EXTRA --python "$DIR/env/bin/python" "mlx-audio==0.5.9"
echo; echo "Downloading the voice…"
"$DIR/env/bin/python" - <<'PY'
from huggingface_hub import snapshot_download
for r in ("mlx-community/chatterbox-turbo-8bit", "mlx-community/S3TokenizerV2"): snapshot_download(r)
PY
echo; echo "The voice is ready. You can close this window."
