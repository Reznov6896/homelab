#!/bin/bash
# Prints a SHA-256 of the decoded pixels of each image, then its path, like sha256sum does for the bytes.
# Two copies with the same pixels get the same hash, whatever their metadata. Width, height, transparency
# and every frame of an animation count.
# usage: pixel-hash.sh <image>...
#
# An image that can't be decoded to the end goes to stderr and the exit code is 1. Needs ffmpeg.
# HEIC and HEIF are refused: ffmpeg can take one tile for the whole picture.
set -u
[ $# -gt 0 ] || { echo "usage: ${0##*/} <image>..." >&2; exit 2; }
command -v ffmpeg > /dev/null || { echo "ffmpeg is missing" >&2; exit 2; }
failed=0
for f in "$@"; do
  hash=
  case "${f,,}" in
    *.heic | *.heif) why="HEIC isn't supported" ;;
    # The hash is made inside ffmpeg. With "ffmpeg | sha256sum", an ffmpeg killed halfway still gives 64 characters.
    *) if out=$(ffmpeg -nostdin -v error -xerror -err_detect explode -i "file:$f" -map 0:v -fps_mode passthrough -pix_fmt rgba64le -f framehash -hash sha256 - 2>&1); then
         # Kept: the line with the dimensions, then the last column of each frame, its hash.
         pixels=$(sed -n 's/^#dimensions //p; /^[^#]/s/.*, *//p' <<< "$out")
         [[ $pixels =~ ^0:\ [0-9]+x[0-9]+($'\n'[0-9a-f]{64})+$ ]] && hash=$(sha256sum <<< "$pixels") && hash=${hash%% *}
       fi
       why=${out##*$'\n'} ;;
  esac
  if [[ $hash =~ ^[0-9a-f]{64}$ ]]; then printf '%s  %s\n' "$hash" "$f"
  else echo "not decoded: $f: $why" >&2; failed=1; fi
done
exit "$failed"
