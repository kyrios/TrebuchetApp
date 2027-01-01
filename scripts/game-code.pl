#!/usr/bin/perl -T
# game-code.pl: what run-aoe2.sh reads from the game's files before a start. Read-only.
#   game-code.pl range   <AoE2DE_s.exe>   "0x<start> 0x<end>" of the .text section
#   game-code.pl reorder <AoE2DE_s.exe>   export AOE_SUBST_PC/ORIG/NEW (same output as mk_reorder.py exe)
#   game-code.pl t13     <AoE2DE_s.exe>   AOE_SUBST_LIST=... or "WARN rule T13: <reason>", then RULESET <hash of this file>
#   game-code.pl version <file.dll>       its FileVersion, or "?"
# On an error: one line on stderr, nothing on stdout, exit 1.
#
# Perl, because players do not have python3: /usr/bin/python3 is only a stub until the Xcode command line tools are
# installed (issue 30). /usr/bin/perl is part of macOS; the MANIFEST gate's shasum is a Perl script too.
# mk_reorder.py and mk_rules.py explain both rules and stay the reference; test/game_code_test.sh compares the results.
use strict; use warnings;
use Digest::SHA ();

sub fail { print STDERR "$_[0]\n"; exit 1 }
sub slurp {
  my $p = shift;
  open(my $f, '<:raw', $p) or fail("cannot open the file: $!");
  local $/; my $d = <$f>;
  close($f) && defined $d or fail("cannot read the file: $!");   # close also reports an earlier read error
  return $d;
}
sub hx { sprintf '0x%x', $_[0] }
sub rel {   # 32-bit relative operand of an instruction that ends at $next
  my ($target, $next) = @_;
  my $d = $target - $next;
  fail('address out of range') if $d < -2**31 || $d >= 2**31;
  return pack 'l<', $d;
}

# Image base and sections of a 64-bit PE file. Works for a header of any length.
sub sections {
  my $d = shift;
  my $bad = 'not a Windows program file, or damaged';
  fail($bad) if length($$d) < 0x40 || substr($$d, 0, 2) ne 'MZ';
  my $pe = unpack 'V', substr($$d, 0x3c, 4);
  fail($bad) if $pe + 56 > length($$d) || substr($$d, $pe, 4) ne "PE\0\0";
  my ($n, $osz) = (unpack('v', substr($$d, $pe + 6, 2)), unpack('v', substr($$d, $pe + 20, 2)));
  my $base = unpack 'Q<', substr($$d, $pe + 48, 8);
  my $t = $pe + 24 + $osz;
  fail($bad) if $t + 40 * $n > length($$d);
  my @secs;
  for my $i (0 .. $n - 1) {
    my $h = substr($$d, $t + 40 * $i, 40);
    my ($name, $vs, $va, $rs, $raw) = unpack 'Z8 V4', $h;
    my $ch = unpack 'V', substr($h, 36, 4);
    push @secs, { name => $name, va => $base + $va, vs => $vs, raw => $raw, rs => $rs,
                  exe => $ch & 0x20000000, write => $ch & 0x80000000 };
  }
  return @secs;
}

sub range {
  my $d = slurp(shift);
  my ($s) = grep { $_->{name} eq '.text' } sections(\$d);
  fail('no .text section') if !$s;
  print hx($s->{va}), ' ', hx($s->{va} + $s->{vs}), "\n";
}

sub reorder {
  my $d = slurp(shift);
  my @secs = sections(\$d); my @hits;
  while ($d =~ /\x40\x53\x48\x83\xec\x20\xb9\x08\x00\x00\x00\xe8(.{4})\x48\x8b\x0d(.{4})\xba\x0e\x00\x00\x00\x0f\xb6\xd8\xe8(.{4})\x83\xf8\x01\x75\x0a\x84\xdb\x74\x06\x48\x83\xc4\x20\x5b\xc3\x32\xc0\x48\x83\xc4\x20\x5b\xc3/gs) {
    push @hits, [$-[0], map { unpack 'l<', $_ } $1, $2, $3];
  }
  fail('wrapper not found exactly once (' . @hits . ' matches)') if @hits != 1;
  my ($off, $dlc, $slot, $getter) = @{$hits[0]};
  my ($s) = grep { $_->{raw} <= $off && $off < $_->{raw} + $_->{rs} } @secs;
  fail('wrapper outside every section') if !$s;
  my $f = $s->{va} + $off - $s->{raw};
  $dlc += $f + 16; $slot += $f + 23; $getter += $f + 36;
  my $new = pack('H*', '53eb1bcccccc' . 'b908000000') . "\xe8" . rel($dlc, $f + 16)   # layout: mk_reorder.py build()
    . pack('H*', '84c00f95c00fb6c0' . '4883c4205bc3' . '4883ec20') . "\x48\x8b\x0d" . rel($slot, $f + 41)
    . pack('H*', '6a0e5a') . "\xe8" . rel($getter, $f + 49) . pack('H*', '83f80174d032c0ebdecc');
  my $orig = substr($d, $off, 59);
  fail('internal error: wrong layout') if length($new) != 59 || substr($orig, 6, 10) ne substr($new, 6, 10);
  print '# AoE2DE_s.exe sha256 ', Digest::SHA::sha256_hex($d), "\n";
  print 'export AOE_SUBST_PC=', hx($f), "\n";
  print 'export AOE_SUBST_ORIG=', unpack('H*', $orig), "\n";
  print 'export AOE_SUBST_NEW=', unpack('H*', $new), "\n";
}

sub t13 {
  my $d = slurp(shift);
  my @secs = sections(\$d); my @hits;
  for my $s (grep { $_->{exe} } @secs) {
    next if $s->{raw} >= length $d;
    my $blob = substr($d, $s->{raw}, $s->{rs} < $s->{vs} ? $s->{rs} : $s->{vs});
    while ($blob =~ /(\x48\x3b\x0d.{4}\x75\x10\x48\xc1\xc1\x10\x66\xf7\xc1\xff\xff\x75\x01\xc3\x48\xc1\xc9\x10\xe9.{4})/gs) {
      push @hits, [$s->{va} + $-[0], $1];
    }
  }
  my $why;
  if (@hits != 1) { $why = @hits . ' matches (need exactly 1)' }
  else {
    my ($va, $raw) = @{$hits[0]};
    my $cookie = $va + 7 + unpack('l<', substr($raw, 3, 4));
    my $report = $va + 30 + unpack('l<', substr($raw, 26, 4));
    my $in = sub { my ($addr, $s) = @_; $s->{va} <= $addr && $addr < $s->{va} + $s->{vs} };
    if (!grep { $_->{write} && !$_->{exe} && $in->($cookie, $_) } @secs) { $why = 'cookie operand is not in a writable data section' }
    elsif (!grep { $_->{exe} && $in->($report, $_) } @secs) { $why = 'failure branch does not lead into code' }
    else {
      my $new = substr($raw, 0, 9) . pack('H*', '48c1c930' . '6685c9' . '6690') . substr($raw, 18, 3);   # why it is equal: mk_rules.py
      print 'AOE_SUBST_LIST=', hx($va), ':', unpack('H*', substr($raw, 0, 21)), ':', unpack('H*', $new), "\n";
    }
  }
  print "WARN rule T13: $why -> running stock for this rule\n" if $why;
  print 'RULESET ', substr(Digest::SHA::sha256_hex(slurp($0)), 0, 16), "\n";
}

sub version {   # the version resource is UTF-16LE text: "FileVersion", padding, "10.0...."
  my $d = slurp(shift);
  my $key = join '', map { "$_\0" } split //, 'FileVersion';
  my $v = $d =~ /\Q$key\E(?:[^0-9A-Za-z_]\0)+([0-9]\0(?:[0-9.]\0)+)/s ? $1 : '?';
  $v =~ tr/\0//d;
  print "$v\n";
}

my %cmd = (range => \&range, reorder => \&reorder, t13 => \&t13, version => \&version);
my $run = $cmd{$ARGV[0] // ''};
fail('usage: game-code.pl range|reorder|t13|version <file>') if !$run || @ARGV != 2;
$run->($ARGV[1]);
