#!/bin/zsh
# Test for scripts/game-code.pl and its use in run-aoe2.sh: made-up program files and a fake install in a temporary folder.
# No CrossOver, no game, no Steam: run-aoe2.sh runs with AOE2_DRYRUN, and pgrep, ps and osascript are replaced.
#   zsh test/game_code_test.sh [AoE2DE_s.exe]   -> "game_code_test: N passed" and exit 0, or the failing cases and exit 1
# With a real AoE2DE_s.exe as argument it also compares game-code.pl with the Python reference on that file (read-only).
emulate -L zsh
here=${0:A:h}; S=$here/../scripts
T=$(mktemp -d "${TMPDIR:-/tmp}/game-code-test.XXXXXX"); T=${T:A}; trap 'chmod -R u+rw $T; rm -rf $T' EXIT
pass=0; fail=0
is() { if [[ "$2" == "$3" ]]; then pass=$((pass+1)); else fail=$((fail+1)); print -r -- "FAIL $1"; print -r -- "  want $3"; print -r -- "  got  $2"; fi; }
has() { if [[ "$2" == *"$3"* ]]; then pass=$((pass+1)); else fail=$((fail+1)); print -r -- "FAIL $1"; print -r -- "  want ...$3..."; print -r -- "  got  $2"; fi; }
gc() { /usr/bin/perl -T $S/game-code.pl "$@" 2>&1; }

# mkexe <file> <offset of the PE header> <copies of the cookie check>: .text at 0x140001000 (0x1800 long) with the DLC wrapper
# at +0x100 and the cookie check at +0x400, .data (writable) at 0x140003000
mkexe() {
  /usr/bin/perl -e '
    my ($out, $pe, $n) = @ARGV; my $raw = $pe + 0x400; my $d = "\0" x ($raw + 0x2000);
    my $put = sub { substr($d, $_[0], length $_[1]) = $_[1] };
    $put->(0, "MZ"); $put->(0x3c, pack "V", $pe); $put->($pe, "PE\0\0" . pack "v2", 0x8664, 2);
    $put->($pe + 20, pack "v", 240); $put->($pe + 24, pack "v", 0x20b); $put->($pe + 48, pack "Q<", 0x140000000);
    my $sh = $pe + 24 + 240;
    $put->($sh, pack "a8 V4 x12 V", ".text", 0x1800, 0x1000, 0x1800, $raw, 0x60000020);
    $put->($sh + 40, pack "a8 V4 x12 V", ".data", 0x1000, 0x3000, 0x200, $raw + 0x1800, 0xc0000040);
    my $rel = sub { pack "l<", $_[0] - $_[1] };
    my $f = 0x140001100;   # calls 0x140001800, 0x140001900, settings pointer 0x140003010
    $put->($raw + 0x100, pack("H*", "40534883ec20b908000000e8") . $rel->(0x140001800, $f + 16) . pack("H*", "488b0d") . $rel->(0x140003010, $f + 23)
      . pack("H*", "ba0e0000000fb6d8e8") . $rel->(0x140001900, $f + 36) . pack("H*", "83f801750a84db74064883c4205bc332c04883c4205bc3"));
    for my $i (0 .. $n - 1) { my $c = 0x140001400 + 0x40 * $i;
      $put->($raw + 0x400 + 0x40 * $i, pack("H*", "483b0d") . $rel->(0x140003000, $c + 7) . pack("H*", "751048c1c11066f7c1ffff7501c348c1c910e9") . $rel->(0x140001a00, $c + 30)); }
    open my $o, ">:raw", $out or die; print $o $d; close $o' "$@"
}
mkexe $T/a.exe 408 1; mkexe $T/far.exe 8192 1; mkexe $T/two.exe 408 2; mkexe $T/none.exe 408 0

# 1. Results on made-up files
is "range" "$(gc range $T/a.exe)" "0x140001000 0x140002800"
is "range, header after the first 4096 bytes" "$(gc range $T/far.exe)" "0x140001000 0x140002800"
W=40534883ec20b908000000e8f0060000488b0df91e0000ba0e0000000fb6d8e8dc07000083f801750a84db74064883c4205bc332c04883c4205bc3
N=53eb1bccccccb908000000e8f006000084c00f95c00fb6c04883c4205bc34883ec20488b0de71e00006a0e5ae8cf07000083f80174d032c0ebdecc
is "reorder" "$(gc reorder $T/a.exe | grep -v '^#')" "export AOE_SUBST_PC=0x140001100
export AOE_SUBST_ORIG=$W
export AOE_SUBST_NEW=$N"
C="0x140001400:483b0df91b0000751048c1c11066f7c1ffff7501c3:483b0df91b0000751048c1c9306685c966907501c3"
is "t13" "$(gc t13 $T/a.exe | head -1)" "AOE_SUBST_LIST=$C"
has "t13 names its rule set" "$(gc t13 $T/a.exe)" "RULESET "
has "t13, two matches -> off" "$(gc t13 $T/two.exe)" "WARN rule T13: 2 matches (need exactly 1)"
has "t13, no match -> off" "$(gc t13 $T/none.exe)" "WARN rule T13: 0 matches (need exactly 1)"
/usr/bin/perl -e 'print "xx", map { "$_\0" } split //, "FileVersion\0\0" . "10.0.10137.0" . "\0Next"' > $T/v.dll
is "version" "$(gc version $T/v.dll)" "10.0.10137.0"
is "version, none in the file" "$(gc version $T/a.exe)" "?"

# 2. The same results as the Python reference, where python3 works (not needed on a player's Mac)
if /usr/bin/python3 -I -c '' 2>/dev/null; then
  for f in $T/a.exe $T/far.exe $T/two.exe $T/none.exe $1; do
    is "reorder = mk_reorder.py (${f:t})" "$(gc reorder $f)" "$(/usr/bin/python3 -I $S/mk_reorder.py exe $f 2>&1)"
    is "t13 = mk_rules.py (${f:t})" "$(gc t13 $f | grep -v '^RULESET')" "$(/usr/bin/python3 -I $S/mk_rules.py $f T13 2>/dev/null | grep -v '^RULESET')"
  done
else print "note: python3 does not work here; comparison with the Python reference skipped"; fi

# 3. Files that cannot be used: one reason, never a range
print "no program" > $T/text.exe; head -c 600 $T/a.exe > $T/cut.exe; : > $T/empty.exe
is "text file" "$(gc range $T/text.exe)" "not a Windows program file, or damaged"
is "cut-off file" "$(gc range $T/cut.exe)" "not a Windows program file, or damaged"
is "empty file" "$(gc range $T/empty.exe)" "not a Windows program file, or damaged"
is "missing file" "$(gc range $T/nope.exe)" "cannot open the file: No such file or directory"

# 4. The launcher, on a Mac without the Xcode command line tools: DEVELOPER_DIR names a folder that does not exist, so
# /usr/bin/python3 fails as it does there (issue 30)
DEVELOPER_DIR=$T/no-tools /usr/bin/python3 -I -c '' 2>/dev/null; is "python3 fails without the tools" $(( $? != 0 )) 1
P=$T/prefix; G="$T/bottles/B/drive_c/Program Files (x86)/Steam/steamapps/common/AoE2DE"
mkdir -p $P/SoftFault-CrossOver.app/Contents $T/cx/Contents $T/shim $G "$T/bottles/B/drive_c/windows/system32"
cp $S/*.sh $S/*.pl $S/*.conf $S/rules.manifest $P/; sed -i '' 's#/usr/bin/osascript#: #' $P/run-aoe2.sh
for a in $P/SoftFault-CrossOver.app $T/cx; do /usr/libexec/PlistBuddy -c 'Add :CFBundleVersion string 26.3.0.1' $a/Contents/Info.plist >/dev/null; done
print 'built_for_cx 26.3.0.1' > $P/MANIFEST; cp $T/v.dll "$T/bottles/B/drive_c/windows/system32/ucrtbase.dll"
for t in pgrep ps; do print '#!/bin/zsh\nexit 1' > $T/shim/$t; chmod +x $T/shim/$t; done
run() { rm -rf $P/logs; env PATH=$T/shim:$PATH DEVELOPER_DIR=$T/no-tools CX_APP=$T/cx CX_BOTTLE_PATH=$T/bottles AOE2_BOTTLE=B AOE2_DRYRUN=1 zsh $P/run-aoe2.sh soft 2>&1; }
cp $T/a.exe $G/AoE2DE_s.exe; o=$(run)
has "no tools: start with the fixes" "$o" "mode soft, CrossOver 26.3.0.1"
has "no tools: range and both rules" "$o" ".text 0x140001000-0x140002800, reorder on, t13 on"
has "no tools: C runtime version in the log" "$(cat $P/logs/reports-*)" "ucrt: 10.0.10137.0"
cp $T/text.exe $G/AoE2DE_s.exe; o=$(run)
has "damaged game file: the reason" "$o" "looks damaged. In Steam, verify the game's files."
has "damaged game file: normal start" "$o" "mode stock"
has "damaged game file: the log says why" "$(cat $P/logs/reports-*)" "range: not read from"
if (( EUID )); then
  chmod 000 $G/AoE2DE_s.exe; o=$(run); chmod 644 $G/AoE2DE_s.exe
  has "no permission: the reason" "$o" "macOS does not let Trebuchet read"
fi
is "the player's scripts never call python3" "$(grep -lE '^[^#]*python3' $S/{run-aoe2,run-captureage,find-game,install}.sh)" ""

(( fail )) && { print "game_code_test: $fail failed, $pass passed"; exit 1; }
print "game_code_test: $pass passed"
