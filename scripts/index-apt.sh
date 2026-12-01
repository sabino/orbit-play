#!/usr/bin/env bash
set -euo pipefail

repo=$(realpath "${1:?Usage: index-apt.sh DIRECTORY KEY_FINGERPRINT}")
key=${2:?Specify the APT signing fingerprint}
cd "$repo"
export LC_ALL=C
umask 022
shopt -s nullglob
packages=(debs/*.deb)
(( ${#packages[@]} > 0 )) || { echo 'No .deb packages found' >&2; exit 1; }
dpkg-scanpackages --multiversion debs /dev/null > Packages
gzip -n -9c Packages > Packages.gz
bzip2 -9c Packages > Packages.bz2
cat > Release <<RELEASE
Origin: Orbit Play
Label: Orbit Play
Suite: stable
Codename: stable
Date: $(date -Ru)
Architectures: iphoneos-arm
Description: Orbit Play for rootful iOS 9
RELEASE
for spec in 'MD5Sum md5sum' 'SHA1 sha1sum' 'SHA256 sha256sum' 'SHA512 sha512sum'; do
    read -r field hash <<< "$spec"
    printf '%s:\n' "$field" >> Release
    for index in Packages Packages.gz Packages.bz2; do
        checksum=$("$hash" "$index")
        printf ' %s %s %s\n' "${checksum%% *}" "$(stat -c %s "$index")" "$index" >> Release
    done
done
gpg --batch --yes --local-user "$key" --digest-algo SHA256 --output InRelease --clearsign Release
gpg --batch --yes --local-user "$key" --digest-algo SHA256 --armor --output Release.gpg --detach-sign Release
gpg --batch --yes --output orbit-apt-key.gpg --export "$key"
gpg --batch --yes --armor --output orbit-apt-key.asc --export "$key"
