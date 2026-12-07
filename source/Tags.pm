package Tags;
use strict;
use warnings;
use utf8;
use Encode qw(decode encode FB_CROAK LEAVE_SRC);
use Fcntl qw(SEEK_SET SEEK_END);
use File::Basename qw(dirname);
use File::Temp qw(tempfile tempdir);
use IO::Handle;
use Time::HiRes ();

our @FIELDS = (
    ['title','Titel','TIT2','TT2'], ['artist','Interpret','TPE1','TP1'],
    ['album','Album','TALB','TAL'], ['albumArtist','Albuminterpret','TPE2','TP2'],
    ['year','Jahr / Datum','TDRC','TYE','TYER'], ['track','Track','TRCK','TRK'],
    ['disc','Disc','TPOS','TPA'], ['genre','Genre','TCON','TCO'],
    ['bpm','BPM','TBPM','TBP'], ['key','Tonart','TKEY','TKE'],
    ['composer','Komponist','TCOM','TCM'], ['remixer','Remixer','TPE4','TP4'],
    ['label','Label','TPUB','TPB'], ['grouping','Gruppierung','TIT1','TT1'],
    ['subtitle','Untertitel','TIT3','TT3'], ['isrc','ISRC','TSRC','TRC'],
    ['comment','Kommentar','COMM','COM'], ['encoder','Encoder','TENC','TEN'],
    ['copyright','Copyright','TCOP','TCR'], ['language','Sprache','TLAN','TLA'],
    ['lyrics','Songtext','USLT','ULT'], ['encodingSettings','Kodierung','TSSE','TSS'],
);
our @GRID_IDS = qw(WOAF WPUB TORY TOPE TPE3 TRSN);
my %grid_id = map { $_ => 1 } @GRID_IDS;
my %field = map { $_->[0] => $_ } @FIELDS;

sub sync_size {
    my ($s) = @_;
    my @bytes = unpack 'C4', $s;
    die 'Ungültige ID3-Länge.' if grep { $_ > 127 } @bytes;
    return ($bytes[0]<<21) | ($bytes[1]<<14) | ($bytes[2]<<7) | $bytes[3];
}

sub sync_bytes {
    my ($n) = @_;
    return pack 'C4', ($n>>21)&127, ($n>>14)&127, ($n>>7)&127, $n&127;
}

sub take {
    my ($fh, $n) = @_;
    my $got = read($fh, my $bytes, $n);
    die 'Datei konnte nicht vollständig gelesen werden.' if !defined($got) || $got != $n;
    return $bytes;
}

sub read_tag {
    my ($fh) = @_;
    my $size = -s $fh;
    die 'Die Datei ist zu kurz für eine MP3.' if $size < 4;
    my ($major, $offset, $flags, $revision, @frames) = (0, 0, 0, 0);
    my $head = take($fh, $size < 10 ? $size : 10);
    if (substr($head,0,3) eq 'ID3') {
        die 'Unvollständiger ID3-Header.' if length($head) < 10;
        ($major, $revision, $flags) = unpack 'C3', substr($head,3,3);
        die "ID3v2.$major wird nicht unterstützt." unless $major >= 2 && $major <= 4;
        my $length = sync_size(substr($head,6,4));
        $offset = 10 + $length + ($major == 4 && $flags & 0x10 ? 10 : 0);
        die 'Ungültige ID3-Tag-Grösse.' if $offset > $size || $length > 64 * 1024 * 1024;
        my $data = take($fh, $length);
        $data =~ s/\xFF\x00/\xFF/g if $flags & 0x80 && $major < 4;
        die 'Komprimierte ID3v2.2-Tags werden nicht unterstützt.' if $major == 2 && $flags & 0x40;
        my $pos = $flags & 0x40 ? ($major == 3 ? 4 + unpack('N',substr($data,0,4)) : sync_size(substr($data,0,4))) : 0;
        my $headlen = $major == 2 ? 6 : 10;
        die 'Ungültiger erweiterter ID3-Header.' if $pos > length($data);
        while ($pos < length($data) && substr($data,$pos,1) ne "\0") {
            die 'Unvollständiger ID3-Frame.' if $pos + $headlen > length($data);
            my ($id, $len, $status, $format);
            if ($major == 2) {
                $id = substr($data,$pos,3);
                $len = unpack('N',"\0".substr($data,$pos+3,3));
            } else {
                $id = substr($data,$pos,4);
                my $lenbytes = substr($data,$pos+4,4);
                $len = $major == 4 ? sync_size($lenbytes) : unpack('N',$lenbytes);
                ($status,$format) = unpack 'CC', substr($data,$pos+8,2);
            }
            die 'Ungültiger ID3-Frame.' if $id !~ /\A[A-Z0-9]+\z/ || $pos+$headlen+$len > length($data);
            my $body = substr($data,$pos+$headlen,$len);
            push @frames, [$id, $body, $status // 0, $format // 0];
            $pos += $headlen + $len;
        }
        die 'Ungültiges ID3-Padding.' if substr($data,$pos) =~ /[^\0]/;
    }
    my $tail;
    if ($size - $offset >= 128) {
        seek($fh,-128,SEEK_END) or die 'Dateiende konnte nicht gelesen werden.';
        my $candidate = take($fh,128);
        $tail = $candidate if substr($candidate,0,3) eq 'TAG';
    }
    return { major => $major, revision => $revision, flags => $flags, offset => $offset, size => $size, tail => $tail, frames => \@frames };
}

sub picture {
    my ($frame, $major, $flags) = @_;
    my (undef,$raw,undef,$format) = @$frame;
    my $data = frame_body($raw,$major,$format,$flags);
    return unless defined $data && length($data) >= 5;
    my $encoding = ord substr($data,0,1);
    my ($mime,$pos);
    if ($major == 2) {
        $mime = { JPG => 'image/jpeg', PNG => 'image/png' }->{substr($data,1,3)};
        $pos = 4;
    } else {
        my $end = index($data,"\0",1);
        return if $end < 1;
        $mime = lc substr($data,1,$end-1);
        $pos = $end+1;
    }
    return if $pos >= length($data);
    my $type = ord substr($data,$pos,1);
    my (undef,$image) = split_description(substr($data,$pos+1),$encoding);
    return ($type,$mime,$image);
}

sub split_description {
    my ($s,$encoding) = @_;
    if ($encoding == 1 || $encoding == 2) {
        for (my $i = 0; $i+1 < length($s); $i += 2) {
            return (substr($s,0,$i),substr($s,$i+2)) if substr($s,$i,2) eq "\0\0";
        }
        return ($s,'');
    }
    my $pos = index($s,"\0");
    return $pos < 0 ? ($s,'') : (substr($s,0,$pos),substr($s,$pos+1));
}

sub frame_body {
    my ($body,$major,$format,$flags) = @_;
    return undef if $major == 3 && $format & 0xE0;
    return undef if $major == 4 && $format & 0x4C;
    $body =~ s/\xFF\x00/\xFF/g if $major == 4 && ($format & 2 || $flags & 0x80);
    return substr($body,4) if $major == 4 && $format & 1;
    return $body;
}

# ID3v1 and the commonly used Winamp extension, in numeric order.
my @genres = split /\|/, join '|',
    'Blues|Classic Rock|Country|Dance|Disco|Funk|Grunge|Hip-Hop|Jazz|Metal',
    'New Age|Oldies|Other|Pop|R&B|Rap|Reggae|Rock|Techno|Industrial',
    'Alternative|Ska|Death Metal|Pranks|Soundtrack|Euro-Techno|Ambient|Trip-Hop|Vocal|Jazz+Funk',
    'Fusion|Trance|Classical|Instrumental|Acid|House|Game|Sound Clip|Gospel|Noise',
    'AlternRock|Bass|Soul|Punk|Space|Meditative|Instrumental Pop|Instrumental Rock|Ethnic|Gothic',
    'Darkwave|Techno-Industrial|Electronic|Pop-Folk|Eurodance|Dream|Southern Rock|Comedy|Cult|Gangsta',
    'Top 40|Christian Rap|Pop/Funk|Jungle|Native American|Cabaret|New Wave|Psychedelic|Rave|Showtunes',
    'Trailer|Lo-Fi|Tribal|Acid Punk|Acid Jazz|Polka|Retro|Musical|Rock & Roll|Hard Rock',
    'Folk|Folk-Rock|National Folk|Swing|Fast Fusion|Bebob|Latin|Revival|Celtic|Bluegrass',
    'Avantgarde|Gothic Rock|Progressive Rock|Psychedelic Rock|Symphonic Rock|Slow Rock|Big Band|Chorus|Easy Listening|Acoustic',
    'Humour|Speech|Chanson|Opera|Chamber Music|Sonata|Symphony|Booty Bass|Primus|Porn Groove',
    'Satire|Slow Jam|Club|Tango|Samba|Folklore|Ballad|Power Ballad|Rhythmic Soul|Freestyle',
    'Duet|Punk Rock|Drum Solo|A Cappella|Euro-House|Dance Hall|Goa|Drum & Bass|Club-House|Hardcore',
    'Terror|Indie|BritPop|Negerpunk|Polsk Punk|Beat|Christian Gangsta Rap|Heavy Metal|Black Metal|Crossover',
    'Contemporary Christian|Christian Rock|Merengue|Salsa|Thrash Metal|Anime|JPop|SynthPop';

sub genre_name {
    my ($code) = @_;
    return 'Remix' if $code eq 'RX';
    return 'Cover' if $code eq 'CR';
    return $genres[$code] if $code =~ /\A[0-9]{1,3}\z/ && $code < @genres;
    return undef;
}

sub display_genre {
    my ($value) = @_;
    return join ' / ', map {
        my $part = $_;
        my @labels;
        if (defined(my $label = genre_name($part))) {
            $part = $label;
        } else {
            while ($part =~ s/\A\(([0-9]{1,3}|RX|CR)\)//) {
                my $code = $1;
                push @labels, genre_name($code) // "($code)";
            }
            $part =~ s/\A\(\(/(/;
        }
        push @labels, $part if length $part;
        my %seen;
        join ' / ', grep { !$seen{lc $_}++ } @labels;
    } split /\0+/, $value;
}

my $rating_owner = 'tagdock@localhost';
my @rating_bytes = (0, 1, 64, 128, 196, 255);

sub rating_parts {
    my ($body) = @_;
    return unless defined $body;
    my $separator = index($body,"\0");
    return if $separator < 0 || $separator + 1 >= length($body);
    return (substr($body,0,$separator),ord substr($body,$separator+1,1),substr($body,$separator+2));
}

sub describe_rating {
    my ($tag) = @_;
    my $fallback = 0;
    my $id = $tag->{major} == 2 ? 'POP' : 'POPM';
    for my $frame (@{$tag->{frames}}) {
        next unless $frame->[0] eq $id;
        my ($owner,$byte) = rating_parts(frame_body($frame->[1],$tag->{major},$frame->[3],$tag->{flags}));
        next unless defined $owner;
        my $stars = $byte == 0 ? 0 : 1 + scalar grep { $byte >= $_ } (33,96,162,226);
        return ($stars, 1) if lc($owner) eq $rating_owner;
        $fallback ||= $stars unless $owner =~ /serato/i;
    }
    return ($fallback, 0);
}

sub set_rating {
    my ($tag,$value) = @_;
    die 'Bewertung muss zwischen 0 und 5 Sternen liegen.' unless $value =~ /\A[0-5]\z/;
    for my $frame (@{$tag->{frames}}) {
        next unless $frame->[0] eq 'POPM';
        my ($owner,undef,$counter) = rating_parts(frame_body($frame->[1],$tag->{major},$frame->[3],0));
        next unless defined $owner && lc($owner) eq $rating_owner;
        die 'Die Bewertung ist geschützt oder speziell kodiert.' if $frame->[3] || $frame->[2] & ($tag->{major} == 3 ? 0x20 : 0x10);
        $frame->[1] = "$owner\0" . chr($rating_bytes[$value]) . $counter;
        return;
    }
    push @{$tag->{frames}}, ['POPM',"$rating_owner\0" . chr($rating_bytes[$value]),0,0];
}

sub text_value {
    my ($body,$kind) = @_;
    return '' unless length($body);
    my $encoding = ord substr($body,0,1,'');
    my $codec = ('ISO-8859-1','UTF-16','UTF-16BE','UTF-8')[$encoding] // return '';
    if ($kind eq 'comment' || $kind eq 'lyrics' || $kind eq 'TXXX') {
        substr($body,0,3,'') if $kind ne 'TXXX' && length($body) >= 3;
        my ($desc,$value) = split_description($body,$encoding);
        $body = $value;
        if ($encoding == 1 && $body !~ /\A(?:\xFF\xFE|\xFE\xFF)/) {
            $codec = $desc =~ /\A\xFF\xFE/ ? 'UTF-16LE' : 'UTF-16BE';
        }
        if ($kind eq 'TXXX') {
            my $value = decode($codec,$body);
            $value =~ s/\x{0}+\z//;
            my $label = decode(('ISO-8859-1','UTF-16','UTF-16BE','UTF-8')[$encoding],$desc);
            return [$value,$label];
        }
    }
    my $value = decode($codec,$body);
    $value =~ s/\x{0}+\z//;
    return display_genre($value) if $kind eq 'genre';
    $value =~ s/\x{0}+/ \/ /g;
    return $value;
}

sub ids {
    my ($name,$major) = @_;
    my $f = $field{$name};
    return ($f->[3]) if $major == 2;
    return ($f->[2]) unless $name eq 'year';
    return $major == 3 ? ('TYER','TDRC') : ('TDRC','TYER');
}

sub legacy_values {
    my ($tail) = @_;
    return () unless defined $tail;
    my %values;
    for my $slot (['title',3,30],['artist',33,30],['album',63,30],['year',93,4],['comment',97,30]) {
        my ($name,$pos,$len) = @$slot;
        $len = 28 if $name eq 'comment' && substr($tail,125,1) eq "\0" && ord(substr($tail,126,1));
        my $value = substr($tail,$pos,$len);
        $value =~ s/[\0 ]+\z//;
        $values{$name} = decode('ISO-8859-1',$value) if length $value;
    }
    my $track = ord substr($tail,126,1);
    $values{track} = "$track" if substr($tail,125,1) eq "\0" && $track;
    my $genre = ord substr($tail,127,1);
    $values{genre} = genre_name("$genre") // "($genre)" if $genre != 255;
    return %values;
}

sub match_text_frame {
    my ($frame,$name,$major,$flags) = @_;
    my ($id,$raw,undef,$format) = @$frame;
    return 0 unless grep { $_ eq $id } ids($name,$major);
    return 1 unless $name eq 'comment' || $name eq 'lyrics';
    my $body = frame_body($raw,$major,$format,$flags);
    return 0 unless defined $body && length($body)>=4;
    my ($description) = split_description(substr($body,4),ord substr($body,0,1));
    return $description eq '' || $description eq "\xFF\xFE" || $description eq "\xFE\xFF";
}

sub describe {
    my ($tag,$details) = @_;
    my ($major,$flags,$frames) = @$tag{qw(major flags frames)};
    my %values = legacy_values($tag->{tail});
    for my $f (@FIELDS) {
        my $name = $f->[0];
        for my $id (ids($name,$major)) {
            my ($frame) = grep { $_->[0] eq $id && match_text_frame($_,$name,$major,$flags) } @$frames;
            next unless $frame;
            my $body = frame_body($frame->[1],$major,$frame->[3],$flags);
            next unless defined $body;
            $values{$name} = text_value($body,$name);
            last;
        }
    }
    my ($stars,$own_rating) = describe_rating($tag);
    $values{rating} = "$stars";
    my ($selected_cover,$selected_mime,$has_other,$has_front);
    for my $frame (@$frames) {
        next unless $frame->[0] eq ($major == 2 ? 'PIC' : 'APIC');
        my ($type,$mime,$image) = picture($frame,$major,$flags);
        $has_other = 1;
        $has_front = 1 if defined $type && $type == 3;
        next unless defined $type && defined $mime && $mime =~ m{\Aimage/(?:jpeg|jpg|png|gif|webp)\z} && length($image // '');
        if (!defined $selected_cover || $type == 3) {
            ($selected_cover,$selected_mime) = ($image,$mime);
        }
        last if $type == 3;
    }
    my (@extra,%locked_grid);
    if ($details) {
        my %handled;
        for my $f (@FIELDS) {
            $handled{$_} = $f->[0] for ids($f->[0],$major);
        }
        for my $frame (@$frames) {
            my ($id,$raw,undef,$format) = @$frame;
            next if $id eq 'APIC' || $id eq 'PIC';
            next if exists $handled{$id} && match_text_frame($frame,$handled{$id},$major,$flags);
            my $data = frame_body($raw,$major,$format,$flags);
            my ($label,$value) = ($id, undef);
            if (defined $data && $id =~ /\AT/) {
                if ($id eq 'TXXX' || $id eq 'TXX') {
                    my $pair = text_value($data,'TXXX');
                    ($value,$label) = ($pair->[0],$pair->[1] || $id) if ref($pair);
                } else {
                    $value = text_value($data,'other');
                }
            } elsif (defined $data && $id =~ /\AW/ && $id ne 'WXXX' && $id ne 'WXX') {
                $value = decode('ISO-8859-1',$data);
            }
            if ($grid_id{$id}) {
                my $key = "extra:$id";
                $values{$key} = join(' / ',grep {defined} $values{$key},$value);
                $locked_grid{$key}=1 if $frame->[2] || $format;
            } elsif ($grid_id{$label}) {
                $label = "$id · $label";
            }
            push @extra, { label => $label, value => $value, size => length($raw) };
        }
    }
    my $readonly = $major == 2 || $flags ? 1 : 0;
    return ({ ownRating => $own_rating, lockedGrid => \%locked_grid, values => \%values, cover => defined $selected_cover ? 1 : 0,
        hasImage => $has_other ? 1 : 0, front => $has_front ? 1 : 0, readOnly => $readonly, extra => \@extra }, $selected_mime, $selected_cover);
}

sub set_frame {
    my ($tag,$name,$value) = @_;
    die 'Unbekanntes Tag-Feld.' unless exists $field{$name};
    my $major = $tag->{major};
    my @ids = ids($name,$major);
    my @frames = @{$tag->{frames}};
    for my $frame (@frames) {
        next unless grep { $_ eq $frame->[0] } @ids;
        die 'Dieses Feld ist geschützt oder speziell kodiert.' if $frame->[3] || $frame->[2] & ($major == 3 ? 0x20 : 0x10);
    }
    @frames = grep { !match_text_frame($_,$name,$major,0) } @frames;
    if (length($value)) {
        my $body = $major == 3 ? "\1" : "\3";
        if ($name eq 'comment' || $name eq 'lyrics') {
            $body .= 'eng' . ($major == 3 ? "\xFE\xFF\0\0" : "\0");
        }
        $body .= $major == 3 ? encode('UTF-16',$value,FB_CROAK|LEAVE_SRC) : encode('UTF-8',$value,FB_CROAK|LEAVE_SRC);
        my $id = $name eq 'year' && $major == 3 && $value !~ /\A[0-9]{4}\z/ ? 'TDRC' : $ids[0];
        push @frames, [$id,$body,0,0];
    }
    $tag->{frames} = \@frames;
}

# These ID3v2.2 frame payloads have an equivalent ID3v2.4 representation.
my %v22_ids = qw(
    CNT PCNT COM COMM GEO GEOB MCI MCDI POP POPM SLT SYLT
    UFI UFID ULT USLT
    TAL TALB TBP TBPM TCM TCOM TCO TCON TCR TCOP TDY TDLY
    TEN TENC TXT TEXT TFT TFLT TT1 TIT1 TT2 TIT2 TT3 TIT3
    TKE TKEY TLA TLAN TLE TLEN TMT TMED TOA TOPE TOF TOFN
    TOL TOLY TOR TDOR TOT TOAL TP1 TPE1 TP2 TPE2 TP3 TPE3
    TP4 TPE4 TPA TPOS TPB TPUB TRC TSRC TRD TDRC TRK TRCK
    TSS TSSE TXX TXXX TYE TDRC
    WAF WOAF WAR WOAR WAS WOAS WCM WCOM WCP WCOP WPB WPUB WXX WXXX
    TCP TCMP TSA TSOA TSP TSOP TST TSOT TS2 TSO2 TSC TSOC
);

sub v22_upgrade {
    my ($tag) = @_;
    die 'Nur ID3v2.2 ohne besondere Header-Flags kann umgestellt werden.'
        unless $tag->{major} == 2 && !$tag->{flags} && !$tag->{revision};
    my @frames;
    my (%single,%omitted);
    for my $frame (@{$tag->{frames}}) {
        my ($id,$body) = @$frame;
        my $target = $v22_ids{$id};
        if ($id eq 'PIC') {
            my $format = length($body) >= 6 ? substr($body,1,3) : '';
            my %mime = (JPG=>'image/jpeg',PNG=>'image/png','-->'=>'-->');
            if (exists $mime{$format} && ord(substr($body,0,1)) <= 1) {
                $body = substr($body,0,1) . $mime{$format} . "\0" . substr($body,4);
                $target = 'APIC';
            }
        } elsif ($id eq 'TCO') {
            my $genre = text_value($body,'genre');
            $body = "\3" . encode('UTF-8',$genre);
        } elsif ($id eq 'TYE' || $id eq 'TOR' || $id eq 'TRD') {
            $target = undef unless text_value($body,'other') =~ /\A[0-9]{4}\z/;
        }
        if (!defined($target) || ($target =~ /^T/ && $target ne 'TXXX' && $single{$target}++)) {
            $omitted{$id}++;
            next;
        }
        push @frames, [$target,$body,0,0];
    }
    return { %$tag, major=>4, frames=>\@frames, omitted=>[sort keys %omitted] };
}

sub update {
    my ($path,$name,$value,$image,$mime,$expected_stamp,$convert) = @_;
    die 'Verknüpfte Dateien können nicht bearbeitet werden.' if -l $path;
    open my $input, '<:raw', $path or die "Datei kann nicht geöffnet werden: $!";
    my @before = stat($input);
    if (defined $expected_stamp) {
        my @current = Time::HiRes::stat($input);
        die 'Die Datei wurde seit der Vorschau verändert.' unless join('/',@current[0,1,7,9,10]) eq $expected_stamp;
    }
    die 'Verknüpfte Dateien können nicht bearbeitet werden.' if $before[3] > 1;
    die 'Die Datei ist schreibgeschützt.' unless -w $path && ($before[2]&0222);
    my $tag = read_tag($input);
    $tag = v22_upgrade($tag) if $convert;
    die 'Dieser ID3-Tag hat eine ältere Version oder besondere Header-Flags und ist schreibgeschützt.' if $tag->{major} == 2 || $tag->{flags};
    die 'Besondere ID3-Revision oder signierter Tag.' if $tag->{revision} || grep { $_->[0] eq 'SIGN' } @{$tag->{frames}};
    if (!$tag->{major}) {
        seek($input,0,SEEK_SET) or die 'Audio konnte nicht gelesen werden.';
        my ($first,$second) = unpack('CC',take($input,2));
        die 'Am Dateianfang wurde kein MPEG-Audio erkannt.' unless $first == 255 && ($second & 0xE0) == 0xE0;
        $tag->{major} = 3;
        my %legacy = legacy_values($tag->{tail});
        set_frame($tag,$_,$legacy{$_}) for keys %legacy;
    }
    my $tail = $tag->{tail};
    if ($convert) {
        # Converted frames already contain the complete new tag.
    } elsif ($name =~ /\Aextra:(.+)\z/ && $grid_id{$1}) {
        my $id=$1;
        die 'Diese Datei ist geschützt.' if $tag->{revision} || grep { $_->[0] eq 'SIGN' } @{$tag->{frames}};
        my @keep;
        for my $frame (@{$tag->{frames}}) {
            if ($frame->[0] eq $id) {
                die 'Dieses Feld ist geschützt oder speziell kodiert.' if $frame->[2] || $frame->[3];
            } else { push @keep,$frame; }
        }
        if (length $value) {
            my $body;
            if ($id =~ /^W/) {
                $body=encode('ISO-8859-1',$value,FB_CROAK|LEAVE_SRC);
            } else {
                $body=$tag->{major}==3 ? "\1".encode('UTF-16',$value,FB_CROAK|LEAVE_SRC) : "\3".encode('UTF-8',$value,FB_CROAK|LEAVE_SRC);
            }
            push @keep,[$id,$body,0,0];
        }
        $tag->{frames}=\@keep;
    } elsif ($name eq 'rating') {
        set_rating($tag,$value);
    } elsif ($name eq 'cover') {
        my @new;
        for my $frame (@{$tag->{frames}}) {
            if ($frame->[0] eq 'APIC') {
                my ($type) = picture($frame,$tag->{major},0);
                die 'Ein vorhandenes Cover ist speziell kodiert oder geschützt.' if !defined($type) || ($type == 3 && ($frame->[3] || $frame->[2] & ($tag->{major} == 3 ? 0x20 : 0x10)));
                next if $type == 3;
            }
            push @new, $frame;
        }
        unshift @new, ['APIC',"\0$mime\0\x03\0$image",0,0] if defined $image;
        $tag->{frames} = \@new;
    } else {
        set_frame($tag,$name,$value);
        if (defined $tail) {
            my %slots = (title=>[3,30],artist=>[33,30],album=>[63,30],year=>[93,4],comment=>[97,30]);
            if (my $slot = $slots{$name}) {
                my ($pos,$len) = @$slot;
                $len = 28 if $name eq 'comment' && substr($tail,125,1) eq "\0" && ord(substr($tail,126,1));
                substr($tail,$pos,$len) = pack("a$len",encode('ISO-8859-1',$value));
            }
            if ($name eq 'track' && substr($tail,125,1) eq "\0") {
                my ($number) = $value =~ /\A([0-9]{1,3})(?:\/|\z)/;
                substr($tail,126,1) = chr(defined $number && $number <= 255 ? $number : 0);
            }
            if ($name eq 'genre') {
                my ($number) = $value =~ /\A\(?([0-9]{1,3})\)?\z/;
                ($number) = grep { lc($genres[$_]) eq lc($value) } 0..$#genres unless defined $number;
                substr($tail,127,1) = chr(defined $number && $number <= 255 ? $number : 255);
            }
        }
    }
    my $data = '';
    for my $frame (@{$tag->{frames}}) {
        my ($id,$body,$status,$format) = @$frame;
        $data .= $id . ($tag->{major} == 4 ? sync_bytes(length($body)) : pack('N',length($body))) . pack('CC',$status,$format) . $body;
    }
    $data .= "\0" x 1024;
    die 'ID3-Tag ist zu gross.' if length($data) > 64*1024*1024;
    my ($output,$temp,$temp_dir);
    if ($^O eq 'darwin') {
        $temp_dir = tempdir('.tagdock-XXXXXX',DIR=>dirname($path),CLEANUP=>0);
        $temp = "$temp_dir/audio.mp3";
    } else {
        ($output,$temp) = tempfile('.tagdock-XXXXXX',DIR=>dirname($path),UNLINK=>0);
    }
    my $ok = eval {
        if ($^O eq 'darwin') {
            system('/bin/cp','-c','-p',$path,$temp) == 0 ||
                system('/bin/cp','-p',$path,$temp) == 0 or die 'Dateiattribute konnten nicht kopiert werden.';
            open $output,'>:raw',$temp or die "Temporäre Datei: $!";
        } else {
            binmode $output;
            chmod($before[2]&07777,$temp) or die "Dateirechte: $!";
        }
        print {$output} 'ID3',pack('CCC',$tag->{major},0,0),sync_bytes(length($data)),$data or die "Tag konnte nicht geschrieben werden: $!";
        seek($input,$tag->{offset},SEEK_SET) or die "Audio konnte nicht gelesen werden: $!";
        my $left = $tag->{size} - $tag->{offset} - (defined($tail) ? 128 : 0);
        while ($left > 0) {
            my $bytes = take($input,$left > 1024*1024 ? 1024*1024 : $left);
            print {$output} $bytes or die "Audio konnte nicht geschrieben werden: $!";
            $left -= length($bytes);
        }
        print {$output} $tail or die "ID3v1-Tag konnte nicht geschrieben werden: $!" if defined $tail;
        $output->flush or die "Datei konnte nicht geschrieben werden: $!";
        $output->sync or die "Datei konnte nicht synchronisiert werden: $!";
        close $output or die "Datei konnte nicht abgeschlossen werden: $!";
        if ($convert) {
            open my $verify,'<:raw',$temp or die 'Die neue Datei konnte nicht geprüft werden.';
            my $check = read_tag($verify);
            die 'Die Tag-Prüfung ist fehlgeschlagen.' unless $check->{major} == 4 &&
                $check->{offset} == 10 + length($data) &&
                $check->{size} - $check->{offset} == $tag->{size} - $tag->{offset};
            seek($verify,10,SEEK_SET) or die 'Tag konnte nicht geprüft werden.';
            die 'Die Tag-Prüfung ist fehlgeschlagen.' unless take($verify,length($data)) eq $data;
            seek($input,$tag->{offset},SEEK_SET) or die 'Original konnte nicht geprüft werden.';
            my $remaining = $tag->{size} - $tag->{offset};
            while ($remaining) {
                my $length = $remaining > 1024*1024 ? 1024*1024 : $remaining;
                die 'Die Audiodaten stimmen nicht mit dem Original überein.'
                    unless take($verify,$length) eq take($input,$length);
                $remaining -= $length;
            }
        }
        my @now = lstat $path;
        die 'Die Datei wurde während der Bearbeitung verändert.' if !@now || grep { $now[$_] != $before[$_] } (0,1,7,9,10);
        rename $temp,$path or die "Datei konnte nicht ersetzt werden: $!";
        1;
    };
    if (!$ok) {
        my $error = $@;
        close $output if defined $output && defined fileno $output;
        unlink $temp if -e $temp;
        rmdir $temp_dir if defined $temp_dir;
        die $error;
    }
    rmdir $temp_dir if defined $temp_dir;
    return;
}

1;
