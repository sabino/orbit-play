# Third-party source and licenses

Orbit Play preserves the GPL version 3 license of [green-nx](https://github.com/rmrf404/green-nx/tree/b52dd73). The iPad fork keeps its shared authentication, catalog, signaling, and streaming code. The original UIKit icon is included under the project license. The vendored nlohmann JSON header includes its MIT license notice.

| Linked dependency | Source revision | Notices |
| --- | --- | --- |
| [libpeer](https://github.com/sepfy/libpeer) | `9319aa434cb9e893faed0293ba9d2a21eca59c8b` | [MIT](licenses/libpeer.txt) |
| [Mbed TLS](https://github.com/Mbed-TLS/mbedtls) | `1873d3bfc2da771672bd8e7e8f41f57e0af77f33` | [Apache 2.0](licenses/mbedtls.txt) |
| [libsrtp](https://github.com/cisco/libsrtp) | `90d05bf8980d16e4ac3f16c19b77e296c4bc207b` | [BSD](licenses/libsrtp.txt) |
| [usrsctp](https://github.com/sctplab/usrsctp) | `01cc4e042e2235b29d9d489d89728a6f9ac063ed` | [BSD](licenses/usrsctp.txt) |
| [Opus](https://github.com/xiph/opus) | `ddbe48383984d56acd9e1ab6a090c54ca6b735a6` (v1.5.2) | [BSD](licenses/opus.txt) · [Patent notice](licenses/opus-patents.txt) |

The source archive includes the pinned trees before modification. `ios/build-deps.sh` applies the included libpeer patch and enables DTLS-SRTP in Mbed TLS. The Apple system libraries are linked from the SDK and supplied by the operating system.
