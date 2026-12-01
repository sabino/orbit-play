# Publish a release

1. Update `CFBundleShortVersionString` and `CFBundleVersion` in `ios/Info.plist`.
2. Build the pinned dependencies and app using the repository instructions. Run `scripts/package.sh build/ios/XboxCloud.app build/dist`.
3. Put the gzip-compressed `.deb` in `docs/apt/debs/`. Run `scripts/index-apt.sh docs/apt <signing-fingerprint>` with the project signing key available to GnuPG. Keep the secret key outside the checkout. `Packages.bz2` serves legacy clients and `InRelease` serves recent APT.
4. Validate the signed feed and install it on a rootful iPad. Commit the updated feed. GitHub Pages publishes `main:/docs` directly.
5. Publish a GitHub release tagged at the same revision. Attach the `.deb`, unsigned IPA, SHA-256 checksums, and matching source archive. To create that archive, export this tag (excluding the generated Pages files) and place clean Git exports of the pinned dependencies in `deps-source/libpeer`, `deps-source/libpeer/third_party/{mbedtls,libsrtp,usrsctp}`, and `deps-source/opus`. See the dependency pin table for commits.

The package scripts update the Home Screen entry with `uicache`. Package removal does not delete saved preferences, data, or keychain entries.
