package Cleanup;
use strict;
use warnings;
use utf8;
use Tags;
use Encode qw(decode FB_CROAK LEAVE_SRC);
use Digest::SHA ();
use File::Path qw(make_path);
use File::Temp qw(tempdir);
use File::Basename qw(dirname);
use File::Copy qw(copy);

use Time::HiRes ();
use IO::Handle;

my %field;
for my $f (@Tags::FIELDS) { $field{$_}=$f for @$f[2..$#$f] }

my %legacy=map { $_->[0]=>$_ } ([title=>3,30],[artist=>33,30],[album=>63,30],[year=>93,4],[comment=>97,30],[track=>126,1],[genre=>127,1]);
my %extended=map { $_=>1 } qw(TDAT TDEN TDLY TDOR TDRC TDRL TDTG TDY TEXT TFLT TIME TIPL TLE TLEN TMCL TMED TMOO TOAL TOLY TOPE TORY TOWN TPE3 TPRO TRSN TRSO TSIZ TSOA TSOP TSOT TSST WCOM WCOP WOAF WOAR WOAS WORS WPAY WPUB);
sub stamp {
    my ($fh)=@_;
    my @s=Time::HiRes::stat($fh);
    return join '/',@s[0,1,7,9,10];
}
my %notes=(
    TCP=>'Apple-Kennzeichen für eine Compilation.', TCMP=>'Apple-Kennzeichen für eine Compilation.',
    TGID=>'Apple-Kennung einer Podcastfolge.', TDES=>'Beschreibung einer Podcastfolge.',
    TAUT=>'Unbekanntes Textfeld. Der Verwendungszweck ist nicht zuverlässig dokumentiert.',
    RGAD=>'Ältere ReplayGain-Daten zur Lautstärkeanpassung.',
    TFLT=>'Dateityp der Aufnahme.', TLE=>'Gespeicherte Spieldauer in Millisekunden.', TLEN=>'Gespeicherte Spieldauer in Millisekunden.',
    TRSN=>'Name eines Internetradiosenders.', TPE3=>'Dirigent oder zusätzliche Interpretationsangabe.',
    WOAF=>'Offizielle Webseite zur Audiodatei.', WPUB=>'Offizielle Webseite des Verlags.',
    TDOR=>'Ursprüngliches Veröffentlichungsdatum.', TDRL=>'Veröffentlichungsdatum.', TORY=>'Ursprüngliches Veröffentlichungsjahr.',
    TOPE=>'Interpret der Originalaufnahme.', TMED=>'Ursprüngliches Medium, etwa CD oder Vinyl.',
    TEXT=>'Textdichter der Aufnahme.', TOLY=>'Textdichter der Originalaufnahme.',
    PRIV=>'Privater Datenblock. Der Eigentümer kann Hinweise auf den Verwendungszweck geben.',
    UFID=>'Eindeutige Dateikennung eines Anbieters.',
    POPM=>'Kann Sternebewertung und Wiedergabezähler enthalten.',
);
my %custom_notes=(
    traktorid=>'Interne Kennung für Traktor.', traktorperceiveddb=>'Von Traktor gespeicherte Lautstärkeangabe.',
    traktorreleasedate=>'Von Traktor gespeichertes Veröffentlichungsdatum.', traktorremixer=>'Von Traktor gespeicherter Remixer-Credit.',
    uploader=>'Benutzerdefinierte Angabe zum Uploader.', 'ripping tool'=>'Benutzerdefinierte Angabe zur verwendeten Ripping-Software.',
);
my %serato=map { lc($_)=>1 } ('SERATO_PLAYCOUNT',map {"Serato $_"} ('Analysis Flags','Analysis','Overview','Autotags','Markers_','Markers2','BeatGrid','Offsets_'));
sub locked { return $_[0] eq 'Serato' || $_[0] eq 'Gesperrt'; }
sub entry {
    my ($key,$label,$group,$clear,$value,$tip)=@_;
    $value=defined($value) ? "$value" : '';
    return {key=>$key,label=>$label,group=>$group,clear=>$clear?1:0,sample=>substr($value,0,96),
        values=>[$value],tip=>$tip//'Im ID3-Standard definiertes Feld für «'.$label.'».'};
}
sub description {
    my ($raw,$enc)=@_;
    return undef if $enc>3;
    my $codec=('ISO-8859-1','UTF-16','UTF-16BE','UTF-8')[$enc];
    return eval {decode($codec,$raw,FB_CROAK|LEAVE_SRC)};
}
sub split_text {
    my ($bytes,$enc)=@_;
    my ($raw,$rest)=Tags::split_description($bytes,$enc);
    return if length($raw)==length($bytes);
    return (description($raw,$enc),$rest);
}
sub classify {
    my ($frame,$tag)=@_;
    my ($id,$body,$status,$format)=@$frame;
    my $f=$field{$id};
    my $locked='Gesperrt';
    my $generic=entry("id/$id",$id,$locked,0,'','Technische oder unbekannte Daten. Der Inhalt ist vor der Bereinigung geschützt.');
    return $generic if $format;
    if ($id eq 'GEOB' || $id eq 'GEO') {
        return $generic unless length($body)>3;
        my $enc=ord substr($body,0,1);
        my $pos=index($body,"\0",1);
        return $generic if $pos<1 || $enc>3;
        my ($filename,$remaining)=split_text(substr($body,$pos+1),$enc);
        return $generic unless defined $remaining;
        my ($desc)=split_text($remaining,$enc);
        return $generic unless defined $desc && length($desc) && length($desc)<=512;
        return entry("$id/$desc",$desc,$serato{lc $desc}?'Serato':$locked,0,'',
            $serato{lc $desc}?'Eingebettetes Serato-Objekt mit DJ-Daten. Vor dem Löschen geschützt.':'Eingebettetes Objekt mit nicht sicher bestimmbarer Funktion.');
    }
    if ($id =~ /^(?:TXXX|TXX|WXXX|WXX)$/ && length($body)) {
        my $enc=ord substr($body,0,1);
        return $generic if $enc>3;
        my ($name,$raw)=split_text(substr($body,1),$enc);
        return $generic unless defined $name && length($name)<=512 && $name !~ /[\x00-\x1f]/;
        my $kind=$id =~ /^T/ ? 'TXXX':'WXXX';
        my $val=$kind eq 'TXXX' ? Tags::text_value($body,'TXXX')->[0] : decode('ISO-8859-1',$raw);
        my $group='Exotisch';
        my $tip=$custom_notes{lc $name} // ($kind eq 'WXXX'?'Benutzerdefinierte URL.':'Benutzerdefiniertes Textfeld. Der genaue Zweck ist unbekannt.');
        if ($kind eq 'TXXX' && $serato{lc $name}) {
            $group='Serato';
            $tip=lc($name) eq 'serato_playcount'?'In der Datei gespeicherter Serato-Wiedergabezähler.':'Serato-Analyse- oder Markierungsdaten.';
        } elsif ($name =~ /\Areplaygain_(album|track)_(gain|peak)\z/i) {
            $tip='Lautstärke- oder Spitzenpegelangabe für ReplayGain-kompatible Player.';
        } elsif (!exists $custom_notes{lc $name} && $name =~ /serato|rekord|traktor|cue|beat.?grid|stem|loop|analysis|marker|itun|soundcheck|pioneer|denon|engine.?dj|virtual.?dj|mixed.?in.?key/i) {
            $group=$locked; $tip='Mögliche DJ- oder Analysedaten mit ungeklärter Funktion.';
        }
        $group=$locked if $status && $group ne 'Serato';
        return entry("$kind/$name",length($name)?$name:"$kind · ohne Beschreibung",$group,$kind eq 'TXXX',$val,$tip);
    }
    if ($f && Tags::match_text_frame($frame,$f->[0],$tag->{major},$tag->{flags})) {
        return entry('field/'.$f->[0],$f->[1],$status?$locked:'Standard',1,Tags::text_value($body,$f->[0]));
    }
    if ($id =~ /^(COMM?|USLT|ULT)$/ && length($body)>=4) {
        my ($desc)=split_text(substr($body,4),ord substr($body,0,1));
        return $generic unless defined $desc;
        my $lang=substr($body,1,3);
        return entry("$id/$lang/$desc","$id · $desc ($lang)",$locked,0,Tags::text_value($body,$id =~ /^COM/ ? 'comment':'lyrics'),
            'Zusatzfeld mit Sprach- und Beschreibungskennung. Kann anwendungsspezifische Daten enthalten.');
    }
    if ($id eq 'UFID' || $id eq 'PRIV') {
        my $pos=index($body,"\0");return $generic if $pos<=0 || $pos>512;
        my $owner=decode('ISO-8859-1',substr($body,0,$pos));
        return entry("$id/$owner","$id · $owner",$locked,0,$owner,$notes{$id});
    }
    if ($id eq 'POPM' || $id eq 'POP') {
        my $pos=index($body,"\0");
        if ($pos>0 && $pos<=512) {
            my $owner=decode('ISO-8859-1',substr($body,0,$pos));
            return entry("$id/$owner","$id · $owner",lc($owner) eq 'serato'?'Serato':$locked,0,$owner,$notes{POPM});
        }
    }
    if ($id =~ /^(?:PIC|APIC|POPM|POP|RVA|RVAD|RVA2)$/) {
        my $tip=$notes{$id} // ($id =~ /PIC/ ? 'Eingebettetes Coverbild.' : $id eq 'POP' ? $notes{POPM} : 'Mögliche Auswirkung auf die gespeicherte Track-Lautstärke.');
        return entry("id/$id",$id =~ /PIC/ ? "Cover ($id)":$id,$locked,0,'',$tip);
    }
    return $generic if $status;
    if ($id eq 'IPLS' || $id eq 'PCNT') {
        return entry("id/$id",$id,'Standard',0,$id eq 'IPLS'?Tags::text_value($body,'other'):length($body)==4?unpack('N',$body):'',
            $id eq 'IPLS'?'Mitwirkende und ihre Rollen.':'Allgemeiner ID3-Wiedergabezähler.');
    }
    my $exotic=$id =~ /^(?:TAUT|TCP|TCMP|TDES|TGID|TCAT|TSO2|TSOC|RGAD)$/;
    if ($extended{$id} || $exotic) {
        my $value=$id eq 'RGAD'?'':$id =~ /^T/ ? Tags::text_value($body,'other'):decode('ISO-8859-1',$body);
        return entry("id/$id",$id,$exotic?'Exotisch':'Standard',scalar($id =~ /^T/),$value,$notes{$id} // ($exotic?'Software-Erweiterung des ID3-Tags.':'Standardisiertes ID3-Metadatenfeld.'));
    }
    return $generic;
}
sub inventory {
    my ($tag)=@_;
    my %entries;
    my $add=sub {
        my ($e)=@_;
        my $old=$entries{$e->{key}};
        if (!$old) { $entries{$e->{key}}=$e; return; }
        $old->{group}=$e->{group} if locked($e->{group});
        push @{$old->{values}},grep {my $v=$_; !grep {$_ eq $v} @{$old->{values}}} @{$e->{values}};
    };
    $add->(classify($_,$tag)) for @{$tag->{frames}};
    my %old=Tags::legacy_values($tag->{tail});
    for my $name (keys %old) {
        my ($f)=grep { $_->[0] eq $name } @Tags::FIELDS;
        $add->(entry("field/$name",$f->[1],'Standard',1,$old{$name}));
    }
    return [values %entries];
}
sub empty_body {
    my ($frame)=@_;
    my ($id,$body)=@$frame;
    my $enc=substr($body,0,1);
    die 'Ungültige Textkodierung.' unless length($enc) && ord($enc)<=3;
    my $bom=ord($enc)==1 ? "\xFE\xFF" : '';
    if ($id eq 'TXXX' || $id eq 'COMM' || $id eq 'USLT') {
        my $start=$id eq 'TXXX' ? 1:4;
        my ($description)=Tags::split_description(substr($body,$start),ord($enc));
        my $prefix=substr($body,0,$start+length($description)+(ord($enc)==1 || ord($enc)==2 ? 2:1));
        return $prefix.$bom;
    }
    return $enc.$bom;
}
sub duplicate {
    my ($src,$dst)=@_;
    return if $^O eq 'darwin' && system('/bin/cp','-c','-p',$src,$dst)==0;
    if ($^O eq 'darwin') { system('/bin/cp','-p',$src,$dst)==0 or die "Kopieren fehlgeschlagen: $!"; }
    else { copy($src,$dst) or die "Kopieren fehlgeschlagen: $!"; chmod((stat($src))[2]&07777,$dst) or die "Dateirechte: $!"; }
}
sub digest {
    my ($fh,$offset,$length)=@_;
    seek($fh,$offset,0) or die 'Leseposition ungültig.';
    my $hash=Digest::SHA->new(256);
    while ($length>0) {
        my $chunk=Tags::take($fh,$length>1048576 ? 1048576:$length);
        $hash->add($chunk); $length-=length($chunk);
    }
    return $hash->hexdigest;
}
sub apply {
    my ($path,$expected,$keys,$mode,$backup,$filters)=@_;
    $filters //= {};
    open my $fh,'<:raw',$path or die "Öffnen fehlgeschlagen: $!";
    my @stat=stat $fh;
    die 'Datei wurde seit der Vorschau geändert.' unless stamp($fh) eq $expected;
    die 'Geschützte oder verknüpfte Datei.' if -l $path || $stat[3]!=1 || !-w $path || !($stat[2]&0222);
    my $tag=Tags::read_tag($fh);
    die 'Besondere ID3-Struktur ist geschützt.' if $tag->{major}==2 || $tag->{flags} || $tag->{revision} || grep {$_->[0] eq 'SIGN'} @{$tag->{frames}};
    my %items=map { $_->{key}=>$_ } @{inventory($tag)};
    for my $k (keys %$keys) {
        next unless my $e=$items{$k};
        die 'Dieses Feld ist geschützt.' if locked($e->{group}) || ($mode eq 'clear' && !$e->{clear});
    }
    my ($changed,$payload)=(0,'');
    for my $frame (@{$tag->{frames}}) {
        my ($id,$body,$status,$format)=@$frame;
        my $e=classify($frame,$tag);
        if ($keys->{$e->{key}} && (!exists $filters->{$e->{key}} || $filters->{$e->{key}} eq $e->{values}[0])) {
            if ($mode eq 'remove') { $changed=1; next; }
            my $new=empty_body($frame);
            $changed=1 if $new ne $body;
            $body=$new;
        }
        $payload.=$id.($tag->{major}==4 ? Tags::sync_bytes(length $body):pack('N',length $body)).pack('CC',$status,$format).$body;
    }
    my $tail=$tag->{tail};
    if (defined $tail) {
        my %old=Tags::legacy_values($tail);
        for my $name (keys %old) {
            next unless $keys->{"field/$name"};
            next if exists $filters->{"field/$name"} && $filters->{"field/$name"} ne $old{$name};
            my (undef,$pos,$len)=@{$legacy{$name}};
            $len=28 if $name eq 'comment' && exists $old{track};
            substr($tail,$pos,$len)=($name eq 'genre' ? "\xff":"\0") x $len;
            $changed=1;
        }
    }
    return 0 unless $changed;
    my $offset=$tag->{offset};
    die 'Die Bearbeitung würde den Audiobereich verschieben.' if $offset && length($payload)>$offset-10;
    my $tempdir=tempdir('.tagdock-XXXXXX',DIR=>dirname($path),CLEANUP=>0);
    my $temp="$tempdir/audio.mp3";
    my $ok=eval {
        duplicate($path,$temp);
        open my $out,'+<:raw',$temp or die "Temporäre Datei: $!";
        if ($offset) {
            seek($out,10,0) or die 'Ungültige Tagposition.';
            print {$out} $payload, "\0" x ($offset-10-length($payload)) or die "Schreibfehler: $!";
        }
        if (defined $tail) {
            seek($out,-128,2) or die 'Ungültiger ID3v1-Tag.';
            print {$out} $tail or die "Schreibfehler: $!";
        }
        $out->flush && $out->sync or die 'Synchronisierung fehlgeschlagen.';
        seek($out,0,0) or die 'Prüfung fehlgeschlagen.';
        my $checked=Tags::read_tag($out);
        if ($offset) {
            seek($out,10,0) or die 'Tagprüfung fehlgeschlagen.';
            die 'Tagprüfung fehlgeschlagen.' unless Tags::take($out,length($payload)) eq $payload;
        }
        die 'ID3v1-Prüfung fehlgeschlagen.' unless ($checked->{tail}//'') eq ($tail//'');
        my $len=$stat[7]-$offset-(defined $tail ? 128:0);
        die 'Prüfung der Audiodaten fehlgeschlagen.' unless $checked->{offset}==$offset && $checked->{size}==$stat[7]
            && digest($out,$offset,$len) eq digest($fh,$offset,$len);
        close $out or die 'Abschluss fehlgeschlagen.';
        make_path(dirname($backup));
        die 'Sicherung existiert bereits.' if -e $backup;
        duplicate($path,$backup);
        open my $saved,'<:raw',$backup or die 'Sicherung fehlt.';
        die 'Sicherung unvollständig.' unless -s $saved == $stat[7] && digest($saved,0,$stat[7]) eq digest($fh,0,$stat[7]);
        open my $current,'<:raw',$path or die 'Original fehlt.';
        die 'Datei wurde während der Bereinigung geändert.' if -l $path || stamp($current) ne $expected;
        rename($temp,$path) or die "Ersetzen fehlgeschlagen: $!";
        1;
    };
    my $error=$@;
    unlink $temp if -e $temp;
    rmdir $tempdir;
    die $error unless $ok;
    return 1;
}
1;
