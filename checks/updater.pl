use strict;
use warnings;
use Updater;

die 'Version comparison failed' unless Updater::newer('1.0.9','1.0.10');
die 'Downgrade, equal or prerelease accepted' if Updater::newer('1.0.10','1.0.9') ||
    Updater::newer('1.0.3','1.0.3') || Updater::newer('1.0.3','1.1.0-beta');

my $app = 'build/Tagdock.app';
my $installed = Updater::app_version("$app/Contents/Resources");
die 'Built app did not identify itself as arm64' unless length($installed) && Updater::arm64_bundle($app);

my $candidate = (1 + (split /\./,$installed)[0]) . '.0.10';
my $name = "TagDock-v$candidate-macOS-arm64.zip";
my $asset = {
    name=>$name,
    browser_download_url=>"https://github.com/maurodileo/tagdock/releases/download/v$candidate/$name",
    digest=>'sha256:' . ('a' x 64),
};
my $raw = {tag_name=>"v$candidate",assets=>[$asset]};
my $release = Updater::release_info($raw,$installed);
die 'Expected release not found' unless $release->{version} eq $candidate && $release->{digest} eq ('a' x 64);
$asset->{browser_download_url} = "https://example.com/$name";
die 'Mismatched asset accepted' if Updater::release_info($raw,$installed)->{digest};
$raw->{prerelease} = 1;
die 'Prerelease was accepted' if Updater::release_info($raw,$installed);

if ($^O eq 'darwin') {
    system('/usr/bin/codesign','--verify','--deep','-R=identifier "app.tagdock.native"',$app) == 0
        or die 'Updater code signature check failed';
}

print "Updater version ordering, asset selection and app validation passed.\n";
