#!/bin/bash
# Tests the updater watchdog of scripts/run-captureage.sh with stand-in processes: no CrossOver, CaptureAge or game.
#   bash test/captureage_update_test.sh [run-captureage.sh]
# update: CaptureAge quits, its installer runs for 20 s from AppData/Local/captureage-updater/pending and starts
#         CaptureAge again without our flag and without the replay link -> the watchdog must restart it with both.
# quit:   CaptureAge is closed by the player -> the watchdog must stop (soon after the installer of the other case is gone).
# Both cases run at the same time (about 50 s). The stand-ins use their own exe name, so a real CaptureAge is not touched.
set -u
here="$(cd "$(dirname "$0")" && pwd)"; SUT="${1:-$here/../scripts/run-captureage.sh}"
T="$(mktemp -d)"; trap 'pkill -f "CaptureAgeTest$$" 2>/dev/null; rm -rf "$T"' EXIT
if pgrep -if '^C:.users.crossover.AppData.Local.(Temp.*captureage|captureage-updater.|Programs.CaptureAge.Uninstall)' >/dev/null; then echo "SKIP: a real CaptureAge update is running"; exit 2; fi
mkdir -p "$T/CX.app/Contents/SharedSupport/CrossOver/bin" "$T/home/Library/Application Support/CrossOver/Bottles/B"
# stand-in "wine": wine --no-update --bottle B <exe> <flags...> -> a sleeping process with that Windows command line
cat > "$T/CX.app/Contents/SharedSupport/CrossOver/bin/wine" <<'W'
#!/bin/bash
shift 3; exe="$1"; shift
exec -a "$exe" /usr/bin/perl -e 'sleep 90' -- "$@"
W
chmod +x "$T/CX.app/Contents/SharedSupport/CrossOver/bin/wine"
start() { # $1 = case name
  HOME="$T/home" CA_BOTTLE=B CA_CROSSOVER="$T/CX.app" CA_EXE="C:/users/crossover/AppData/Local/Programs/CaptureAgeTest$$$1/CaptureAge.exe" \
    CA_URL=captureage://spectate/test CA_TREBUCHET=1 CA_NO_DIALOG=1 CA_LOG="$T/$1/ca.log" bash "$SUT" >/dev/null 2>&1 &
}
lines() { pgrep -fl "^C:.users.crossover.AppData.Local.Programs.CaptureAgeTest$$$1.CaptureAge.exe" || true; }
close() { pkill -f "^C:.users.crossover.AppData.Local.Programs.CaptureAgeTest$$$1.CaptureAge.exe"; }
start quit; q=$!; start update; u=$!; sleep 7
[[ "$(lines quit)" == *--in-process-gpu* && "$(lines update)" == *--in-process-gpu* ]] || { echo "FAIL  stand-ins did not start"; exit 1; }
rc=0; t0=$SECONDS
close quit
( exec -a 'C:\users\crossover\AppData\Local\CaptureAge-updater\pending\CaptureAge 9.9.9 Setup.exe' /usr/bin/perl -e 'sleep 20' -- --updated /S --force-run ) & setup=$!
close update
wait $setup 2>/dev/null
( exec -a "C:\\users\\crossover\\AppData\\Local\\Programs\\CaptureAgeTest$$update\\CaptureAge.exe" /usr/bin/perl -e 'sleep 60' -- --updated ) & disown
sleep 14
l="$(lines update)"
if kill -0 $u 2>/dev/null && [[ "$l" == *--in-process-gpu* && "$l" == *captureage://spectate/test* && "$l" != *--updated* ]]; then echo "PASS  update: restarted with --in-process-gpu and the replay link"
else echo "FAIL  update: watchdog $(kill -0 $u 2>/dev/null && echo running || echo stopped), processes: ${l:-none}"; rc=1; fi
# quit: installer is gone now; the watchdog of the closed CaptureAge must have stopped
if kill -0 $q 2>/dev/null; then echo "FAIL  quit: watchdog still running $((SECONDS-t0)) s after the player closed CaptureAge"; rc=1; else echo "PASS  quit: watchdog stopped"; fi
kill $u 2>/dev/null; grep -h 'watchdog' "$T"/*/ca.log | sed 's/^/      /'
exit $rc
