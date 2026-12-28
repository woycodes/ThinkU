#!/bin/zsh
# Runs Ollama with models kept on the external SSD. Leave this running.
set -e
tools="${0:A:h:h:h}/toolchains/ollama"
export OLLAMA_MODELS="$tools/models"
bin="$tools/ollama"
[[ -x "$bin" ]] || bin="$(command -v ollama)" || { echo "Ollama belum terpasang (lihat README)."; exit 1; }
exec "$bin" serve
