#!/usr/bin/env bash
# Kasuku Live video converter. Turns one uploaded video into 720p + 480p HLS in 6-second pieces, locked with
# AES-128, plus a poster, and hands them back to the newsroom. Started by the newsroom with only a media id.
#   env: ID (12 hex), NEWS (https://newsroom.kasukulive.com), ENCODER_SECRET (shared with the newsroom)
#   Local test: NEWS empty, LOCAL_SRC=<file>, OUT_DIR=<folder>  (nothing is sent anywhere)
# Never prints the key or the secret. Show names never reach this script.
set -euo pipefail
[[ "${ID:-}" =~ ^[a-f0-9]{12}$ ]] || { echo "Bad media id"; exit 1; }
NEWS="${NEWS:-}"
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
cd "$work"
sig() { printf '%s' "$1" | openssl dgst -sha256 -hmac "$ENCODER_SECRET" | sed 's/^.*= //'; }
exp=$(( $(date +%s) + 21600 ))
step="start"
report_fail() {
  [ -z "$NEWS" ] && return 0
  local body; body=$(printf '{"id":"%s","ok":false,"err":"Converter stopped at: %s"}' "$ID" "$step")
  curl -fsS -X POST "$NEWS/api/encoder/done" -H "Content-Type: application/json" -H "X-Sig: $(sig "done:$body")" --data-binary "$body" >/dev/null || true
}
trap 'report_fail' ERR

step="download"
if [ -n "$NEWS" ]; then
  curl -fsSL --retry 5 --retry-all-errors -o src "$NEWS/api/encoder/src/$ID?e=$exp&s=$(sig "src:$ID:$exp")"
else
  cp "$LOCAL_SRC" src
fi
echo "Source: $(( $(stat -c %s src) / 1048576 )) MB"

step="reading the video"
secs=$(ffprobe -v error -show_entries format=duration -of csv=p=0 src | cut -d. -f1)
secs=${secs:-0}
audio=$(ffprobe -v error -select_streams a -show_entries stream=index -of csv=p=0 src | head -1 || true)
echo "Length: ${secs}s, audio: ${audio:+yes}"

step="making the key"
openssl rand 16 > enc.key
keyhex=$(od -An -tx1 enc.key | tr -d ' \n')
[ -n "${GITHUB_ACTIONS:-}" ] && echo "::add-mask::$keyhex"
printf 'key\nenc.key\n' > keyinfo

step="converting"
mkdir -p out
maps=(-map "[v720]" -map "[v480]"); vsm="v:0 v:1"
if [ -n "$audio" ]; then maps+=(-map 0:a:0 -map 0:a:0); vsm="v:0,a:0 v:1,a:1"; fi
ffmpeg -hide_banner -loglevel error -stats -y -i src \
  -filter_complex "[0:v]split=2[a][b];[a]scale=-2:'trunc(min(720,ih)/2)*2'[v720];[b]scale=-2:'trunc(min(480,ih)/2)*2'[v480]" \
  "${maps[@]}" \
  -c:v libx264 -preset veryfast -profile:v main -pix_fmt yuv420p -force_key_frames "expr:gte(t,n_forced*2)" \
  -b:v:0 2400k -maxrate:v:0 2600k -bufsize:v:0 4800k -b:v:1 1000k -maxrate:v:1 1100k -bufsize:v:1 2000k \
  -c:a aac -b:a 96k -ac 2 \
  -f hls -hls_time 6 -hls_playlist_type vod -hls_flags independent_segments -hls_key_info_file keyinfo \
  -hls_segment_filename "out/v%v/s%05d.ts" -master_pl_name master.m3u8 -var_stream_map "$vsm" "out/v%v/index.m3u8"
[ -f out/master.m3u8 ] || mv out/v0/master.m3u8 out/master.m3u8 2>/dev/null || true
t=20; [ "$secs" -lt 40 ] && t=$(( secs / 2 ))
ffmpeg -hide_banner -loglevel error -y -ss "$t" -i src -frames:v 1 -vf scale=-2:360 -q:v 4 out/thumb.jpg
rm -f enc.key src
bytes=$(du -sb out | cut -f1)
echo "Made $(find out -type f | wc -l) files, $(( bytes / 1048576 )) MB"

if [ -z "$NEWS" ]; then
  mkdir -p "$OUT_DIR"; cp -r out/. "$OUT_DIR/"; printf '%s' "$keyhex" > "$OUT_DIR/.keyhex"; echo "Local test: written to $OUT_DIR"; exit 0
fi

step="uploading"
up() { local f="$1"; curl -fsS --retry 5 --retry-all-errors -X PUT --data-binary "@$f" "$NEWS/api/encoder/put/$ID/$f?e=$exp&s=$(sig "put:$ID:$f:$exp")" >/dev/null; }
export -f up sig; export ID exp NEWS ENCODER_SECRET
( cd out && find . -type f ! -name master.m3u8 | sed 's|^\./||' | xargs -P 8 -I{} bash -c 'up "$1"' _ {} && up master.m3u8 )

step="reporting back"
body=$(printf '{"id":"%s","ok":true,"secs":%d,"bytes":%d,"key":"%s"}' "$ID" "$secs" "$bytes" "$keyhex")
curl -fsS --retry 5 --retry-all-errors -X POST "$NEWS/api/encoder/done" -H "Content-Type: application/json" -H "X-Sig: $(sig "done:$body")" --data-binary "$body" >/dev/null
echo "Done"
