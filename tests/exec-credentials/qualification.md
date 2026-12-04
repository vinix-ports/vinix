# Executable credentials qualification

Source: `506e8c4c130bc2841f84911ad6e4ef413fb3957e`, based on
`7037c94f9d036dbffa62854850911b98c15d66ed`.

The x86_64 kernel passed all 13 cases in `tests/exec-credentials/guest.v`
in a native Vinix QEMU guest: ordinary, setuid, setgid, both, no_new_privs,
nosuid through paths and executable descriptors, setuid through a descriptor,
group-execute gating, saved IDs replacement, failed-exec rollback, script-bit
suppression, and secure dynamic loading. Each case checks effective, real,
saved and filesystem IDs, supplementary groups, auxiliary-vector IDs and
AT_SECURE, and actual protected-file access.

The same kernel passed the native Polkit authority fixture with automatic
D-Bus activation and its setuid helper. It exercises active and inactive local
subjects, a normal rejection for an unknown session, and seat movement.
It does not qualify a password conversation or an authentication agent.

Both architecture kernels compiled and linked. AArch64 has not run the
credential guest. User namespace transitions and explicit Polkit pidfd
subjects are not qualified by these fixtures.

Evidence is external on `root@193.24.208.170`:

| Bundle | Adjacent SHA256SUMS digest |
| --- | --- |
| `/srv/vinix-build/kde-ports/setid-guest/first` | `8f5f073dbf002ecc69e2a44c1243b999346712503a64694f6c8a6f5ebcf833ee` |
| `/srv/vinix-build/kde-ports/auth-session-guest/authority-8` | `78930e7e7a731b437899f0887b70c485c0957f4949e12e2db04f7247083c19fc` |

The bundles retain the kernel, image, serial output and command log. The
credential bundle also contains the committed source patch and systemd journal.
Frozen source and binaries are in `kernel-setid-artifacts` under the same state
directory. The x86_64 kernel SHA256 is
`4dd15c16c39d515925e92ef28215dd90bd4bafad87c013c71d49f75cabaf55cf`;
the AArch64 kernel SHA256 is
`726198f1a539a0a72323423043855770826fba3dd1e8b8ae6c746e1c8785e299`.

The preparation helper was also compiled and rerun against the pinned source
cache, including hidden files. `cc-runtime` is a real pristine source directory
so architecture copies cannot alias a shared symlink. No generated evidence or
binaries are tracked in Git.

## Descriptor range follow-up

Source `58466625ee39e3fd67884e6ac31950af52b80368` accepts
`CLOSE_RANGE_UNSHARE` when a lone thread already owns its descriptor table.
Requests to split a table shared by threads still fail before closing files.
Both architecture kernels compiled and linked. The x86_64 guest passed all
three range cases (CLOEXEC/invalid flags, fork-child closure preserving the
parent, and refusal of a shared table) and repeated all 13 credential cases.

The newer x86_64 ELF SHA256 is
`cd7501a519ea0f0266950f624e2838d43c181dfccd02593429536ec466d757ea`;
the newer AArch64 ELF SHA256 is
`b7b16c54baea30c3c73bb714023a1a68c489396124847c0d743880f399c8215a`.
They are retained in `/srv/vinix-build/kde-ports/kernel-close-range-artifacts`.
There is no AArch64 guest qualification yet.

Complete file and symlink manifests accompany these external bundles:

| Bundle under `/srv/vinix-build/kde-ports/setid-guest/` | `.complete.SHA256SUMS` digest |
| --- | --- |
| `close-range-1` | `923c62bd79f0fcd6f5383ce947d10b8912041501389378fa627ea58642e5df04` |
| `second` | `23cc35c4340eded526f5ca1d005f4b699e7f2538386eaef40a3d17a6a81b7eba` |

These tests qualify descriptor handling. Full native PAM authentication remains
a separate requirement; they do not establish that its conversation completes.
