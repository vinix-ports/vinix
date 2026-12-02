# Installed kernel boot and fallback

`run.v` installs a kernel onto a disposable GPT disk and compares the boot
partition identity reported by Vinix with the device's actual `rdev`. With an
updater and replacement kernel, it runs the updater in the guest, compares the
two FAT slot contents with their inputs, checks the installed Limine binaries
against the package, and boots the replacement and retained kernel.

## x86-64 results

The fixture at `a24c2bc9b25845c324a569295ee15dd42cc71a78` passed with the
locally built `f9f50c8b6842aaa7bbc91b05f441aad3768c75e2` original kernel and
the replacement kernel and updater from [`vinix-kernel 20261202+f9f50c8b-1`](https://github.com/vinix-ports/vinix-ports/actions/runs/46818878361).
The release signing certificate verified the replacement archive signature.
The fixture booted slot A under BIOS, activated slot B, booted slot B under BIOS
and UEFI, then selected slot A in Limine's configuration and booted it again.
The fixture invokes the updater directly. A vpac upgrade transaction requires
separate verification.

The build box retains the artifacts under `/srv/vinix-build/boot-upgrade.R6UFMp`.
The SHA-256 of `amd64-hosted-upgrade.receipts` is
`444a3d6826493804ff95c102bf37b1c43c04c10f7d7a913e0a9845226b0e3489`.
