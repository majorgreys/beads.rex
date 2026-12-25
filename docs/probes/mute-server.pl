#!/usr/bin/perl
# Probe (throwaway): a TCP server that accepts connections and never answers, so a bd in server mode
# blocks while opening its database. Usage: perl mute-server.pl PORT
use strict;
use IO::Socket::INET;
my $s = IO::Socket::INET->new(LocalAddr => "127.0.0.1", LocalPort => $ARGV[0], Listen => 8, ReuseAddr => 1) or die $!;
my @keep;
while (my $c = $s->accept) { push @keep, $c }
