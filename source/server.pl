#!/usr/bin/perl
use strict;
use warnings;
use utf8;
use FindBin;
use lib $FindBin::Bin;
use Tags;
use Updater;
use AudioInfo;
use Cleanup;
use McpSetup;
use File::Spec;
use POSIX qw(strftime WNOHANG);
use File::Temp qw(tempdir);
my $cleanup;
use IO::Socket::INET;
use File::Find;
use File::Basename qw(basename dirname);
use File::Path qw(make_path);
use File::Temp qw(tempfile);
use Cwd qw(abs_path);
use JSON::PP;
use Encode qw(decode encode);
use MIME::Base64 qw(decode_base64);
$SIG{PIPE} = 'IGNORE';
my $json = JSON::PP->new->utf8;
open my $random, '<:raw', '/dev/urandom' or die $!;
read($random,my $bytes,24) == 24 or die $!;
close $random;
my $token = unpack('H*',$bytes);
my $listener = IO::Socket::INET->new(LocalAddr=>'127.0.0.1',LocalPort=>0,Listen=>16,ReuseAddr=>1) or die $!;
my $host = '127.0.0.1:'.$listener->sockport;
my $origin = "http://$host";
my $address = "$origin/$token/";
my $directory = '';
my (@files, @warnings);
my $scan = 0;
my $preferences_dir = $^O eq 'darwin' && $ENV{HOME} ? "$ENV{HOME}/Library/Application Support/Tagdock" : '';
my $can_setup_mcp = $^O eq 'darwin' && $ENV{HOME} &&
    $FindBin::Bin =~ m{[.]app/Contents/Resources\z} &&
    $FindBin::Bin !~ m{/(?:AppTranslocation|Volumes)/};
my $preferences = {};
if (length($preferences_dir) && open(my $saved,'<:raw',"$preferences_dir/preferences.json")) {
    local $/;
    my $loaded = eval { $json->decode(<$saved>) };
    $preferences = $loaded if ref($loaded) eq 'HASH';
}
my $version = Updater::app_version($FindBin::Bin);
my $app_path = $^O eq 'darwin' && $FindBin::Bin =~ m{[.]app/Contents/Resources\z}
    ? dirname(dirname($FindBin::Bin)) : undef;
print "$address\n";
STDOUT->flush;
if ($^O eq 'darwin' && !$ENV{TAGDOCK_NO_OPEN}) {
    warn "Browser konnte nicht geöffnet werden. Öffne die oben angezeigte Adresse.\n" if system('/usr/bin/open',$address) != 0;
}

sub response {
    my ($sock,$code,$type,$body) = @_;
    my %status = (200=>'OK',400=>'Bad Request',403=>'Forbidden',404=>'Not Found',500=>'Error');
    print {$sock} "HTTP/1.1 $code $status{$code}\r\nContent-Type: $type\r\nContent-Length: ".length($body)."\r\nConnection: close\r\nCache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\nX-Frame-Options: DENY\r\nReferrer-Policy: no-referrer\r\nContent-Security-Policy: default-src 'self'; img-src 'self' data: blob:; frame-ancestors 'none'; base-uri 'none'; object-src 'none'; style-src 'self' 'unsafe-inline'\r\n\r\n",$body;
}

sub choose_folder {
    die 'Der Finder-Dialog ist unter macOS verfügbar.' unless $^O eq 'darwin';
    open my $picker,'-|','/usr/bin/osascript','-e','POSIX path of (choose folder with prompt "Musikordner auswählen")' or die $!;
    local $/;
    my $path = <$picker>;
    close $picker;
    return '' unless defined $path;
    $path =~ s/\n\z//;
    return $path;
}

sub start_scan {
    my ($path,$recursive) = @_;
    my $root = abs_path($path);
    die 'Ordner konnte nicht geöffnet werden.' unless defined $root && -d $root && -r $root && -x $root;
    my @found;
    my @problems;
    if ($recursive) {
        local $SIG{__WARN__} = sub { push @problems, decode('UTF-8',$_[0]) if @problems < 10; };
        find({ no_chdir=>1, wanted=>sub {
            my $path = $File::Find::name;
            if (-d $path && $path ne $root && -f "$path/.tagdock-backup") { $File::Find::prune=1; return; }
            push @found,$path if AudioInfo::format($path) && !-l $path && -f $path;
        } }, $root);
    } else {
        opendir my $dh,$root or die "Ordner konnte nicht geöffnet werden: $!";
        for my $name (readdir $dh) {
            my $path = "$root/$name";
            push @found,$path if AudioInfo::format($name) && !-l $path && -f $path;
        }
        closedir $dh;
    }
    @files = sort { lc($a) cmp lc($b) || $a cmp $b } @found;
    @warnings = @problems;
    $directory = $root;
    $scan++;
    return { folder=>decode('UTF-8',$root), total=>scalar(@files), scan=>$scan, warnings=>\@warnings };
}

# Darwin file flags are absent from Perl's portable stat tuple.
sub mac_flags {
    my %flags;
    return \%flags unless $^O eq 'darwin' && @_;
    my %paths=map { ($_=>1,dirname($_)=>1) } @_;
    if (open my $stat,'-|','/usr/bin/stat','-f','%Ud:%Ui:%Uf',keys %paths) {
        while (<$stat>) {
            $flags{"$1:$2"}=$3 if /\A(\d+):(\d+):(\d+)\s*\z/;
        }
        close $stat;
    }
    return \%flags;
}

sub lock_reason {
    my ($path,$fh,$tag,$flags,$allow_v22)=@_;
    my @file=stat $fh;
    my $parent=dirname($path);
    my @parent=stat $parent;
    my @reasons;
    for my $obj (['Datei',@file[0,1]],['Ordner',@parent[0,1]]) {
        my ($name,$dev,$ino)=@$obj;
        next unless defined $ino;
        my $bits=$flags->{"$dev:$ino"} // 0;
        if ($bits & 2) {
            push @reasons,"$name im Finder gesperrt. Objekt auswählen, ⌘I drücken und unter «Allgemein» das Häkchen bei «Geschützt» entfernen.";
        } elsif ($bits & 0x60004) {
            push @reasons,"$name durch Dateisystem-Flags geschützt. Eine unabhängige, beschreibbare Kopie verwenden oder die Freigabe mit der Administration klären.";
        }
    }
    push @reasons,'Keine Schreibberechtigung für die Datei. Im Finder unter ⌘I → «Teilen & Zugriffsrechte» für deinen Benutzer «Lesen & Schreiben» prüfen.' unless -w $path && ($file[2]&0222);
    push @reasons,'Der übergeordnete Ordner erlaubt das Ersetzen der Datei nicht. Seine Zugriffsrechte im Finder prüfen oder eine Kopie in einem beschreibbaren Ordner öffnen.' unless @parent && -w $parent && -x $parent && ($parent[2]&0222);
    push @reasons,'Mehrere Hardlinks verweisen auf diese Datei. Eine eigenständige Kopie anlegen und die Kopie bearbeiten.' if $file[3]>1;
    push @reasons,'ID3v2.2: Tagdock liest diese ältere Tag-Version. Zum Bearbeiten eine Kopie mit einem Tag-Editor als ID3v2.3 oder ID3v2.4 speichern und die Serato-Daten der Kopie prüfen.' if $tag->{major}==2 && !$allow_v22;
    push @reasons,sprintf('Besondere ID3-Header-Flags (0x%02X). Tagdock schützt diese Tag-Struktur. Zur Bearbeitung die Tags einer Kopie neu schreiben und anschliessend prüfen.',$tag->{flags}) if $tag->{flags};
    push @reasons,'Besondere ID3-Revision oder signierter Tag. Tagdock schützt diese Struktur. Das Original aufbewahren und eine Kopie in einem passenden Tag-Editor prüfen.' if $tag->{revision} || grep {$_->[0] eq 'SIGN'} @{$tag->{frames}};
    return join("\n",@reasons);
}

sub file_details {
    my ($id,$details,$flags) = @_;
    my $path = $files[$id];
    my $row = { id=>$id, file=>decode('UTF-8',basename($path)), path=>decode('UTF-8',$path),
        values=>{}, cover=>0, hasImage=>0, readOnly=>1, extra=>[], fileFormat=>AudioInfo::format($path) };
    if ($row->{fileFormat} ne 'MP3') {
        $row->{lockReason} = 'Für dieses Format zeigt TagDock Dateiformat und Datenrate an. Die Tag-Bearbeitung ist für MP3 verfügbar.';
        return ($row,undef,undef);
    }
    my ($mime,$image);
    eval {
        die 'Verknüpfte Dateien können nicht bearbeitet werden.' if -l $path;
        open my $fh,'<:raw',$path or die "Datei konnte nicht gelesen werden: $!";
        my $stamp=Cleanup::stamp($fh);
        my $tag = Tags::read_tag($fh);
        if ($details) {
            $row->{inventory}=Cleanup::inventory($tag);
            $row->{stamp}=$stamp;
            $row->{protectedFile}=$tag->{revision} || (grep {$_->[0] eq 'SIGN'} @{$tag->{frames}}) ? 1:0;
        }
        my $result;
        ($result,$mime,$image) = Tags::describe($tag,$details);
        $row->{$_} = $result->{$_} for keys %$result;
        if ($details) {
            $flags //= mac_flags($path);
            $row->{lockReason}=lock_reason($path,$fh,$tag,$flags);
            $row->{upgradeAvailable}=$tag->{major} == 2 && !lock_reason($path,$fh,$tag,$flags,1) ? 1 : 0;
        }
        $row->{readOnly}=1 if $row->{lockReason};
        1;
    } or do {
        $row->{error}=clean_error($@);
        $row->{readOnly}=1;
        $row->{lockReason}=$row->{error}.' Datei und Leserechte im Finder prüfen. Bei einem Tag-Fehler eine Kopie in einem Tag-Editor prüfen.';
    };
    return ($row,$mime,$image);
}

sub clean_error {
    my ($error) = @_;
    $error =~ s/ at \S+ line \d+.*//s;
    $error =~ s/\s+\z//;
    return $error || 'Unbekannter Fehler.';
}

sub file_id {
    my ($data) = @_;
    my $id = $data->{id};
    die 'Die Dateiauswahl ist nicht mehr aktuell.' unless ($data->{scan}//'') eq "$scan"
        && defined $id && $id =~ /\A[0-9]+\z/ && $id < @files;
    return 0+$id;
}

my $release_check_pid;
sub route {
    my ($sock,$method,$path,$data) = @_;
    if ($method eq 'GET' && $path =~ /\A(?:index\.html|app\.js|i18n\.js|style\.css)?\z/) {
        $path ||= 'index.html';
        my %type = ('index.html'=>'text/html','app.js'=>'text/javascript','i18n.js'=>'text/javascript','style.css'=>'text/css');
        open my $asset,'<:raw',"$FindBin::Bin/$path" or die $!;
        local $/;
        response($sock,200,$type{$path}.'; charset=utf-8',<$asset>);
        return;
    }
    if ($method eq 'GET' && $path =~ m{\Acover/([0-9]+)/([0-9]+)(?:/[0-9]+)?\z}) {
        my $id = file_id({scan=>$1,id=>$2});
        my (undef,$mime,$image) = file_details($id,0);
        response($sock,defined $image ? 200 : 404,$mime // 'text/plain',$image // '');
        return;
    }
    die 'Unbekannte Anfrage.' unless $method eq 'POST';
    my $result;
    if ($path eq 'config') {
        $result = { version=>$version, systemLanguage=>$ENV{TAGDOCK_SYSTEM_LANGUAGE}, canCheckUpdates=>defined($app_path) ? 1 : 0, gridIds=>\@Tags::GRID_IDS, fields=>[map { [$_->[0],$_->[1]] } @Tags::FIELDS], preferences=>$preferences, canSetupMcp=>$can_setup_mcp ? 1 : 0, canChoose=>$^O eq 'darwin' ? 1 : 0,
            current=>($scan ? { folder=>decode('UTF-8',$directory), total=>scalar(@files), scan=>$scan, warnings=>\@warnings } : undef) };
    } elsif ($path eq 'update-check') {
        return response($sock,200,'application/json; charset=utf-8','{}') unless defined $app_path && !$release_check_pid;
        my $child = fork();
        return response($sock,200,'application/json; charset=utf-8','{}') unless defined $child;
        if ($child) {
            $release_check_pid = $child;
            return;
        }
        close $listener;
        my $release = Updater::check($version);
        my $result = $release ? {version=>$release->{version}, canInstall=>
            defined($release->{digest}) && $app_path !~ m{/AppTranslocation/} && -w dirname($app_path) ? 1 : 0} : {};
        response($sock,200,'application/json; charset=utf-8',$json->encode($result));
        close $sock;
        POSIX::_exit(0);
    } elsif ($path eq 'update-install') {
        die 'Lege TagDock zuerst in einen beschreibbaren Programme-Ordner.' unless defined $app_path;
        my $release = Updater::check($version);
        die 'Die verfügbare Version hat sich geändert. Starte TagDock neu.' unless
            $release && ($data->{version} // '') eq $release->{version};
        my $restart = Updater::install($app_path,$release,$sock,$listener);
        response($sock,200,'application/json; charset=utf-8','{}');
        print {$restart} "restart\n";
        close $restart;
        exit;
    } elsif ($path eq 'open-help-link') {
        my %links = (github=>'https://github.com/maurodileo/tagdock', website=>'https://www.maurodileo.com', updates=>'https://github.com/maurodileo/tagdock/releases/latest');
        my $url = $links{$data->{link} // ''};
        die 'Die Webseite konnte nicht geöffnet werden.' unless $^O eq 'darwin' && defined($url) && system('/usr/bin/open',$url)==0;
        $result = {};
    } elsif ($path eq 'setup-mcp') {
        die 'Lege TagDock zuerst in deinen Programme-Ordner.' unless $can_setup_mcp;
        die 'Der geöffnete Ordner wurde gewechselt.' unless $scan && ($data->{scan}//'') eq "$scan";
        my $config_dir = $ENV{CODEX_HOME} || "$ENV{HOME}/.codex";
        $result = McpSetup::register($config_dir,decode('UTF-8',"$FindBin::Bin/tagdock-mcp.pl"),decode('UTF-8',$directory));
        $result->{backup} = decode('UTF-8',$result->{backup}) if $result->{backup};
    } elsif ($path eq 'preferences') {
        my $key = $data->{key} // '';
        my $value = $data->{value};
        die 'Ungültige Einstellung.' unless (($key eq 'tagdock-columns' || $key eq 'tagdock-order') && ref($value) eq 'ARRAY' && @$value <= 1000) ||
            (($key eq 'tagdock-recursive' || $key eq 'tagdock-hide-lock' || $key eq 'tagdock-mp3-only') && JSON::PP::is_bool($value)) ||
            ($key eq 'tagdock-language' && !ref($value) && defined $value && $value =~ /\A(?:system|de|en)\z/) ||
            ($key eq 'tagdock-last-folder' && !ref($value) && defined $value && length($value) <= 8192) ||
            ($key eq 'tagdock-widths' && ref($value) eq 'HASH' && !grep { !defined($_) || ref($_) || !/\A[0-9]{1,4}\z/ || $_ < 48 || $_ > 1600 } values %$value);
        $preferences->{$key} = $value;
        if (length $preferences_dir) {
            make_path($preferences_dir);
            my ($temp_fh,$temp_path) = tempfile('pref-XXXXXX',DIR=>$preferences_dir,UNLINK=>1);
            binmode $temp_fh;
            print {$temp_fh} $json->encode($preferences) or die 'Einstellungen konnten nicht gespeichert werden.';
            close $temp_fh or die 'Einstellungen konnten nicht gespeichert werden.';
            rename($temp_path,"$preferences_dir/preferences.json") or die 'Einstellungen konnten nicht gespeichert werden.';
        }
        $result = {};
    } elsif ($path eq 'open') {
        my $folder = $data->{choose} ? choose_folder() : encode('UTF-8',$data->{folder}//'');
        $result = length($folder) ? start_scan($folder,$data->{recursive}) : {cancelled=>1};
    } elsif ($path eq 'batch' || $path eq 'audio-info') {
        die 'Ordner wurde inzwischen gewechselt.' unless ($data->{scan}//'') eq "$scan";
        my $from = $data->{from};
        die 'Ungültiger Dateibereich.' unless defined $from && $from =~ /\A[0-9]+\z/ && $from <= @files;
        my $end = $from+120 < @files ? $from+120 : scalar @files;
        my @rows;
        my $flags=$path eq 'batch' ? mac_flags(@files[$from..$end-1]) : undef;
        for my $i ($from..$end-1) {
            my ($row) = $path eq 'batch' ? file_details($i,1,$flags) : ({id=>$i});
            $row->{bitrate} = AudioInfo::bitrate($files[$i]) if $path eq 'audio-info' || $data->{bitrate};
            push @rows,$row;
        }
        $result = { rows=>\@rows, next=>$end };
    } elsif ($path eq 'details') {
        ($result) = file_details(file_id($data),1);
    } elsif ($path eq 'write') {
        my $id = file_id($data);
        die 'Nur MP3-Tags können bearbeitet werden.' unless AudioInfo::format($files[$id]) eq 'MP3';
        my $name = $data->{field} // '';
        my ($image,$mime);
        if ($name eq 'cover' && defined $data->{image}) {
            $image = decode_base64($data->{image});
            die 'Cover darf maximal 12 MB gross sein.' if length($image) > 12*1024*1024;
            if (substr($image,0,3) eq "\xFF\xD8\xFF") { $mime = 'image/jpeg'; }
            elsif (substr($image,0,8) eq "\x89PNG\r\n\x1a\n") { $mime = 'image/png'; }
            else { die 'Cover muss ein JPEG oder PNG sein.'; }
        }
        my $value = $data->{value} // '';
        die 'Ungültiger Tag-Wert.' if ref($value) || $value =~ /\0/ || length($value) > 100000;
        if ($name eq 'rating' && exists $data->{stamp}) {
            my ($row) = file_details($id,1);
            die 'Die Datei ist schreibgeschützt.' if $row->{readOnly} || $row->{protectedFile};
            die 'Die Datei wurde seit dem Einlesen geändert. Bitte lade den Ordner nochmals.'
                unless ($row->{stamp} // '') eq $data->{stamp};
        }
        Tags::update($files[$id],$name,$value,$image,$mime);
        ($result) = file_details($id,1);
    } elsif ($path eq 'upgrade-id3') {
        my $id = file_id($data);
        my $file = $files[$id];
        die 'Nur MP3-Tags können bearbeitet werden.' unless AudioInfo::format($file) eq 'MP3';
        die 'Verknüpfte Dateien können nicht bearbeitet werden.' if -l $file;
        open my $original,'<:raw',$file or die 'Die MP3 konnte nicht gelesen werden.';
        my $stamp = Cleanup::stamp($original);
        die 'Die Datei wurde seit dem Laden geändert. Bitte lade den Ordner erneut.'
            unless defined($data->{stamp}) && $data->{stamp} eq $stamp;
        my $tag = Tags::read_tag($original);
        my $reason = lock_reason($file,$original,$tag,mac_flags($file),1);
        die $reason if length $reason;
        my $upgrade = Tags::v22_upgrade($tag);

        my $parent = "$directory/Tagdock-Sicherungen";
        die 'Sicherungsordner ist bereits anderweitig belegt.' if -l $parent || (-e $parent && !-f "$parent/.tagdock-backup");
        make_path($parent);
        open my $marker,'>>',"$parent/.tagdock-backup" or die 'Sicherungsordner konnte nicht eingerichtet werden.';
        close $marker or die 'Sicherungsordner konnte nicht eingerichtet werden.';
        my $backup_dir = tempdir('ID3-Upgrade-XXXXXX',DIR=>$parent,CLEANUP=>0);
        my $backup = "$backup_dir/" . basename($file);
        Cleanup::duplicate($file,$backup);
        open my $copy,'<:raw',$backup or die 'Sicherung konnte nicht gelesen werden.';
        my $size = -s $original;
        die 'Sicherung konnte nicht verifiziert werden.' unless -s $copy == $size &&
            Cleanup::digest($copy,0,$size) eq Cleanup::digest($original,0,$size);
        Tags::update($file,undef,undef,undef,undef,$stamp,1);
        ($result) = file_details($id,1);
        $result->{backup} = decode('UTF-8',$backup);
        $result->{omitted} = $upgrade->{omitted};
    } elsif ($path eq 'cleanup-start') {
        die 'Ordner wurde inzwischen gewechselt.' unless $scan && ($data->{scan}//'') eq "$scan";
        my $mode=$data->{mode}//'';
        die 'Ungültige Aktion.' unless $mode eq 'clear' || $mode eq 'remove';
        my $keys=$data->{keys};
        die 'Keine Felder ausgewählt.' unless ref($keys) eq 'ARRAY' && @$keys && !grep { ref($_) || !defined $_ } @$keys;
        my $filters=$data->{filters}//{};
        die 'Ungültige Werteauswahl.' unless ref($filters) eq 'HASH' && !grep { !defined($filters->{$_}) || ref($filters->{$_}) } keys %$filters;
        my $parent="$directory/Tagdock-Sicherungen";
        die 'Sicherungsordner ist bereits anderweitig belegt.' if -l $parent || (-e $parent && !-f "$parent/.tagdock-backup");
        make_path($parent);
        open my $marker,'>>',"$parent/.tagdock-backup" or die "Sicherung: $!";
        close $marker;
        my $dir=tempdir(strftime('%Y-%m-%d_%H-%M-%S-',localtime).'XXXX',DIR=>$parent,CLEANUP=>0);
        $cleanup={ scan=>$scan, mode=>$mode, filters=>$filters, keys=>{map { $_=>1 } @$keys}, dir=>$dir };
        $result={backup=>decode('UTF-8',$dir)};
    } elsif ($path eq 'cleanup-file') {
        my $id=file_id($data);
        die 'Nur MP3-Tags können bearbeitet werden.' unless AudioInfo::format($files[$id]) eq 'MP3';
        die 'Bereinigung ist abgelaufen.' unless $cleanup && $cleanup->{scan}==$scan && ($data->{backup}//'') eq decode('UTF-8',$cleanup->{dir});
        my $rel=File::Spec->abs2rel($files[$id],$directory);
        my $changed=Cleanup::apply($files[$id],$data->{stamp}//'',$cleanup->{keys},$cleanup->{mode},"$cleanup->{dir}/$rel",$cleanup->{filters});
        $result={changed=>$changed};
    } elsif ($path eq 'quit') {
        response($sock,200,'application/json; charset=utf-8','{}');
        exit;
    } else {
        die 'Unbekannte Anfrage.';
    }
    response($sock,200,'application/json; charset=utf-8',$json->encode($result));
}

while (my $sock = $listener->accept) {
    undef $release_check_pid if $release_check_pid && waitpid($release_check_pid,WNOHANG) > 0;
    binmode $sock;
    $sock->autoflush(1);
    my $ok = eval {
        local $SIG{ALRM} = sub { die 'Zeitüberschreitung.' };
        alarm 10;
        my $line = <$sock> // '';
        my ($method,$uri) = $line =~ /\A(GET|POST) (\/[^ ]*) HTTP\/1\.[01]\r?\n\z/;
        my %headers;
        my $header_count = 0;
        while (my $header = <$sock>) {
            last if $header =~ /\A\r?\n\z/;
            die 'Ungültiger Header.' if ++$header_count > 80 || length($header) > 16384;
            $headers{lc $1} = $2 if $header =~ /\A([A-Za-z0-9-]+):[ \t]*([^\r\n]*)/;
        }
        if (!defined $method || length($uri) > 250 || $uri !~ s{\A/\Q$token\E/}{} ||
            ($headers{host}//'') ne $host || ($method eq 'POST' && ($headers{origin}//'') ne $origin)) {
            response($sock,403,'text/plain','Forbidden');
        } else {
            my $data = {};
            if ($method eq 'POST') {
                my $length = $headers{'content-length'} // '';
                die 'Ungültige Anfragegrösse.' unless $length =~ /\A[0-9]+\z/ && $length <= 17*1024*1024;
                my $body = '';
                while (length($body) < $length) {
                    my $got = read($sock,my $chunk,$length-length($body));
                    die 'Unvollständige Anfrage.' unless $got;
                    $body .= $chunk;
                }
                $data = $json->decode($body);
                die 'Ungültige Anfrage.' unless ref($data) eq 'HASH';
            }
            alarm 0;
            route($sock,$method,$uri,$data);
        }
        1;
    };
    alarm 0;
    response($sock,400,'application/json; charset=utf-8',$json->encode({error=>clean_error($@)})) unless $ok;
    close $sock;
}
