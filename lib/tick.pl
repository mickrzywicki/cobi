# Stands between tail and audit.jq: passes whole lines on, and after $ARGV[0] seconds without input writes a tick, so
# that audit.jq stops waiting for a process snapshot that will not come (the container is gone or paused).
# It is the only writer, so a tick never lands inside a line.
use strict;
use warnings;

$| = 1;
my $buf = '';
while (1) {
  my $read = '';
  vec($read, 0, 1) = 1;
  if (select($read, undef, undef, $ARGV[0])) {
    sysread(STDIN, $buf, 65536, length $buf) or last;
    print substr($buf, 0, rindex($buf, "\n") + 1, '');
  } else {
    print qq({"tick":true}\n);
  }
}
