#!/usr/bin/perl
use strict;
use DynaLoader;
my $path = shift or die "usage: MediaRemoteBridge.pl /path/to/MediaRemoteBridge.dylib\n";
my $lib = DynaLoader::dl_load_file($path, 0) or die "load failed: " . DynaLoader::dl_error() . "\n";
my $sym = DynaLoader::dl_find_symbol($lib, "inlet_mediaremote_stream") or die "symbol missing\n";
DynaLoader::dl_install_xsub("main::inlet_mediaremote_stream", $sym);
inlet_mediaremote_stream();
