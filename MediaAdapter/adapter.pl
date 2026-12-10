#!/usr/bin/perl
# Loads NotchShelfMediaAdapter.dylib into the Apple-signed perl interpreter and
# hands control to it. See adapter.m for the protocol.
use strict;
use warnings;
use DynaLoader;

my $path = shift @ARGV or die "usage: adapter.pl /path/to/NotchShelfMediaAdapter.dylib\n";
my $handle = DynaLoader::dl_load_file($path, 0) or die "load failed: " . DynaLoader::dl_error() . "\n";
my $symbol = DynaLoader::dl_find_symbol($handle, "notchshelf_adapter_main")
    or die "symbol not found: " . DynaLoader::dl_error() . "\n";
my $entry = DynaLoader::dl_install_xsub("main::notchshelf_adapter_main", $symbol);
&$entry();
