#!/bin/zsh
# Fetches the bundled four-stem HTDemucs checkpoint and the separately selected six-stem
# checkpoint. Both run entirely on this Mac and are deliberately kept out of git.
#
#   Scripts/fetch-stem-model.sh

set -euo pipefail
root=${0:A:h:h}
destination="$root/Cadence/StemModel/htdemucs.th"
sixDestination="$root/Cadence/StemModel/htdemucs_6s.safetensors"
mkdir -p "${destination:h}"

function fetch_cadence_model() {
  local target="$1" sourceURL="$2" expected="$3"
  if [[ -f "$target" ]] && [[ "$(shasum -a 256 "$target" | cut -d' ' -f1)" == "$expected" ]]; then
    echo "The model is already in place: ${target:t}"
    return
  fi
  curl -fL --progress-bar -o "$target.partial" "$sourceURL"
  local actual
  actual=$(shasum -a 256 "$target.partial" | cut -d' ' -f1)
  if [[ "$actual" != "$expected" ]]; then
    rm -f "$target.partial"
    echo "The download doesn't match the expected checksum for ${target:t}." >&2
    exit 1
  fi
  mv "$target.partial" "$target"
  echo "Fetched $target"
}

fetch_cadence_model "$destination" \
  "https://dl.fbaipublicfiles.com/demucs/hybrid_transformer/955717e8-8726e21a.th" \
  "8726e21a993978c7ba086d3872e7608d7d5bfca646ca4aca459ffda844faa8b4"
fetch_cadence_model "$sixDestination" \
  "https://huggingface.co/set-soft/audio_separation/resolve/939723568b2dca203e61cc7294317ba38549964f/Demucs/htdemucs_6s.safetensors" \
  "f56fe666f0bbf3a645764856ed90f8c5dd8cf4430b1d9649b94e29ec45aa9057"
