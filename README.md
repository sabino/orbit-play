# Orbit Play

Orbit Play is an independent, open-source Xbox Cloud Gaming client for 32-bit iPads. The first public build targets rootful iOS 9 and has been developed on an original iPad mini running iOS 9.3.5. It uses native H.264 playback and provides adjustable touch controls, a searchable game library, favorites, account switching, and per-session streaming statistics.

[Install and usage guide](https://sabino.pro/orbit-play/) · [Releases and matching source archives](https://github.com/sabino/orbit-play/releases) · [Report an issue](https://github.com/sabino/orbit-play/issues)

## Screenshots

[![Orbit Play game library in Big Picture with an offline sample catalog](https://sabino.pro/orbit-play/media/big-picture.jpg)](https://sabino.pro/orbit-play/#preview)

[Browse four screenshots and a silent walkthrough](https://sabino.pro/orbit-play/#preview). These were captured on the original iPad mini using an offline sample library with fictional games.

## Install with Zebra or Cydia

1. On the jailbroken iPad, open **Sources** in Zebra or Cydia and add `https://sabino.pro/orbit-play/apt/`.
2. Refresh the source, search for **Orbit Play**, and install it. The package ID is `pro.sabino.xcloud-ipad`. An installation from the older development build can be upgraded in place.
3. Open Orbit Play. Follow the Microsoft device-code prompt on a modern browser, then return to the iPad and choose a game. Availability depends on your Microsoft account, region, and Xbox Cloud Gaming eligibility.

If the icon does not appear, refresh the icon cache using your package manager or reboot into your normal jailbreak environment. On the first-generation iPad mini, start with 720p at 30 fps. The Xbox service chooses the delivered quality.

### Package verification

The APT feed publishes signed `InRelease` and `Release.gpg` files. Its [public key](https://sabino.pro/orbit-play/apt/orbit-apt-key.gpg) has fingerprint `3A80 E020 02F6 5744 1C55 7398 8391 E86F 7AA6 AA95`. Some package managers may require separate key enrollment. Download the key over HTTPS and verify its fingerprint before importing it. A recent APT CLI can use a source-specific key under a path readable by its download user.

```text
deb [signed-by=/usr/share/keyrings/orbit-apt-key.gpg] https://sabino.pro/orbit-play/apt/ ./
```

Cydia’s APT 0.7 can verify the detached `Release.gpg` signature using a trusted keyring. If it prompts for the key, a device administrator can import the verified key with `apt-key add /path/to/orbit-apt-key.gpg`. A direct `.deb` with published SHA-256 checksums is available from the [release page](https://github.com/sabino/orbit-play/releases). A `firmware` virtual package and `uikittools` are required. The app does not require AppSync for the rootful APT install.

### IPA availability

Each release also provides an **unsigned ARMv7 IPA**. It is an input for personal Apple signing. You need a signing tool that supports iOS 9 and 32-bit binaries, an Apple development certificate, and an eligible provisioning profile for your device. Orbit's jailbreak entitlements are stripped from this archive. An installation profile alone cannot sign or install the app on stock iOS. Stock iOS installation and streaming have yet to be validated.

## Build from source

Use a Linux ARMv7 cctools/clang toolchain with iOS 9.3 and 10.3 SDKs and `ldid`. Obtain the Apple SDKs separately. The build also uses CMake, Git, patch tools, Python 3, `dpkg-deb`, and `zip`.

```sh
export IPAD_TOOLCHAIN=/path/to/armv7-toolchain
ios/build-deps.sh
ios/build.sh
scripts/package.sh build/ios/XboxCloud.app build/dist
```

The release's `orbit-play-0.5.0-source.tar.gz` includes the full matching project and all five pinned dependency trees. To build with its bundled sources, set `ORBIT_DEPS_SOURCE` to the extracted `deps-source` directory before running `ios/build-deps.sh`. The binary's `--check-webrtc` argument can test local SDP generation on a jailbroken iPad without account credentials.

[Feature guide and limitations](ios/README.md) · [Dependency pins and license notices](packaging/THIRD-PARTY.md) · [Release instructions](packaging/RELEASE.md)

## License and affiliation

Orbit Play is based on [green-nx](https://github.com/rmrf404/green-nx) at revision `b52dd73` and distributed under its [GNU GPL version 3 license](LICENSE). Xbox and Xbox Cloud Gaming identify Microsoft's services. Orbit Play is an independent client and has no affiliation with Microsoft.

## Legacy HTTPS troubleshooting

APT needs a current CA bundle to validate the Pages connection. If it reports `No system certificates available`, install the CA bundle provided by your jailbreak bootstrap. With a current PEM bundle already on the device, you can also configure it only for this host in APT 2.x:

```text
Acquire::https::sabino.pro::CAInfo "/path/to/current/ca-bundle.pem";
```

The signed feed and the direct `.deb` use the same package. For a device whose package manager cannot negotiate HTTPS, fetch the `.deb` and `SHA256SUMS` on a current computer, verify the checksum, and transfer the package to the iPad for installation. Keep certificate verification enabled.
