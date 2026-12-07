package Updater;
use strict;
use warnings;
use utf8;
use Digest::SHA;
use File::Basename qw(dirname);
use File::Path qw(remove_tree);
use File::Temp qw(tempdir);
use JSON::PP;
use POSIX ();

my $latest = 'https://api.github.com/repos/maurodileo/tagdock/releases/latest';
my $releases = 'https://github.com/maurodileo/tagdock/releases';

sub app_version {
    my ($path) = @_;
    for my $plist ("$path/../Info.plist", "$path/../assets/Info.plist") {
        next unless open my $fh,'<:raw',$plist;
        local $/;
        my $data = <$fh> // '';
        return $1 if $data =~ m{<key>CFBundleShortVersionString</key>\s*<string>(\d+\.\d+\.\d+)</string>};
    }
    return '';
}

sub newer {
    my ($installed,$candidate) = @_;
    return 0 unless $installed =~ /\A\d{1,6}\.\d{1,6}\.\d{1,6}\z/ && $candidate =~ /\A\d{1,6}\.\d{1,6}\.\d{1,6}\z/;
    my @installed = split /\./,$installed;
    my @candidate = split /\./,$candidate;
    for my $i (0..2) {
        return $candidate[$i] > $installed[$i] if $candidate[$i] != $installed[$i];
    }
    return 0;
}

sub release_info {
    my ($data,$installed) = @_;
    return undef unless ref($data) eq 'HASH' && !$data->{draft} && !$data->{prerelease};
    my ($tag,$version) = ($data->{tag_name} // '') =~ /\A(v(\d{1,6}\.\d{1,6}\.\d{1,6}))\z/;
    return undef unless defined($version) && newer($installed,$version);
    my $name = "TagDock-$tag-macOS-arm64.zip";
    my $download = "$releases/download/$tag/$name";
    my $asset = ref($data->{assets}) eq 'ARRAY' && (
        grep { ref($_) eq 'HASH' && ($_->{name}//'') eq $name && ($_->{browser_download_url}//'') eq $download } @{$data->{assets}}
    )[0];
    my $digest = $asset ? ($asset->{digest} // '') : '';
    return {version=>$version, download=>$download, digest=>$digest =~ /\Asha256:([a-f0-9]{64})\z/i ? lc($1) : undef};
}

sub curl {
    return ('/usr/bin/curl','-q','--fail','--silent','--show-error','--location',
        '--proto','=https','--proto-redir','=https','--connect-timeout','5','--user-agent','TagDock',
        '--max-filesize','67108864',@_);
}

sub check {
    my ($version) = @_;
    open my $reply,'-|',curl('--max-time','8','--header','Accept: application/vnd.github+json',$latest)
        or return undef;
    local $/;
    my $body = <$reply>;
    return undef unless close($reply) && defined $body;
    my $data = eval { JSON::PP->new->utf8->decode($body) };
    return release_info($data,$version);
}

sub arm64_bundle {
    my ($app) = @_;
    open my $executable,'<:raw',"$app/Contents/MacOS/Tagdock" or return 0;
    my $header;
    return !-l "$app/Contents/MacOS/Tagdock" && -x "$app/Contents/MacOS/Tagdock" &&
        (read($executable,$header,8) // 0) == 8 &&
        $header eq pack('V2',0xfeedfacf,0x0100000c);
}

sub install {
    my ($app,$release,$socket,$listener) = @_;
    die 'Lege TagDock zuerst in einen beschreibbaren Programme-Ordner.' unless
        $^O eq 'darwin' && $app =~ m{/[^/]+[.]app\z} &&
        $app !~ m{/AppTranslocation/} && -d $app && !-l $app && -w dirname($app);
    die 'Dieser Release kann nur manuell installiert werden.' unless defined $release->{digest};
    my $stage = tempdir('.tagdock-update-XXXXXX',DIR=>dirname($app),CLEANUP=>0);
    my $zip = "$stage/update.zip";
    my $next = "$stage/Tagdock.app";
    my $old = "$stage/Previous-TagDock.app";
    my ($helper_read,$helper_write);
    my $ok = eval {
        system(curl('--max-time','60','--output',$zip,$release->{download})) == 0 or
            die 'Das Update konnte nicht heruntergeladen werden.';
        open my $package,'<:raw',$zip or die 'Das Update konnte nicht geöffnet werden.';
        die 'Die Prüfsumme des Updates stimmt nicht.' unless Digest::SHA->new(256)->addfile($package)->hexdigest eq $release->{digest};
        close $package;
        system('/usr/bin/ditto','-x','-k',$zip,$stage) == 0 or die 'Das Update konnte nicht entpackt werden.';
        die 'Die neue App konnte nicht verifiziert werden.' unless !-l $next && -d $next && arm64_bundle($next) &&
            app_version("$next/Contents/Resources") eq $release->{version} &&
            system('/usr/bin/codesign','--verify','--deep','-R=identifier "app.tagdock.native"',$next) == 0;
        my $current = app_version("$app/Contents/Resources");
        die 'Die installierte Version hat sich geändert.' unless newer($current,$release->{version});

        pipe($helper_read,$helper_write) or die 'TagDock konnte den Neustart nicht vorbereiten.';
        my $app_pid = getppid();
        my $child = fork();
        die 'TagDock konnte den Neustart nicht vorbereiten.' unless defined $child;
        if (!$child) {
            close $helper_write;
            close $socket;
            close $listener;
            open STDIN,'<','/dev/null';
            open STDOUT,'>','/dev/null';
            open STDERR,'>','/dev/null';
            my $restart = <$helper_read>;
            close $helper_read;
            if (defined $restart && $restart eq "restart\n") {
                for (1..40) {
                    last unless kill 0,$app_pid;
                    select undef,undef,undef,0.25;
                }
                system('/usr/bin/open','-n',$app);
            }
            POSIX::_exit(0);
        }
        close $helper_read;
        rename($app,$old) or die 'Die installierte App konnte nicht verschoben werden.';
        unless (rename($next,$app)) {
            rename($old,$app) or die "Das Original liegt in $old";
            die 'Die neue App konnte nicht eingesetzt werden.';
        }
        1;
    };
    unless ($ok) {
        my $error = $@;
        close $helper_write if defined $helper_write;
        remove_tree($stage) unless -e $old;
        die $error;
    }
    unlink $zip;
    unlink "$stage/TagDock-MCP-Setup.md", "$stage/TagDock-MCP-Setup.de.md";
    return $helper_write;
}

1;
