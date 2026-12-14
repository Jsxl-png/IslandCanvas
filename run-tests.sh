#!/bin/sh
set -u
cd /var/minis/workspace/IslandCanvas-media-continuity
mkdir -p ../media-fix-evidence/full-normal ../media-fix-evidence/full-opt
failed=0
count=0
for f in $(rg --files scripts -g 'test-*.py' | sort); do
  count=$((count+1)); base=${f##*/}
  if python3 -B "$f" >"../media-fix-evidence/full-normal/$base.log" 2>&1; then :; else echo "FAIL normal $f"; rg -n -m 8 'FAIL|ERROR|Traceback|AssertionError|Error:' "../media-fix-evidence/full-normal/$base.log"; failed=1; fi
  if python3 -O -B "$f" >"../media-fix-evidence/full-opt/$base.log" 2>&1; then :; else echo "FAIL -O $f"; rg -n -m 8 'FAIL|ERROR|Traceback|AssertionError|Error:' "../media-fix-evidence/full-opt/$base.log"; failed=1; fi
done
echo "scripts=$count runs=$((count*2)) failed=$failed"
exit "$failed"
