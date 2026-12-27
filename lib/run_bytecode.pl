#!perl
# run_bytecode.pl <begin-file> <perl> [switches] <test.plc>
#
# Runs the bytecode of a core test for the template.pl of BC-COMPILED.
# Prints the output of its BEGIN blocks at compile-time first, which
# B::Bytecode left in <begin-file>. But not the TAP lines which the
# bytecode prints again: a BEGIN block with a require is run again when
# the bytecode is loaded, as BEGIN { require './test.pl'; plan(tests => 5) }
# Exits as the bytecode did, or with its signal.
use strict;
use warnings;

my $begin_file = shift;
my $pid = open my $fh, '-|';
die "fork: $!" unless defined $pid;
if ( !$pid ) {
  open STDERR, '>&', \*STDOUT or die "dup: $!";
  exec @ARGV or die "exec @ARGV: $!";
}
my $out = do { local $/; <$fh> };
close $fh;
my $status = $?;
$out = '' unless defined $out;

if ( open my $bfh, '<', $begin_file ) {
  my %again;
  $again{$_}++ for split /\n/, $out;
  while ( my $line = <$bfh> ) {
    ( my $l = $line ) =~ s/\n\z//;
    next if $l =~ /^(?:1\.\.|ok\b|not ok\b)/ and $again{$l};
    print $line;
  }
  close $bfh;
}
print $out;

if ( my $sig = $status & 127 ) {
  $| = 1;
  $SIG{$_} = 'DEFAULT' for keys %SIG;
  kill $sig, $$;
  sleep 1;
}
exit( $status >> 8 );
