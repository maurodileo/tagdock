package AudioInfo;
use strict;
use warnings;

my %formats = (
    mp3=>'MP3', m4a=>'M4A', aac=>'AAC', flac=>'FLAC', wav=>'WAV', wave=>'WAV',
    aif=>'AIFF', aiff=>'AIFF', aifc=>'AIFF-C', caf=>'CAF',
);

sub format {
    my ($path) = @_;
    my ($extension) = $path =~ /\.([a-z0-9]+)\z/i;
    return $formats{lc($extension // '')};
}

sub bitrate {
    my ($path) = @_;
    return undef unless $^O eq 'darwin' && !-l $path && -f $path;
    local $ENV{LC_ALL} = 'C';
    my $pid = open my $probe,'-|';
    return undef unless defined $pid;
    if (!$pid) {
        open STDERR,'>','/dev/null' or exit 1;
        exec('/usr/bin/afinfo',$path) or exit 1;
    }
    my $rate;
    while (my $line = <$probe>) {
        $rate = 0+$1 if $line =~ /^\s*bit rate:\s*(\d+(?:\.\d+)?)\s+bits per second\b/i;
    }
    return undef unless close $probe;
    return $rate && $rate > 0 ? int($rate / 1000 + 0.5) : undef;
}

1;
