# Vinix AirDrop window smoke test

Cross-compile this V fixture as a static Linux executable against the same
musl sysroot as the desktop. Run it in a disposable Vinix guest with the
matching AirDrop client at `/usr/bin/vinix-airdrop`, `/dev`, and a writable
`/tmp`. When installed at `/sbin/init`, the fixture powers off the guest
after the test. A fixture runner can also call it and check its exit status.

The fixture launches the installed client with the compositor's app pipes.
It checks the first window, the receive folder from the desktop profile,
the result of turning discovery on and off, and clean process exit. The
serial log reports `AIRDROP-UI PASS` when all checks pass.

The transfer tests live in `desktop/airdrop/transfer_test.v`. The AirDrop
builder's `test` mode runs them on the host. Its `arm64-test` and
`amd64-test` modes build the same tests as standalone guest executables.
