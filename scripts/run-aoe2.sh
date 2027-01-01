#!/bin/zsh
# Start AoE2 DE directly (not through Steam's Play button).
#   run-aoe2.sh soft    Part A: patched ntdll + x87sidecar soft-fault delivery
#   run-aoe2.sh stock   unmodified CrossOver, same launch path (for A/B tests)
# Environment:
#   AOE2_BOTTLE  CrossOver bottle name (default "Age of Empires II Definitive Edition")
#   AOE_HUD=1    show the Metal performance HUD
#   AOE2_NO_REORDER=1  start without the health-bar speed-up (plain Part A)
#   AOE2_NO_F54A=1     start without the stutter fix (Rosetta clean-up in small steps)
#   AOE2_NO_MSYNC=1    do not use MSync (CrossOver setting) when this launcher starts Steam
#   AOE2_NO_TEXTFIX=1  use CrossOver's own DXMT instead of our DXMT build with the menu-text fix
#   AOE2_FASTQPC=1     turn ON the faster clock (F59): optional, opt-in, default off pending the user's choice
#   Defaults per fix: defaults.conf next to this script. AOE2_<NAME>=1 forces a fix on, AOE2_NO_<NAME>=1 off.
#   Each switch affects only its own fix. Everything off: Steam's Play button or "run-aoe2.sh stock".
#   None of these switches touches the MANIFEST gate: on any CrossOver mismatch the start is stock.
#
# Version-bound fixes (grade C: tied to a macOS/Rosetta build; grade D: tied to a game build) are listed
# in rules.manifest next to this script. Each one checks its own target and switches itself off on any
# other version; this launcher then SAYS so (one notification per fix, and logs/reports-*.log).
#   run-aoe2.sh captureage [--restart] [captureage://...]   CaptureAge (not the game) in the patched copy, with
#                the same fixes for any game CaptureAge starts; --restart first closes a running CaptureAge.
#   run-aoe2.sh captureage-stock [captureage://...]          CaptureAge in the normal CrossOver (fixes off).
#                Both add --in-process-gpu (CaptureAge's window stays blank under CrossOver without it) and keep
#                watching CaptureAge (run-captureage.sh) until it quits. In "soft" mode a background watcher fixes a
#                CaptureAge that the game's "Spectate with CA" button starts without that flag (2.2: only with AOE2_CAWATCH=1).
#   AOE2_ARGS="..."  extra game switches (e.g. SKIPINTRO GAM=x); single player tests only
#   AOE2_BACKEND=wined3d|bottle|dxvk|d3dmetal|dxmt
#                graphics backend for the game (default dxmt, measured fastest and smoothest
#                with Part A; fallback d3dmetal, conservative wined3d; "bottle" keeps the
#                bottle's own setting)
#
# Steam is started first (in the normal CrossOver) if it is not running, and the game
# waits until Steam is signed in (up to 10 minutes).
#
# Safety: "soft" falls back to an unmodified start (and shows a notification) when
#   - the bottle was upgraded by a different CrossOver version than the patched copy,
#   - a wineserver of a different CrossOver version is running (e.g. Steam after an update),
#   - the game's .text range cannot be read,
#   - the patched start fails early (bridge address taken, sidecar not starting).
# The .text range of AoE2DE_s.exe is read from the PE header at every start,
# so game updates need no rebuild.
setopt no_bg_nice
# CaptureAge modes: everything below runs as "soft"/"stock"; only the final start differs.
ca_mode=0; ca_restart=0; ca_url=
case "$1" in
  captureage|captureage-stock)
    ca_mode=1; [[ "$1" == captureage-stock ]] && ca_mode=2
    for a in "${@:2}"; do case "$a" in --restart) ca_restart=1 ;; captureage://*) ca_url=$a ;; esac; done
    (( ca_mode == 2 )) && set -- stock || set -- soft ;;
esac
# "run-aoe2.sh soft --restart": a game running WITHOUT the fixes (e.g. one that CaptureAge started through Steam) is
# closed first and started again with them. A game that already runs with the fixes is left alone.
game_restart=0; [[ "$1" == soft && "$2" == --restart ]] && game_restart=1
# Every start skips the intro video (the game's own SKIPINTRO option). Under CrossOver the intro never plays: it fails at
# once, or the game hangs on "Opening video..." with a black window (and in captureage mode CaptureAge then waits for
# port 4341 forever). Added to the player's own AOE2_ARGS, never replacing them, never twice.
if [[ " ${AOE2_ARGS:-} " != *" SKIPINTRO "* ]]; then AOE2_ARGS="${AOE2_ARGS:+$AOE2_ARGS }SKIPINTRO"; fi
ca_game_running=0
PREFIX=${0:A:h}
bottle=${AOE2_BOTTLE:-"Age of Empires II Definitive Edition"}
bottles=${CX_BOTTLE_PATH:-$HOME/Library/Application Support/CrossOver/Bottles}
exe="C:/Program Files (x86)/Steam/steamapps/common/AoE2DE/AoE2DE_s.exe"
unix_exe="$bottles/$bottle/drive_c/Program Files (x86)/Steam/steamapps/common/AoE2DE/AoE2DE_s.exe"
# 2.1.4: the game may sit in another Steam library (an external disk) or a folder chosen in Settings (AOE2_GAME_DIR).
# find-game.sh reads the bottle's libraryfolders.vdf and drive letters; without a result the default path above stays.
game_from=default
if game_loc=$(zsh "$PREFIX/find-game.sh" "$bottles/$bottle" 2>/dev/null); then
  unix_exe=${${(M)${(f)game_loc}:#unix=*}#unix=}; exe=${${(M)${(f)game_loc}:#win=*}#win=}; game_from=${${(M)${(f)game_loc}:#from=*}#from=}
fi
# A game process shows its Windows path as argv[0]: any drive letter, anchored.
game_re='^[A-Za-z]:.*.AoE2DE_s\.exe( |$)'
copy_app="$PREFIX/SoftFault-CrossOver.app"
ca_exe="C:/users/crossover/AppData/Local/Programs/CaptureAge/CaptureAge.exe"
ca_unix="$bottles/$bottle/drive_c/users/crossover/AppData/Local/Programs/CaptureAge/CaptureAge.exe"
if (( ca_mode )) && [[ ! -f "$ca_unix" ]]; then echo "CaptureAge is not installed in bottle $bottle."; exit 1; fi
stock_app=${CX_APP:-/Applications/CrossOver.app}
mkdir -p "$PREFIX/logs"
stamp=$(date +%Y%m%d-%H%M%S)
echo "game: $exe ($game_from)" >> "$PREFIX/logs/reports-$stamp.log"

notify() {
  echo "$1"
  /usr/bin/osascript -e "display notification \"$1\" with title \"$app_title\"" >/dev/null 2>&1
}
app_title=$(sed -n 's/^APP_NAME=//p' "$PREFIX/names.conf" 2>/dev/null | head -1); app_title=${app_title:-AoE2 DE (Part A)}
bundle_version() { [[ -f "$1/Contents/Info.plist" ]] && /usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$1/Contents/Info.plist" 2>/dev/null; }

# --- graphics backend for the game process ------------------------------------
# CrossOver's bin/wine overwrites inherited variables with the bottle's
# [EnvironmentVariables] (CX_GRAPHICS_BACKEND, WINEDXVK, ...), so a plain export would
# not win. CX_ENV is applied after the bottle's settings. It is set only on the two
# game commands below, so the bottle and Steam keep their own backend.
backend=${AOE2_BACKEND:-dxmt}
game_cxenv=${CX_ENV:-}
# The game is started directly, not through Steam's Play button. Steam sets these two for every game it launches; with
# them Steamworks treats this start as Steam's and does not ask Steam to start a second copy (it does that when the game
# folder has no steam_appid.txt, which is the normal case). Only the game gets them, never Steam or CaptureAge.
steam_ids="SteamAppId=813780 SteamGameId=813780"
case "$backend" in
  bottle) ;;
  wined3d) game_cxenv="CX_GRAPHICS_BACKEND=wined3d WINEDXVK=0${game_cxenv:+ $game_cxenv}" ;;
  dxvk|d3dmetal|dxmt) game_cxenv="CX_GRAPHICS_BACKEND=$backend${game_cxenv:+ $game_cxenv}" ;;
  *) echo "unknown AOE2_BACKEND '$backend' (wined3d|bottle|dxvk|d3dmetal|dxmt)"; exit 2 ;;
esac

# Start CaptureAge (+ its watchdog, which keeps this process alive until CaptureAge quits) with wine of $1.
# Backend (2.2): DXMT when the textfix set is in use: its d3d11.dll (capsurf) answers IDXGISurface for CaptureAge.exe only,
# which CaptureAge's renderer needs (CreateRenderTarget; stock DXMT returns E_NOINTERFACE and its worker quits). The game's
# output is byte-identical with that d3d11. Without the textfix set (switched off, or macOS too old) CaptureAge keeps
# DXVK. ca_backend is set after the textfix gate below; AOE2_CA_BACKEND overrides it (diagnostics).
# Same CX_ENV as the game (MSync etc.), only the backend replaced.
ca_backend=dxvk
ca_env() { local e; e=$(print -r -- "$game_cxenv" | sed -E 's/(^| )(CX_GRAPHICS_BACKEND|WINEDXVK)=[^ ]*//g; s/^ +//'); print -r -- "CX_GRAPHICS_BACKEND=${AOE2_CA_BACKEND:-$ca_backend}${e:+ $e}"; }
start_captureage() {
  unset AOE2_FASTQPC AOE2_FAST_CARET AOE2_FAST_SETCURSOR AOE2_FAST_KMTMEM   # F59/T4 are not gated to the game exe
  CX_ENV="$(ca_env)" CA_CROSSOVER="$1" CA_EXE="$ca_exe" CA_URL="$ca_url" CA_RESTART=$ca_restart CA_RUNTIME="$2" \
    CA_TREBUCHET=1 CA_NO_DIALOG=1 CA_LOG="$PREFIX/logs/captureage-$stamp.log" exec "$PREFIX/run-captureage.sh"
}
run_stock() {
  if (( ca_mode )); then
    echo "mode captureage-stock, backend $backend, log: $PREFIX/logs/captureage-$stamp.log"
    [[ -n "${AOE2_DRYRUN:-}" ]] && return 0
    start_captureage "$stock_app" ""
  fi
  local log="$PREFIX/logs/run-stock-$stamp.log"
  echo "mode stock, backend $backend, log: $log"
  [[ -n "${AOE2_DRYRUN:-}" ]] && return 0
  CX_ENV="$steam_ids${game_cxenv:+ $game_cxenv}" "$stock_app/Contents/SharedSupport/CrossOver/bin/wine" --no-update --bottle "$bottle" "$exe" ${=AOE2_ARGS:-} > "$log" 2>&1
}

fallback() {
  if (( ca_mode )); then notify "CaptureAge not used: $1 Starting it without the fixes."; run_stock; exit $?; fi
  notify "Part A not used: $1 Starting normally."
  run_stock
  exit $?
}

if gp=$(pgrep -if "$game_re" | head -1); [[ -n "$gp" ]]; then
  if (( ca_mode )); then   # CaptureAge attaches to the running game as it is; the game is never closed
    ca_game_running=1
    /usr/sbin/lsof -Fn -p "$gp" 2>/dev/null | grep -qF "$copy_app/" || echo "AoE2 runs without the fixes: CaptureAge will show it as it is."
  elif (( game_restart )) && ! /usr/sbin/lsof -Fn -p "$gp" 2>/dev/null | grep -qF "$copy_app/"; then
    echo "The game runs without the fixes: closing it and starting it again with them."
    pkill -TERM -if "$game_re"
    for i in {1..10}; do pgrep -if "$game_re" >/dev/null || break; sleep 1; done
    pkill -KILL -if "$game_re" 2>/dev/null; sleep 1
  else notify "AoE2 is already running."; exit 1; fi
fi
[[ -n "${AOE_HUD:-}" ]] && export MTL_HUD_ENABLED=1

# --- FIRST: is everything exactly what this release was built for? (MANIFEST, fails closed) ---
# Checked before Steam is started, so a CrossOver update never runs our files. On any mismatch
# the start below is the normal CrossOver one (Steam + game through /Applications CrossOver).
manifest_problem() {
  local mf="$PREFIX/MANIFEST" want k p h f
  [[ -f "$mf" ]] || { echo "the install has no MANIFEST (reinstall)"; return 0; }
  want=$(awk '$1=="built_for_cx"{print $2}' "$mf")
  local have=$(bundle_version "$stock_app") copyv=$(bundle_version "$copy_app")
  ver_ok() { [[ "$1" == "$2" || ( "$2" != *.*.*.* && "$1" == "$2".* ) ]]; }
  ver_ok "$have" "$want" || { echo "CrossOver is now ${have:-unknown}; this release is built for $want"; return 0; }
  ver_ok "$copyv" "$want" || { echo "the patched CrossOver copy is ${copyv:-missing}, expected $want (reinstall)"; return 0; }
  while read -r k p h; do
    case "$k" in
      stock) f="$stock_app/Contents/SharedSupport/CrossOver/$p" ;;
      ours)  case "$p" in copy:*) f="$copy_app/Contents/SharedSupport/CrossOver/${p#copy:}" ;; prefix:*) f="$PREFIX/${p#prefix:}" ;; *) continue ;; esac ;;
      *) continue ;;
    esac
    [[ "$(shasum -a 256 "$f" 2>/dev/null | cut -d' ' -f1)" == "$h" ]] || { echo "${p} differs from the release ($k file)"; return 0; }
  done < "$mf"
  return 1
}
gate_reason=
[[ "$1" == soft ]] && gate_reason=$(manifest_problem)

# --- Steam must run and be signed in before the game starts --------------------
# Steam runs in the normal CrossOver (as when started from CrossOver). The game then
# joins Steam's wineserver; the version check below makes sure they match.
stock_wine="$stock_app/Contents/SharedSupport/CrossOver/bin/wine"
steam_running() { pgrep -if "^C:.Program Files \(x86\).Steam.steam\.exe" >/dev/null; }
steam_signed_in() {
  steam_running >/dev/null || return 1
  local u
  u=$(env -u MTL_HUD_ENABLED "$stock_wine" --no-update --bottle "$bottle" \
      reg query 'HKCU\Software\Valve\Steam\ActiveProcess' /v ActiveUser 2>/dev/null \
      | tr -d '\r' | awk '/ActiveUser/ {print $NF}')
  [[ -n "$u" && "$u" != "0x0" && "$u" != "0" ]]
}
# --- version-bound rules: names and status from rules.manifest (falls back to built-in names) ---
rules_mf="$PREFIX/rules.manifest"
rule_field() {   # rule_field <id> <key>  -> value from rules.manifest ("rule <id> key=value key=\"two words\" ...")
  [[ -f "$rules_mf" ]] || return 1
  local line; line=$(grep -E "^rule $1 " "$rules_mf" | head -1); [[ -n "$line" ]] || return 1
  if [[ "$line" =~ " $2=\"([^\"]*)\"" ]]; then print -r -- "$match[1]"
  elif [[ "$line" =~ " $2=([^ ]*)" ]]; then print -r -- "$match[1]"; fi
}
rule_off() {     # rule_off <id> <reason>: the fix found a version it was not made for; warn, keep the rest on
  local name=$(sed -n "s/^FIX_${1:u}=//p" "$PREFIX/names.conf" 2>/dev/null | head -1)
  [[ -n "$name" ]] || name=$(rule_field "$1" name); [[ -n "$name" ]] || name="$1"
  local what=$(rule_field "$1" target); case "$what" in game) what="game version" ;; rosetta) what="macOS/Rosetta version" ;; *) what="version" ;; esac
  echo "rule $1: OFF ($2)" >> "$PREFIX/logs/reports-$stamp.log"
  notify "$name is off: it does not match this $what. The game runs normally; the other fixes stay on."
}
# --- per-fix switches (each fix on by default except F59; AOE2_NO_<FIX>=1 turns one fix off) ---
# Defaults come from defaults.conf next to this script (shipped with the release: "NAME=1" on, "NAME=0" off),
# so a fix that passes its checks is turned on by editing data, not code. For each NAME:
# AOE2_NO_<NAME>=1 forces it off, AOE2_<NAME>=1 forces it on (the launcher app sets one of the two).
typeset -A dflt; dflt=(REORDER 1 F54A 1 TEXTFIX 1 MSYNC 0 FASTQPC 0 UCRT_OFFER 0 T4 0 T13 0)
if [[ -f "$PREFIX/defaults.conf" ]]; then
  while IFS='=' read -r k v; do
    [[ "$k" =~ '^[A-Z0-9_]+$' && "$v" =~ '^[01]$' ]] && dflt[$k]=$v
  done < "$PREFIX/defaults.conf"
fi
sw() { local on=${dflt[$1]:-0} no="AOE2_NO_$1" yes="AOE2_$1"; [[ -n "${(P)no:-}" ]] && on=0; [[ -n "${(P)yes:-}" ]] && on=1; print $on; }
want_reorder=$(sw REORDER); want_f54a=$(sw F54A); want_textfix=$(sw TEXTFIX)
want_msync=$(sw MSYNC); want_fastqpc=$(sw FASTQPC); want_ucrt_offer=$(sw UCRT_OFFER); want_t4=$(sw T4); want_t13=$(sw T13)
unset AOE_SUBST_COUNT AOE_SUBST_LIST AOE_RECLAIM_TEST_MUTATE AOE_RECLAIM_BUDGET_US AOE2_FASTQPC AOE2_FAST_CARET AOE2_FAST_SETCURSOR AOE2_FAST_KMTMEM   # set below, only for the patched start
# MSync is a mode of the bottle's wineserver: every process of the bottle must match it. The launcher
# chooses it only when it starts Steam itself; otherwise it follows the server that is already running.
server_msync() {   # prints on|off for the running wineserver of this bottle, or none
  local p e
  for p in $(pgrep -f '/wineserver$' 2>/dev/null); do
    e=$(ps -E -ww -o command= -p $p 2>/dev/null)
    [[ "$e" == *"/Bottles/$bottle"* ]] || continue
    [[ "$e" == *WINEMSYNC=1* ]] && { echo on; return; }
    echo off; return
  done
  echo none
}
ensure_steam() {
  if grep -qE '"WantsOfflineMode"[[:space:]]+"1"' "$bottles/$bottle/drive_c/Program Files (x86)/Steam/config/loginusers.vdf" 2>/dev/null; then
    notify "Steam is in offline mode, so multiplayer won't connect. In Steam choose Steam > Go Online, then start the game."
  fi
  # A running Steam is trusted anyway (see below); check that first and skip the 0.8 s `wine reg query`.
  steam_running && return 0
  steam_signed_in && return 0
  if [[ -n "${AOE2_DRYRUN:-}" ]]; then echo "Steam not running or not signed in (dry run: not starting it)"; return 0; fi
  # Steam already open: trust it (its ActiveUser value is not always set).
  steam_running && return 0
  notify "Starting Steam first. The game starts when Steam is ready."
  local steam_cxenv=""
  [[ "$(server_msync)" == none ]] && (( want_msync )) && steam_cxenv="WINEMSYNC=1"
  CX_ENV="$steam_cxenv" env -u MTL_HUD_ENABLED nohup "$stock_wine" --no-update --bottle "$bottle" \
    "C:/Program Files (x86)/Steam/steam.exe" > "$PREFIX/logs/steam-$stamp.log" 2>&1 &!
  # Ready = ActiveUser set, or Steam's UI (steamwebhelper renderer) up for 30 s.
  # Up to 10 minutes for updates and sign-in.
  local ui=0
  for i in {1..200}; do
    sleep 3
    if steam_signed_in; then sleep 8; return 0; fi
    if pgrep -if '^C:.Program Files \(x86\).Steam.bin.cef.*steamwebhelper\.exe --type=renderer' >/dev/null; then
      (( ui += 3 )); (( ui >= 30 )) && return 0
    fi
  done
  notify "Steam is not signed in after 10 minutes. Sign in to Steam and start the launcher again."
  exit 1
}
ensure_steam
# MSync for the game = the mode of the running server (a mismatch is never allowed).
msync=off
case "$(server_msync)" in
  on)   msync=on
        (( want_msync )) || echo "msync: AOE2_NO_MSYNC=1 ignored for this start: the bottle's wineserver already runs with MSync (quit Steam to change it)" >> "$PREFIX/logs/reports-$stamp.log" ;;
  off)  (( want_msync )) && echo "msync: not used for this start: the bottle's wineserver runs without it (Steam was started elsewhere). Quit Steam and start this launcher to use it." >> "$PREFIX/logs/reports-$stamp.log" ;;
  none) (( want_msync )) && msync=on ;;   # dry run without Steam: the start would use it
esac
[[ $msync == on ]] && game_cxenv="WINEMSYNC=1${game_cxenv:+ $game_cxenv}"

case "$1" in
  stock) run_stock; exit $? ;;
  soft) [[ -n "$gate_reason" ]] && fallback "$gate_reason." ;;
  *) echo "usage: $0 soft|stock"; exit 2 ;;
esac

# --- checks -------------------------------------------------------------------
copy_ver=$(bundle_version "$copy_app")
[[ -z "$copy_ver" ]] && fallback "patched CrossOver copy not found."
bottle_ver=$(sed -n 's/^"Version" = "\(.*\)"/\1/p' "$bottles/$bottle/cxbottle.conf" 2>/dev/null)
if [[ -n "$bottle_ver" && "$bottle_ver" != "$copy_ver" ]]; then
  fallback "the bottle is now on CrossOver $bottle_ver, Part A is built for $copy_ver. Rebuild Part A for the new version."
fi
# A running wineserver from another CrossOver build (e.g. Steam started after a CrossOver update)
for ws in ${(f)"$(ps -axo comm= | grep '/wineserver$')"}; do
  ws_app=${ws%%/Contents/*}
  [[ "$ws_app" == "$copy_app" ]] && continue
  ws_ver=$(bundle_version "$ws_app")
  if [[ -n "$ws_ver" && "$ws_ver" != "$copy_ver" ]]; then
    fallback "Steam or another Wine program is running in CrossOver $ws_ver. Quit it first to use Part A."
  fi
done

# game-code.pl reads the game's files with macOS's own Perl. Never python3 here: without the Xcode command line tools it is
# only a stub that fails (issue 30). On an error its one line says why; the player and the log get that reason.
game_code() { LC_ALL=C /usr/bin/perl -T "$PREFIX/game-code.pl" "$@"; }
range=$(game_code range "$unix_exe" 2>&1)
if [[ ! "$range" =~ '^0x[0-9a-f]+ 0x[0-9a-f]+$' ]]; then
  echo "range: not read from $unix_exe: ${range:-no output}" >> "$PREFIX/logs/reports-$stamp.log"
  case "$range" in
    *"Operation not permitted"*|*"Permission denied"*) fallback "macOS does not let Trebuchet read the game's program file. Check System Settings > Privacy & Security > Files and Folders." ;;
    "cannot open the file"*|"cannot read the file"*) fallback "the game's program file could not be read." ;;
    "not a Windows program file"*|"no .text section"*) fallback "the game's program file looks damaged. In Steam, verify the game's files." ;;
    *) fallback "could not read the game's code range (details: Show Log)." ;;
  esac
fi

# --- patched start ------------------------------------------------------------
R="$copy_app/Contents/SharedSupport/CrossOver"
export AOE_SOFTFAULT_PC=${range% *} AOE_SOFTFAULT_END=${range#* }
export WINELOADER="$R/bin/wineloader"
export AOELAB_SIDECAR_PATH="$PREFIX/x87sidecar"
export AOE2_SOFTFAULT=1
# --- stutter fix F54a (on unless AOE2_NO_F54A=1): Rosetta's clean-up in steps of at most 2 ms. ---
# Fail-closed (2.1.3): only on a Rosetta runtime it was tested on (sha256 list "rosetta=" in rules.manifest; a rule pack
# can add builds). The sidecar alone would also install on an untested build when its locator finds the sites (2.1.2 did
# so on macOS 26.6.2, where the game crashed at start); here any other build keeps Rosetta's stock clean-up.
f54a=off
if (( want_f54a )); then
  rt_sha=$(/usr/bin/shasum -a 256 /usr/libexec/rosetta/runtime 2>/dev/null | cut -d' ' -f1); f54a_tested=$(rule_field f54a rosetta)
  if [[ -n "$rt_sha" && -n "$f54a_tested" && ",$f54a_tested," == *",$rt_sha,"* ]]; then
    export AOE_RECLAIM_BUDGET_US=2000 AOE_RECLAIM_LOG="$PREFIX/logs/reclaim-$stamp.log"; f54a=on
  else
    [[ -n "$rt_sha" ]] && rt_id="${rt_sha:0:16}…" || rt_id=unreadable
    rule_off f54a "not tested on this Rosetta build (runtime $rt_id)"
  fi
fi
# --- faster clock F59 (opt-in: AOE2_FASTQPC=1) ---
fastqpc=off
(( want_fastqpc )) && [[ -e "$PREFIX/.has-fastqpc" ]] && { export AOE2_FASTQPC=1; fastqpc=on; }
# --- T4 (caret/cursor answered in the client; release win32u.so, only if shipped): AOE2_T4=1 / AOE2_NO_T4=1 ---
t4=off
(( want_t4 )) && [[ -e "$PREFIX/.has-t4" ]] && { export AOE2_FAST_CARET=1 AOE2_FAST_SETCURSOR=1 AOE2_FAST_KMTMEM=1; t4=on; }
log="$PREFIX/logs/run-soft-$stamp.log"
# --- reorder of the DLC wrapper at translation time (on unless AOE2_NO_REORDER=1) ---
# Each health bar on screen makes the game ask "DLC 8 owned AND setting 14 on", with the
# slow, anti-tamper-protected DLC lookup first. Rosetta is shown the same function with the
# cheap setting check first (same result). Game memory is not written. game-code.pl finds
# the function in this game build; if it cannot (game update), this start is plain Part A.
reorder=off
if (( want_reorder )); then
  if subst=$(game_code reorder "$unix_exe" 2>/dev/null) && [[ "$subst" == *AOE_SUBST_NEW=* ]]; then
    eval "$subst"; reorder=on
  else
    rule_off reorder "pattern not found in this game build"
  fi
fi
# --- T13 (hitch): the stack-cookie check shown to Rosetta in a tighter, identical form (default from defaults.conf) ---
# game-code.pl finds the check by fingerprint in this game build; if it cannot (game update), T13 is off and the player is told.
# The sidecar reads AOE_SUBST_LIST; the reorder's single entry above becomes the list's first entry.
t13=off
if (( want_t13 )); then
  t13_out=$(game_code t13 "$unix_exe" 2>/dev/null)
  if [[ "$t13_out" == *AOE_SUBST_LIST=* ]]; then
    export AOE_SUBST_LIST="$(print -r -- "$t13_out" | sed -n 's/^AOE_SUBST_LIST=//p' | head -1)"; t13=on
    echo "rule t13: on ($(print -r -- "$t13_out" | grep -m1 '^RULESET'))" >> "$PREFIX/logs/reports-$stamp.log"
  else
    t13_why=$(print -r -- "$t13_out" | sed -n 's/^WARN rule T13: //p' | head -1)
    rule_off t13 "${t13_why:-the locator could not run}"
  fi
fi
# --- report (never change): the bottle's C runtime (UCRT) ----------------------------
# Logged at every start. One notification per version found, with an offer pointing to the README.
# This launcher never changes the bottle; the move is the user's own, reversible step.
ucrt_dll="$bottles/$bottle/drive_c/windows/system32/ucrtbase.dll"
ucrt_ver=$(game_code version "$ucrt_dll" 2>/dev/null)
echo "ucrt: ${ucrt_ver:-not found} ($ucrt_dll)" >> "$PREFIX/logs/reports-$stamp.log"
if (( want_ucrt_offer )) && [[ "$ucrt_ver" == 10.0.10137.* && ! -e "$PREFIX/.ucrt-notice-$ucrt_ver" ]]; then
  notify "Your bottle uses the 2015 C runtime ($ucrt_ver). Optional update: README, “Optional: current C runtime”. Nothing was changed."
  : > "$PREFIX/.ucrt-notice-$ucrt_ver"
fi

# --- DXMT set (our build with the menu-text fix unless AOE2_NO_TEXTFIX=1). Two complete sets live next to the
# copy (dxmt-textfix, dxmt-crossover; both hash-checked by the MANIFEST gate above); the chosen one is copied
# into the copy before the start. Never mixed. Only matters with the dxmt backend.
textfix=off; dxmt_set=dxmt-crossover
if [[ -d "$PREFIX/dxmt-textfix" ]] && (( want_textfix )); then dxmt_set=dxmt-textfix; textfix=on; fi
# The text-fix set is used only when this Mac's macOS is at least the minimum its winemetal.so was built for (read
# from the file's Mach-O load commands; the player's Mac has no otool). Fail-closed: unreadable = CrossOver's set.
# minos is encoded as xxxx.yy.zz in nibbles; the result is major*10000+minor*100+patch, 0 = unknown.
macho_minos() {
  local -a w; local nc sz i=8 n=0 cmd v
  w=($(od -An -tu4 -v -N 32768 "$1" 2>/dev/null)) || { print 0; return; }
  (( ${#w} >= 8 && w[1] == 4277009103 )) || { print 0; return; }   # 0xfeedfacf: thin 64-bit Mach-O, little-endian
  nc=${w[5]}; sz=${w[6]}; (( sz + 32 <= 32768 )) || { print 0; return; }
  while (( n < nc )); do
    cmd=${w[i+1]}
    if (( cmd == 50 )); then v=${w[i+4]}; print $(( (v>>16)*10000 + ((v>>8)&255)*100 + (v&255) )); return; fi   # LC_BUILD_VERSION
    if (( cmd == 36 )); then v=${w[i+3]}; print $(( (v>>16)*10000 + ((v>>8)&255)*100 + (v&255) )); return; fi   # LC_VERSION_MIN_MACOSX
    (( w[i+2] >= 8 )) || break; i=$(( i + w[i+2]/4 )); n=$((n+1))
  done
  print 0
}
os_num() { local -a p; p=(${(s:.:)1}); print $(( ${p[1]:-0}*10000 + ${p[2]:-0}*100 + ${p[3]:-0} )); }
# 2.1.3: the text-fix set is also used only on the macOS versions it was tested on (27.0+). On macOS 26.6 the game
# crashed at start with it (2.1.2, before D3D device creation); its built-in Metal shaders come from a newer Metal
# toolchain than CrossOver's. Below that: CrossOver's DXMT. Raise or lower TEXTFIX_TESTED_MACOS only with a test.
# 2.2: the set's Metal shaders are now built for macOS 14 (air64_v26-apple-macosx14.0.0, was ...macosx27.2.0: the 26.6
# crash). RELEASE GATE: 2.2 ships 140000 only after a passing game + CaptureAge test on macOS 26; otherwise 270000.
TEXTFIX_TESTED_MACOS=140000
if [[ $textfix == on ]]; then
  tf_min=$(macho_minos "$PREFIX/dxmt-textfix/x86_64-unix/winemetal.so"); os_ver=$(/usr/bin/sw_vers -productVersion 2>/dev/null)
  (( tf_min && tf_min < TEXTFIX_TESTED_MACOS )) && tf_min=$TEXTFIX_TESTED_MACOS
  if (( tf_min == 0 || $(os_num "${os_ver:-0}") < tf_min )); then
    dxmt_set=dxmt-crossover; textfix=off
    (( tf_min )) && tf_need="macOS $(( tf_min/10000 )).$(( tf_min/100%100 ))" || tf_need="a macOS version that could not be read"
    echo "textfix needs $tf_need; using standard labels (this Mac: macOS ${os_ver:-unknown})" >> "$PREFIX/logs/reports-$stamp.log"
  fi
fi
dxmt_same() { [[ "$(cd "$1" 2>/dev/null && find . -type f | LC_ALL=C sort | xargs shasum -a 256 2>/dev/null)" == "$(cd "$2" && find . -type f | LC_ALL=C sort | xargs shasum -a 256)" ]]; }
[[ $textfix == on && $backend == dxmt ]] && ca_backend=dxmt
(( ca_mode )) && echo "captureage: backend ${AOE2_CA_BACKEND:-$ca_backend} (textfix $textfix)" >> "$PREFIX/logs/reports-$stamp.log"
# 2.2: CaptureAge is tested on DXMT only (the text-fix set). Without it (macOS before 27, or Clear Menu Text off) the
# start stops here, before anything runs. AOE2_CA_BACKEND=dxvk|dxmt overrides for tests. captureage-stock is CrossOver's own way.
if (( ca_mode == 1 )) && [[ -z "${AOE2_CA_BACKEND:-}" && $ca_backend != dxmt ]]; then
  if [[ -n "${tf_need:-}" ]]; then notify "CaptureAge needs $tf_need or later (this Mac: macOS ${os_ver:-unknown})."
  else notify "CaptureAge needs Clear Menu Text and the DXMT graphics path (Settings > Fixes)."; fi
  echo "captureage: not started (backend $ca_backend, textfix $textfix)" >> "$PREFIX/logs/reports-$stamp.log"; exit 3
fi
echo "mode $( (( ca_mode )) && echo captureage || echo soft ), CrossOver $copy_ver, textfix $textfix, .text $AOE_SOFTFAULT_PC-$AOE_SOFTFAULT_END, reorder $reorder, t13 $t13, f54a $f54a, fastqpc $fastqpc, t4 $t4, msync $msync, backend $backend, log: $log"
[[ -n "${AOE2_DRYRUN:-}" ]] && exit 0
if [[ -d "$PREFIX/$dxmt_set" ]] && ! dxmt_same "$R/lib/dxmt" "$PREFIX/$dxmt_set"; then
  rm -rf "$R/lib/dxmt" && cp -cR "$PREFIX/$dxmt_set" "$R/lib/dxmt" && dxmt_same "$R/lib/dxmt" "$PREFIX/$dxmt_set" \
    || fallback "could not switch the DXMT files."
  echo "dxmt: copy now uses $dxmt_set" >> "$PREFIX/logs/reports-$stamp.log"
fi
# Every start: the copy's seal must be valid (switching the DXMT set above, or a copy prepared by 2.1, breaks it), else
# macOS may call the copy "damaged". Re-seal ad hoc only when needed (verify ~0.6 s, re-seal ~1 s). Ours only.
/usr/bin/codesign --verify --deep --strict "$copy_app" >/dev/null 2>&1 || /usr/bin/codesign --force --deep --sign - "$copy_app" >/dev/null 2>&1 \
  || echo "seal: could not re-seal the CrossOver copy" >> "$PREFIX/logs/reports-$stamp.log"
# Every start: clear the quarantine flag inside Trebuchet's own folder (idempotent, fast). A copy that 2.1 prepared from a
# browser-downloaded CrossOver, or files copied out of a downloaded Trebuchet, would otherwise make Gatekeeper call the
# copy "damaged". Only $PREFIX; never /Applications/CrossOver.app or the bottle. Apple's xattr by path.
/usr/bin/xattr -dr com.apple.quarantine "$PREFIX" 2>/dev/null || true
# CaptureAge 1.26 starts a game through steam:// (Steam runs in the normal CrossOver: no fixes). So "captureage" starts
# the game here first, the Trebuchet way; CaptureAge then attaches to it (port 4341) and starts none of its own.
(( ca_mode && ca_game_running )) && start_captureage "$copy_app" "$copy_app/"
(( ca_mode )) && echo "captureage: starting the game with the fixes first" >> "$PREFIX/logs/reports-$stamp.log"
CX_ENV="$steam_ids${game_cxenv:+ $game_cxenv}" "$R/bin/wine" --no-update --bottle "$bottle" "$exe" ${=AOE2_ARGS:-} > "$log" 2>&1 &
wine_pid=$!
# The game's "Spectate with CA" button starts CaptureAge without --in-process-gpu (blank window under CrossOver).
# A background watcher, tied to the game's pid, restarts such a CaptureAge with the flag and the same captureage:// URL.
# (Not in the wait loop below: that loop only covers the first 90 s.)
# 2.2: off unless AOE2_CAWATCH=1 (the in-game button is not retested on DXMT yet; planned for 2.3).
if [[ -f "$ca_unix" && -n "${AOE2_CAWATCH:-}" ]]; then
  ( unset AOE2_FASTQPC AOE2_FAST_CARET AOE2_FAST_SETCURSOR AOE2_FAST_KMTMEM
    CX_ENV="$(ca_env)" CA_WATCH_ONLY=1 CA_WATCH_PID=$wine_pid CA_CROSSOVER="$copy_app" CA_EXE="$ca_exe" CA_TREBUCHET=1 \
      CA_NO_DIALOG=1 CA_REPORT="$PREFIX/logs/reports-$stamp.log" CA_LOG="$PREFIX/logs/captureage-$stamp.log" \
      nohup "$PREFIX/run-captureage.sh" >/dev/null 2>&1 ) &!
fi

# Backend self-check (read-only): which backend DLL the game process has mapped.
# lsof lists the files the process has open; nothing in the game is touched.
case "$backend" in
  dxmt)     backend_dll="lib/dxmt/x86_64-windows/d3d11.dll" ;;
  dxvk)     backend_dll="lib/dxvk/x86_64-windows/d3d11.dll" ;;
  d3dmetal) backend_dll="lib64/apple_gptk/wine/x86_64-windows/d3d11.dll" ;;
  wined3d)  backend_dll="lib/wine/x86_64-windows/wined3d.dll" ;;
  *)        backend_dll= ;;
esac
backend_seen=
# --- report (never change): the game window, read without any new permission ------------------
# lsappinfo (front app) and the on-screen window list (CGWindowList via JXA; owner, layer, bounds,
# front-to-back order) need no Accessibility or Screen Recording permission. The KEY-window status
# itself is only readable with Accessibility, so it is logged as "not checked".
window_report() {
  local front gpid res
  local fasn=$(lsappinfo front 2>/dev/null)
  front=$(lsappinfo info -only name "$fasn" 2>/dev/null | sed -n '1s/^"\([^"]*\)".*/\1/p')
  local fpid=$(lsappinfo info -only pid "$fasn" 2>/dev/null | sed -n 's/.*pid = \([0-9]*\).*/\1/p')
  gpid=$(pgrep -if "$game_re" | head -1)
  res=$(/usr/bin/osascript -l JavaScript - "$gpid" 2>/dev/null <<'JXA'
function run(argv){ObjC.import("CoreGraphics");ObjC.import("AppKit");
var a=ObjC.deepUnwrap(ObjC.castRefToObject($.CGWindowListCopyWindowInfo($.kCGWindowListOptionOnScreenOnly|$.kCGWindowListExcludeDesktopElements,0)));
var top=null; for(var i=0;i<a.length;i++){ if(a[i].kCGWindowLayer===0){top=a[i];break;} }
if(!top) return "no normal window on screen";
var b=top.kCGWindowBounds, f=$.NSScreen.mainScreen.frame;
var full=(b.X>=0&&b.Y>=0&&b.X+b.Width<=f.size.width&&b.Y+b.Height<=f.size.height);
var out="topmost normal window: "+top.kCGWindowOwnerName+" (pid "+top.kCGWindowOwnerPID+", game pid "+argv[0]+"), "+b.Width+"x"+b.Height+(full?" fully on screen":" NOT fully on screen");
// overlap: windows listed before the game's window (front-to-back order) that intersect it
var gi=-1; for(var j=0;j<a.length;j++){ if(String(a[j].kCGWindowOwnerPID)===String(argv[0])&&a[j].kCGWindowLayer===0){gi=j;break;} }
if(gi<0) return out+"; overlap: game window not found";
var g=a[gi].kCGWindowBounds, ov=[];
for(var k=0;k<gi;k++){ var w=a[k], wb=w.kCGWindowBounds; if(!wb||w.kCGWindowAlpha===0||w.kCGWindowOwnerName==="Window Server") continue;
  if(w.kCGWindowLayer>0&&wb.Width>=f.size.width&&wb.Height>=f.size.height) continue; // invisible full-screen system layers (Dock etc.)
  var ix=Math.min(g.X+g.Width,wb.X+wb.Width)-Math.max(g.X,wb.X), iy=Math.min(g.Y+g.Height,wb.Y+wb.Height)-Math.max(g.Y,wb.Y);
  if(ix>0&&iy>0) ov.push(w.kCGWindowOwnerName+" layer "+w.kCGWindowLayer+" "+Math.round(ix)+"x"+Math.round(iy)); }
return out+"; overlap: "+(ov.length?ov.join(", "):"none");}
JXA
)
  echo "window: front app ${front:-?} (pid ${fpid:-?}$([[ -n "$gpid" && "$fpid" == "$gpid" ]] && echo ", = the game" || echo ", NOT the game")); ${res:-window list unreadable}; key status not checked (needs Accessibility)" >> "$PREFIX/logs/reports-$stamp.log"
}
check_backend() {
  local gpid
  gpid=$(pgrep -if "$game_re" | head -1)
  [[ -n "$gpid" ]] || return 1
  /usr/sbin/lsof -Fn -p "$gpid" 2>/dev/null | grep -qF "$backend_dll"
}

# Watch the first 90 s for the patch's own fatal errors.
for i in {1..45}; do
  if [[ -n "$backend_dll" && -z "$backend_seen" ]] && (( i % 5 == 0 )) && check_backend; then
    backend_seen=1; echo "backend check: $backend ($backend_dll) loaded after ~$((i*2)) s" >> "$PREFIX/logs/backend-$stamp.log"
    window_report
  fi
  if [[ $f54a == on && -z "${f54a_seen:-}" && -s "$AOE_RECLAIM_LOG" ]]; then
    if grep -q '^\[reclaimcap\] not installed' "$AOE_RECLAIM_LOG"; then
      f54a_seen=1; rule_off f54a "$(sed -n 's/^\[reclaimcap\] not installed: //p' "$AOE_RECLAIM_LOG" | head -1)"
    elif grep -q '^\[reclaimcap\] installed' "$AOE_RECLAIM_LOG"; then
      f54a_seen=1; echo "rule f54a: on ($(grep -m1 '^\[reclaimcap\] sites' "$AOE_RECLAIM_LOG" | cut -c1-60))" >> "$PREFIX/logs/reports-$stamp.log"
    fi
  fi
  if grep -qE "software fault (bridge|translator|entries)" "$log" 2>/dev/null; then
    kill $wine_pid 2>/dev/null
    pkill -if "$game_re" 2>/dev/null
    sleep 3
    unset AOE_SOFTFAULT_PC AOE_SOFTFAULT_END WINELOADER AOELAB_SIDECAR_PATH AOE2_SOFTFAULT
    unset AOE_SUBST_PC AOE_SUBST_ORIG AOE_SUBST_NEW AOE_SUBST_LIST AOE_RECLAIM_BUDGET_US AOE_RECLAIM_LOG AOE2_FASTQPC AOE2_FAST_CARET AOE2_FAST_SETCURSOR AOE2_FAST_KMTMEM
    fallback "the patched start failed ($(grep -oE 'cannot [^(]*|software fault entries missing' "$log" | head -1))."
  fi
  kill -0 $wine_pid 2>/dev/null || break
  # captureage mode: CaptureAge starts as soon as the game's CaptureAge API listens (the main menu), at most after 90 s
  (( ca_mode )) && /usr/bin/nc -z -G 1 127.0.0.1 4341 >/dev/null 2>&1 && { ca_ready=1; break; }
  sleep 2
done
if (( ca_mode )); then
  if [[ -n "${ca_ready:-}" ]]; then echo "captureage: game started with the fixes"; echo "captureage: game ready (API up), starting CaptureAge" >> "$PREFIX/logs/reports-$stamp.log"
  elif kill -0 $wine_pid 2>/dev/null; then echo "captureage: game started with the fixes"; echo "captureage: game API not up after 90 s, starting CaptureAge anyway" >> "$PREFIX/logs/reports-$stamp.log"
  else echo "captureage: the game ended before CaptureAge started"; echo "captureage: the game ended before CaptureAge started; CaptureAge may start one through Steam (without the fixes)" >> "$PREFIX/logs/reports-$stamp.log"; fi
  start_captureage "$copy_app" "$copy_app/"   # exec: this process becomes CaptureAge's watchdog; the game runs on
fi
[[ $f54a == on && -z "${f54a_seen:-}" ]] && echo "rule f54a: no status line in $AOE_RECLAIM_LOG after 90 s (install not confirmed)" >> "$PREFIX/logs/reports-$stamp.log"
if [[ -n "$backend_dll" && -z "$backend_seen" ]] && kill -0 $wine_pid 2>/dev/null; then
  echo "backend check: $backend ($backend_dll) NOT seen in the first 90 s" >> "$PREFIX/logs/backend-$stamp.log"
  notify "Graphics backend $backend not confirmed in the first 90 s. See logs/backend-$stamp.log."
fi
wait $wine_pid
