package McpSetup;
use strict;
use warnings;
use utf8;
use Fcntl qw(O_CREAT O_RDWR LOCK_EX);
use File::Path qw(make_path);
use File::Temp qw(tempfile);
use JSON::PP;

sub register {
    my ($config_dir,$script,$folder) = @_;
    make_path($config_dir,{mode=>0700});
    die 'Der ChatGPT-Konfigurationsordner ist verknüpft.' if -l $config_dir;
    my $path = "$config_dir/config.toml";
    my $lock = "$config_dir/.tagdock-setup.lock";
    sysopen(my $guard,$lock,O_CREAT|O_RDWR,0600) or die 'Einrichtung konnte nicht gesperrt werden.';
    flock($guard,LOCK_EX) or die 'Einrichtung konnte nicht gesperrt werden.';
    die 'Die ChatGPT-Konfiguration ist verknüpft.' if -l $path;

    my ($original,@before) = ('');
    if (-e $path) {
        die 'Die ChatGPT-Konfiguration ist keine reguläre Datei.' unless -f $path;
        open my $current,'<:raw',$path or die 'ChatGPT-Konfiguration konnte nicht gelesen werden.';
        @before = stat $current;
        local $/;
        $original = <$current> // '';
    }
    my $json = JSON::PP->new->utf8->canonical;
    my $entry = "[mcp_servers.tagdock]\n" .
        "command = \"/usr/bin/perl\"\n" .
        "args = " . $json->encode([$script,$folder]) . "\n" .
        "tool_timeout_sec = 180\ndefault_tools_approval_mode = \"writes\"\n";
    return {} if length($original) >= length($entry) && substr($original,-length($entry)) eq $entry;
    die 'In ChatGPT ist schon ein TagDock-Eintrag vorhanden. Entferne ihn dort, um den Ordner neu zu verbinden.'
        if $original =~ /mcp_servers/ && $original =~ /\btagdock\b/i;
    die 'Die ChatGPT-Konfiguration enthält einen gemeinsamen MCP-Block, den TagDock nicht automatisch ergänzen kann.'
        if $original =~ /^\s*(?:mcp_servers|"mcp_servers"|'mcp_servers')\s*=/m;

    my ($out,$temp) = tempfile('.tagdock-config-XXXXXX',DIR=>$config_dir,UNLINK=>1);
    binmode $out;
    print {$out} $original, (length($original)? "\n\n":''), $entry or die 'ChatGPT-Konfiguration konnte nicht geschrieben werden.';
    close $out or die 'ChatGPT-Konfiguration konnte nicht abgeschlossen werden.';

    my $backup;
    if (@before) {
        my ($copy,$name) = tempfile('config.toml.tagdock-backup-XXXXXX',DIR=>$config_dir,UNLINK=>0);
        $backup = $name;
        binmode $copy;
        print {$copy} $original or die 'Die Konfiguration konnte nicht gesichert werden.';
        close $copy or die 'Die Sicherung konnte nicht abgeschlossen werden.';
    }
    my @now = lstat $path;
    die 'ChatGPT hat die Konfiguration gleichzeitig geändert. Bitte versuche es nochmals.'
        if @now != @before || grep { $now[$_] != $before[$_] } (@before ? (0,1,7,9,10) : ());
    rename($temp,$path) or die 'ChatGPT-Konfiguration konnte nicht ersetzt werden.';
    return {backup=>$backup};
}
1;
