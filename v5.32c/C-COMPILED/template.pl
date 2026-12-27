#!perl

use strict;
use warnings;

use TAP::Harness ();
use IO::Scalar;
use Cwd;
use File::Basename;
use Test::More;
use Config;

BEGIN {
  use FindBin;
  # t/CORE/v5.32c/C-COMPILED/op/bla.t => t/CORE/lib
  unshift @INC, ".", $FindBin::Bin . "/../../../lib";
  warnings->unimport('types') if $^V =~ /c$/;
}

use KnownErrors qw/check_todo/;

if ( $0 =~ m{/template\.pl$} ) {
  plan q{skip_all} => "This program is not designed to be called directly";
  exit;
}

# The links in CC-COMPILED test B::CC -O2 with this template, the links in
# BC-COMPILED B::Bytecode with the ByteLoader, with the known errors of
# their directory.
my $backend = $0 =~ m{/CC-COMPILED/} ? 'CC' : $0 =~ m{/BC-COMPILED/} ? 'Bytecode' : 'C';
my @optimizations = $ENV{'BC_TEST_OPTIMIZATIONS'}
  || ( $backend eq 'CC' ? '-O2' : $backend eq 'Bytecode' ? '-H' : '-O3,-fno-fold' );
$optimizations[0] .= ',-v'        if $ENV{VERBOSE};
$optimizations[0] .= ',-fwalkall' if $ENV{BC_WALK} and $backend ne 'Bytecode';

# Setup file_to_test to be the file we actually want to test.
my ( $file_to_test, $path ) = fileparse($0);
my ( $before, $after ) = split( 'C-COMPILED/', $path );
my $short_path = $path;
$short_path =~ s{^.*C-COMPILED/+}{};
$short_path = '../lib/' if $short_path eq 'lib/';
$file_to_test = $short_path . $file_to_test;

# The file that tracks acceptable failures in the compiled unit tests.
my $known_errors_file = "known_errors" . ($^V =~ /c$/ ? "_cperl.txt" : ".txt");
my $errors = KnownErrors->new( file_to_test => $file_to_test );

# The relative path our symlinks will point to.
my $base_dir = dirname($path);

chdir "$FindBin::Bin/.." or die $!;

my $current_t_file   = $file_to_test;
my $todo_description = '';

my $type = $errors->get_current_error_type();
$todo_description = $errors->{todo_description} if $type;

# Skip this test all together if $type is SKIP or COMPAT
if ( $type eq 'COMPAT' || $type eq 'SKIP' ) {
  plan skip_all => $todo_description;
}

# need to run CORE test suite in t
chdir "$FindBin::Bin/../../t" or die "Cannot chdir to t directory: $!";
# core tests call ./perl, as in a perl build directory (op/magic.t pipes into it)
symlink $^X, "perl" unless -e "perl";
# re/uniprops*.t run ../lib/unicore/TestProp.pl, which mktables generates in a
# cperl build: 9.6MB, kept compressed (Unicode 13.0, cperl 7ad258c286).
if ( $file_to_test =~ m{^re/uniprops} and !-s "../lib/unicore/TestProp.pl"
     and -s "../lib/unicore/TestProp.pl.gz" )
{
  require IO::Uncompress::Gunzip;
  IO::Uncompress::Gunzip::gunzip( "../lib/unicore/TestProp.pl.gz" => "../lib/unicore/TestProp.pl.$$" )
    or die "gunzip TestProp.pl.gz failed";
  # another uniprops test may run in parallel
  rename "../lib/unicore/TestProp.pl.$$", "../lib/unicore/TestProp.pl";
}

plan tests => 3 + 9 * scalar @optimizations;

ok( !-z $file_to_test, "orig ../t/$file_to_test exists" );
open( my $fh, '<', $file_to_test ) or die("Can't open $file_to_test");
my $taint = <$fh>;
close $fh;
$taint = ( ( $taint =~ m/\s\-w?T/ ) ? '-T' : '' );
pass( $taint ? "Taint mode!" : "Not in taint mode" );

# other names with CC: the backends may test the same file in parallel
my $suffix = $backend eq 'CC' ? '_cc' : $backend eq 'Bytecode' ? '_bc' : '';
( my $c_file   = $file_to_test ) =~ s/\.t$/$suffix.c/;
( my $bin_file = $file_to_test ) =~ s/\.t$/$suffix.bin/;
# the bytecode is run as it is, by the same perl
if ( $backend eq 'Bytecode' ) {
  ( $c_file = $file_to_test ) =~ s/\.t$/$suffix.plc/;
  $bin_file = $c_file;
}
unlink $bin_file, $c_file;

my $PERL = $^X =~ m/\s/ ? qq{"$^X"} : $^X;
# cwd is t/CORE/v5.32c/t
my $blib = ( grep { m{blib/} } @INC ) ? '-I../../../../blib/arch -I../../../../blib/lib' : '';

my $check = `$PERL -c $taint -I. '$file_to_test' 2>&1`;
# A test which skips itself in BEGIN does this when it is compiled, its
# binary prints nothing: no threads, no XS::APItest, miniperl only, ...
if ( $check =~ /^1\.\.0\s*#\s*skip\b(.*)$/mi ) {
  ( my $why = $1 ) =~ s/^\s+//;
  SKIP: { skip( "the test skips itself: $why", 1 + 9 * scalar @optimizations ); }
  exit;
}
like( $check, qr/syntax OK/, "$PERL -c $taint -I. $file_to_test" );

$ENV{HARNESS_NOTTY} = 1;

my %SIGNALS = qw( 11 SEGV 6 SIGABRT 1 SIGHUP 13 SIGPIPE);
$SIGNALS{0} = '';

foreach my $optimization (@optimizations) {
  TODO: SKIP: {
    local $TODO;

    $errors->{to_skip} = 9;

    # Generate the C code at $optimization level
    # What the test prints in BEGIN it prints when it is compiled, e.g.
    # its plan. This is the first part of its output. Without -q, which
    # keeps the output of BEGIN in $O::BEGIN_output.
    my $cmd = "$PERL $blib $taint -MO=$backend,$optimization,-o$c_file $file_to_test 2>$c_file.err";

    diag '$ '.getcwd() if $ENV{VERBOSE};
    diag $cmd if $ENV{VERBOSE};
    my $begin_output = `$cmd`;
    my $BC_output = '';
    if ( open my $efh, '<', "$c_file.err" ) {
      local $/;
      $BC_output = <$efh>;
      close $efh;
    }
    unlink "$c_file.err";
    note $BC_output if $BC_output;
    unlink "$bin_file.begin";
    if ( length $begin_output ) {
      open my $bfh, '>', "$bin_file.begin" or die "$bin_file.begin: $!";
      print $bfh $begin_output;
      close $bfh;
    }

    unless ( $errors->check_todo( -e $c_file && !-z _, 
                                  "$c_file is generated ($optimization)", 'BC' ) ) {
      unlink $c_file unless $ENV{BC_DEVEL};
      unlink "$bin_file.begin";
      skip( "Can't test further due to failure to create a c file.", $errors->{to_skip} );
    }

    # gcc the c code.
    my $harness_opts = '';
    $harness_opts = '-Wall' if $ENV{VERBOSE} && $ENV{WARNINGS};
    $harness_opts .= $ENV{VERBOSE} ? '' : ' -q';
    # cc_runtime.h of an uninstalled B::CC
    $harness_opts .= " -I$FindBin::Bin/../../../../.." if $backend eq 'CC';
    $cmd = "$PERL $FindBin::Bin/../../../../../script/cc_harness $harness_opts $c_file -o $bin_file 2>&1";
    diag $cmd if $ENV{VERBOSE};
    my $compile_output = $backend eq 'Bytecode' ? '' : `$cmd`;
    note $compile_output if $compile_output;

    # Validate compiles
    unless ( $errors->check_todo( $backend eq 'Bytecode' ? -s $bin_file : -x $bin_file,
                                  "$bin_file is compiled and ready to run.", 'GCC' ) ) {
      unlink $c_file, $bin_file unless $ENV{BC_DEVEL};
      unlink "$bin_file.begin";
      skip( "Can't test further due to failure to create a binary file.", $errors->{to_skip} );
    }

    # Parse through TAP::Harness
    my $out    = '';
    my $out_fh = new IO::Scalar \$out;

    my %args = (
      verbosity => 1,
      lib       => [],
      merge     => 1,
      stdout    => $out_fh,
      # the output of BEGIN from the compilation first, then the binary
      exec      => $backend eq 'Bytecode'
        ? [ $^X, "$FindBin::Bin/../../../lib/run_bytecode.pl", "$bin_file.begin",
            $^X, ( split ' ', $blib ), ( $taint ? $taint : () ) ]
        : [ 'sh', '-c', 'cat "$1.begin" 2>/dev/null; exec "./$1"', 'sh' ],
      );
    my $harness = TAP::Harness->new( \%args );
    my $res     = $harness->runtests($bin_file);
    close $out_fh;

    my $parser = $res->{parser_for}->{$bin_file};
    $errors->check_todo( $parser, "Output parsed by TAP::Harness" ) or do {
      skip "Cannot parse TAP output", $errors->{to_skip};
    };

    my $signal = $res->{wait} % 256;
    my $sig_name = $SIGNALS{$signal} || '';

    unless ( $errors->check_todo( $signal == 0, 
                                  "Exit signal is $signal $sig_name", 'SIG' ) ) {
      note $out if $out;
      skip( "Test failures irrelevant if exits premature with $sig_name", $errors->{to_skip} );
    }

    unless ( $errors->check_todo( $parser->{is_good_plan}, 
                                  "Plan was valid", 'PLAN' ) ) {
      note $out if $out;
      skip( "TAP parse is unpredictable when plan is invalid", $errors->{to_skip} );
    }

    my $tests_ok = $errors->check_todo( $parser->{exit} == 0, 
                                        "Exit code is $parser->{exit}", "EXIT" );
    $tests_ok = $errors->check_todo( !scalar @{ $parser->{failed} }, 
                                     "Test results:", 'TESTS' ) && $tests_ok;
    print "    $_\n" foreach ( split( "\n", $out ) );

    unless ($tests_ok) {
      note( "Failed tests: " . join( ", ", @{ $parser->{failed} } ) );
      skip "tests are failing", $errors->{to_skip};
    }

    $errors->check_todo( !scalar @{ $parser->{parse_errors} }, "Tests are in sequence", 'SEQ' )
      or do {
        note explain $parser->{parse_errors};
        skip "tests are not in sequence", $errors->{to_skip};
    };

    $errors->check_todo( !scalar @{ $parser->{todo_passed} }, "No TODO tests passed", 'TODO' )
      or note( "TODO Passed: " . join( ", ", @{ $parser->{todo_passed} } ) );
  }
}
unlink $bin_file, $c_file unless $ENV{BC_DEVEL};
unlink "$bin_file.begin";

exit;
