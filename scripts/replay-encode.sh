#!/bin/bash
# Encode one replay (lesson id in $LES). Never prints the source link or key.
set +x; set -u
W=$(mktemp -d); cd "$W"
rpc(){ curl -sS -X POST "$SB/rest/v1/rpc/$1" -H "apikey: $KEY" -H "Authorization: Bearer $KEY" -H "Content-Type: application/json" -d "$2"; }
fin(){ rpc replay_job_finish "$(jq -n --arg l "$LES" --arg s "$1" --arg e "$2" --arg p "${P:-}" '{p_lesson:$l,p_status:$s,p_error:$e,p_path:$p}')" >/dev/null; echo "[$LES] $1 $2"; [ "$1" = ok ] || [ "$1" = skipped ]; exit $?; }
[ "$(rpc replay_job_has_video "$(jq -n --arg l "$LES" '{p_lesson:$l}')")" = true ] && fin skipped "already has video"
J=$(rpc replay_job_get "$(jq -n --arg l "$LES" '{p_lesson:$l}')")
[ -n "$J" ] && [ "$J" != null ] || fin failed "no queued job"
ITEM=$(echo "$J" | jq -r .item_id); SLUG=$(echo "$J" | jq -r .slug); URL=$(echo "$J" | jq -r .source_link); J=""
echo "::add-mask::$URL"
for t in 1 2 3; do curl -sS -L --fail -o src.mp4 "$URL" 2>/dev/null && break; sleep 5; done; URL=""
[ -s src.mp4 ] || fin failed "download"
SRC=$(stat -c%s src.mp4)
DUR=$(ffprobe -v error -show_entries format=duration -of csv=p=0 src.mp4 | cut -d. -f1)
H=$(ffprobe -v error -select_streams v:0 -show_entries stream=height -of csv=p=0 src.mp4 | head -1)
[ -n "$DUR" ] && [ -n "$H" ] || fin failed "source unreadable (size ${SRC}, ffprobe $(command -v ffprobe >/dev/null && echo yes || echo no), head $(head -c 60 src.mp4 | tr -c "[:print:]" . | sed "s/http[^ ]*/URL/g"))"
SC="scale=-2:720"; [ "$H" -lt 720 ] && SC="scale=-2:$((H/2*2))"
AM="-map 0:a:0"; ffprobe -v error -select_streams a -show_entries stream=index -of csv=p=0 src.mp4 | grep -q . || AM=""
ffmpeg -nostdin -v error -y -i src.mp4 -map 0:v:0 $AM -vf "$SC" -c:v libx264 -preset veryfast -crf 28 -maxrate 700k -bufsize 1400k -profile:v high -pix_fmt yuv420p -threads 0 -c:a aac -b:a 96k -ac 2 -movflags +faststart out.mp4 || fin failed "encode"
rm -f src.mp4
OD=$(ffprobe -v error -show_entries format=duration -of csv=p=0 out.mp4 | cut -d. -f1); OUT=$(stat -c%s out.mp4)
d=$((OD-DUR)); [ ${d#-} -le 60 ] || fin failed "length $OD vs $DUR"
P="$ITEM/$(date +%s)-$SLUG-720p.mp4"
c=000; for t in 1 2 3; do
  c=$(curl -sS -o /dev/null -w '%{http_code}' -X POST "https://cnojhxwqjwhxzjvkjmmi.storage.supabase.co/storage/v1/object/library-videos/$P" -H "Authorization: Bearer $KEY" -H "apikey: $KEY" -H "Content-Type: video/mp4" -H "x-upsert: false" --data-binary @out.mp4)
  [ "$c" = 200 ] && break; sleep 15; done
[ "$c" = 200 ] || fin failed "upload http $c"
SZ=$(curl -sS -X POST "$SB/storage/v1/object/list/library-videos" -H "Authorization: Bearer $KEY" -H "apikey: $KEY" -H "Content-Type: application/json" -d "{\"prefix\":\"$ITEM/\",\"limit\":1000}" | jq -r --arg n "${P#*/}" '.[]|select(.name==$n)|.metadata.size')
[ "$SZ" = "$OUT" ] || fin failed "size mismatch"
SU=$(curl -sS -X POST "$SB/storage/v1/object/sign/library-videos/$P" -H "Authorization: Bearer $KEY" -H "apikey: $KEY" -H "Content-Type: application/json" -d '{"expiresIn":300}' | jq -r '.signedURL // empty')
echo "::add-mask::$SU"
curl -sS -o chk.mp4 "$SB/storage/v1$SU" 2>/dev/null; SU=""
PD=$(ffprobe -v error -show_entries format=duration -of csv=p=0 chk.mp4 | cut -d. -f1)
d=$((${PD:-0}-OD)); [ ${d#-} -le 2 ] || fin failed "stored file check ${PD:-0} vs $OD"
R=$(rpc replay_job_attach "$(jq -n --arg l "$LES" --arg p "$P" --argjson d "$OD" '{p_lesson:$l,p_path:$p,p_dur:$d}')")
echo "$R" | grep -q "$P" || fin failed "attach"
echo "[$LES] $((SRC/1048576))MB -> $((OUT/1048576))MB, ${OD}s stored ${PD}s"
fin ok ""
