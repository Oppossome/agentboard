#!/usr/bin/env zsh
# Tests the mock-up (n.html) and takes screenshots of the whole guide. Takes a few minutes.
# Usage: zsh run.sh [folder for results]. Set CHROMIUM if the browser isn't found.
here=${0:A:h}; mock=${here:h}
out=${1:-$(mktemp -d)}; mkdir -p $out; out=${out:A}
found=(/nix/store/*-chromium-[0-9]*/bin/chromium(N))
chrome=${CHROMIUM:-$(whence -p chromium || whence -p google-chrome-stable || print -r -- ${found[-1]})}
[[ -x $chrome ]] || { echo "No Chromium found. Set CHROMIUM to its path."; exit 1 }
ch(){ timeout 300 $chrome --headless --disable-gpu --user-data-dir=$out/profile --hide-scrollbars --allow-file-access-from-files "$@" 2>/dev/null }

ch --virtual-time-budget=200000 --dump-dom file://$here/n.html | sed -n '/<pre/,/<\/pre>/p' | cut -c1-900 > $out/results.txt
cat $out/results.txt

# The guide's height is measured, so new sections are always included.
guide="<iframe id='f' src='file://$mock/index.html' style='border:0;display:block;width:1440px;height:900px"
echo "<body>$guide'></iframe><pre id='o'></pre><script>setTimeout(()=>{o.textContent='HEIGHT='+f.contentDocument.documentElement.scrollHeight},4000)</script>" > $out/height.html
height=$(ch --virtual-time-budget=15000 --dump-dom file://$out/height.html | grep -oE 'HEIGHT=[0-9]+' | head -1); height=${height#HEIGHT=}
[[ -n $height ]] || { echo "Couldn't measure the guide."; exit 1 }
rm -f $out/guide-*.png(N)
for (( y = 0, i = 1; y < height; y += 2000, i++ )); do
  echo "<body style='margin:0;overflow:hidden'>$guide;height:${height}px;margin-top:-${y}px'></iframe>" > $out/sheet.html
  ch --virtual-time-budget=15000 --window-size=1440,2000 --screenshot=$out/guide-${(l:2::0:)i}.png file://$out/sheet.html
done
echo "Guide: ${height}px, $((i-1)) screenshots in $out"

grep -q '| left | 0$' $out/results.txt && grep -q FINISHED $out/results.txt && ! grep -qE '^(<.*>)?(ERR|BAD|OVERFLOW|EMPTY|MISSING|THROW|DEADLINK)\b' $out/results.txt && echo PASSED || { echo FAILED; exit 1 }
