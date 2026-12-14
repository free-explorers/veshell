# Building and packaging

Veshell has a development bootstrap path and an external-input packaging path.
Both use the Flutter version in `Cargo.toml`; do not substitute an arbitrary
Flutter or Dart executable from `PATH`. See [dependencies](dependencies.md) for
native libraries and [NixOS packaging](nixos.md) for Nix-specific instructions.

## Development

```sh
cargo run
```

Cargo prepares the project-managed `.flutter_sdk`, resolves Dart dependencies,
runs code generation, builds the shell, obtains the matching engine, and builds
the Rust compositor. This path may access the network and writes build outputs
inside the checkout. It is not a hermetic distro build.

For direct code generation, after resolving dependencies:

```sh
cd src/shell
FLUTTER_SUPPRESS_ANALYTICS=true ../../.flutter_sdk/bin/flutter pub get
../../.flutter_sdk/bin/dart --suppress-analytics run build_runner build
```

The suppression flags keep Flutter/Dart from reporting usage analytics; the
automatic pipeline applies the same settings. See [privacy](privacy.md).

With the pinned generator set, codegen needs no source patching. Do not run
pub-get/codegen concurrently in the same shell directory. After forcibly
terminating code generation, rerun `flutter pub get` before the next
invocation.

Rust optimization profiles and Flutter runtime modes are distinct. Standard
`debug`, `profile`, and `release` output directories select the corresponding
Flutter mode. For a custom Cargo profile, set `VESHELL_FLUTTER_MODE` explicitly
to one of those modes. Cargo's `PROFILE` classification is not used to identify
the custom `profile` directory. Inference finds the profile above Cargo's
`build/` directory and supports both `build/<package>-<hash>/out` and
`build/<package>/<hash>/out` layouts, rather than assuming a fixed depth.

## Working on the engine

By default Cargo links a prebuilt engine for the pinned revision. To change the
engine itself, build it from source with `extra/engine/engine.sh`:

```sh
extra/engine/engine.sh sync           # once: sources and dependencies
extra/engine/engine.sh build          # incremental; prints the export below
export VESHELL_LOCAL_ENGINE=../veshell-engine/flutter/engine/src/out/host_debug_unopt
cargo run
```

`sync` clones the Flutter monorepo into `../veshell-engine` (or
`VESHELL_ENGINE_WORKDIR`), creates the `veshell/<flutter_version>` branch at
the engine revision of the pinned SDK, and runs `gclient sync` (tens of GB).
Engine changes are commits on that branch. An existing branch is never moved:
after a Flutter bump, rebase it onto the new revision and sync again.

The prebuilt engine is upstream's at that revision with Veshell's patches
applied. The patches live in
[`free-explorers/flutter-engine`](https://github.com/free-explorers/flutter-engine)
(`patches/`, exported from the branch with `git format-patch`), and its
`PATCHSET` names them. Cargo downloads
`linux-engine-sdk-<mode>-<arch>-<revision>-<patchset>`, with `<patchset>` from
`flutter_engine_patchset` in `Cargo.toml`. When the patches change: export
them, bump `PATCHSET` there and `flutter_engine_patchset` here to the same
value, and run its Engine Release workflow.

`build [debug_unopt|debug|profile|release]` builds only the embedder library;
`debug_unopt` keeps the engine debuggable. `VESHELL_LOCAL_ENGINE` links that
output directory in place, with its own `flutter_embedder.h`, and needs no
prebuilt shell: the SDK builds the shell from the same revision. The variant
must match the Flutter mode, so a `cargo run --release` needs a `release`
engine build.

To try the current work on real hardware, run `make run-tty` from a text
console: it rebuilds the local engine and Veshell, then starts the DRM backend
with its output in `~/veshell.log` (the run before it is kept as
`~/veshell.previous.log`). The command stays the same; what it tries (engine
variant, `RUST_LOG`) is edited in its recipe.

## Offline packaging

Fetch/vendor dependencies and build the shell separately before compiling Rust.
The prepared shell must use the selected engine's matching frontend, platform
kernel, and AOT compiler; equal version strings alone do not establish snapshot
compatibility. Packaging controls that pairing.

When building the shell, use
`--dart-define=VESHELL_POLKIT_HELPER_PATH=/final/path/to/polkit-agent-helper-1`
for distributions with a different fallback helper location. The development
Cargo pipeline accepts the same setting as `VESHELL_POLKIT_HELPER_PATH`.
It must be selected before AOT compilation, not during staging.

Supply both external inputs:

| Variable | Required layout |
| --- | --- |
| `VESHELL_PREBUILT_SHELL` | `lib/libapp.so`, `data/icudtl.dat`, `data/flutter_assets/` |
| `VESHELL_ENGINE_DIR` | `flutter_embedder.h`, `<mode>/libflutter_engine.so` |
| `VESHELL_FLUTTER_MODE` | `debug`, `profile`, or `release`; normally `release` |

Debug bundles need `data/flutter_assets/kernel_blob.bin` instead of `libapp.so`.
The build script validates these files and rejects a shell or engine supplied
alone. With both supplied it does not clone an SDK, run pub/codegen/Flutter, or
download an engine. Cargo dependencies must still be available offline.
Automatic SDK/engine bootstrap is native-only; cross builds require prepared
target artifacts and the usual Rust/native toolchain configuration.

Compile the final runtime paths, never a staging prefix:

```sh
VESHELL_PREBUILT_SHELL=/build/shell \
VESHELL_ENGINE_DIR=/build/engine \
VESHELL_FLUTTER_MODE=release \
VESHELL_LIB_DIR=/usr/lib/veshell \
VESHELL_DATA_DIR=/usr/share/veshell/data \
VESHELL_DEFAULT_CONFIG_DIR=/usr/share/veshell/settings/default \
cargo build --locked --offline --release
```

`VESHELL_LIB_DIR` and `VESHELL_DATA_DIR` must be supplied together and be absolute.
Without installed-path overrides, source/external-bundle builds use their build
outputs and project settings. The default-settings path can also be overridden
at runtime. Engine header, library, architecture, and runtime mode must match;
the file checks are not a complete ABI compatibility test.

## Build identity

`veshell --version` reports the identity embedded in the compositor at
compile time. Two optional build inputs carry the provenance that Cargo cannot
provide:

| Variable | Meaning |
| --- | --- |
| `VESHELL_BUILD_COMMIT` | Source revision, for example `31d7d01` or `31d7d01-dirty` |
| `VESHELL_BUILD_CHANNEL` | Release channel or prerelease id, for example `beta`, `beta.1` or `stable` |

Pass them from the revision actually built; do not copy them from release
metadata that may describe a different tree. Allowed characters are ASCII
letters, digits, `.`, `-`, `_` and `+`; the values are length-limited by the
build script. A build without them reports `commit unknown`, which is expected
for a source tarball or a Nix source set with no checkout.

The build script never runs `git`: Nix source sets and release tarballs have no
`.git`, and a guess could identify the wrong tree or break reproducibility. The
automatic `make` path supplies a best-effort short revision and marks a dirty
checkout, while the Nix flake passes its revision when available. Direct
`cargo build`/`cargo run` builds report an unknown commit unless the variables
are set explicitly. No build timestamp is embedded. Distribution recipes in
`veshell-packaging` should export the same variables from their source pin.

## Staged installation

`make install` only copies prepared artifacts. It does not compile, fetch
dependencies, start services, or invoke sudo. `make package` is an alias for the
same installer.

```sh
make build PREFIX=/usr PROFILE=release
make install PREFIX=/usr DESTDIR=/build/package-root
```

`make build` sets the final library, data, default-settings, and Flutter-mode
variables. For external inputs, export them first; use `CARGO_NET_OFFLINE=true`
to prohibit Cargo network access. Custom Rust profiles require
`FLUTTER_MODE=debug|profile|release` on Make invocations.

`PREFIX` and directory overrides describe the final installation.
`DESTDIR` is used only while copying. The installer includes native shell/plugin
libraries, the embedder engine, AOT code or debug kernel, assets, settings,
session scripts, portal descriptors, the desktop files of Web and Files, and
generated systemd user units.
The unused Flutter GTK runner library is excluded.

Overrides include `BINDIR`, `LIBDIR` (the private Veshell library directory),
`SHAREDIR`, `SESSIONDIR`, `APPLICATIONSDIR`, `PORTALDIR`, and `SYSTEMD_USER_DIR`, as well as `BIN`,
`ENGINE_LIB`, `APP_LIB`, `SHELL_LIB_DIR`, and `DATA_DIR`. `CARGO_TARGET_DIR` and
`TARGET` control Rust output discovery. Unknown architectures need explicit
supported target/artifact configuration rather than silently selecting arm64.
`INSTALL_ENGINE=0` leaves an externally managed engine untouched; the packager
must provide its runtime dependency and loader search path.

For the local build-and-install shortcut:

```sh
make install-local
```

That explicitly builds and uses sudo for installation under `/usr/local`.
Use the same final directory overrides for `sudo make uninstall`.

## Debian and RPM payloads

Build with final `/usr` paths, then stage a fresh payload:

```sh
make build PREFIX=/usr
make stage
cargo deb --no-build
cargo generate-rpm
```

`make stage` uses `build/package-root` by default and refuses a nonempty staging
directory. Both Cargo packaging metadata tables consume its complete `/usr`
payload; package versions come from Cargo's package version. `make deb` and
`make rpm` combine fresh staging with archive generation, but do not build.
Custom installation layouts need corresponding distro packaging metadata.

These are payload-generation helpers, not fully validated distro packages.
Packagers must declare native runtime dependencies and required services,
configure polkit/helper paths, and follow their distro's installation policy.
Do not use Nix-linked binaries as portable Debian/RPM release artifacts.

## Distribution packaging

Ready-to-use recipes for Arch/Manjaro, Fedora and Debian live in
[`veshell-packaging`](https://github.com/free-explorers/veshell-packaging). They
build the Dart shell and the Rust compositor from source and consume only
pinned, checksummed upstream Flutter inputs; the Rust build and `pub get` run
offline against vendored trees. The same recipes explain why Flutter keeps these
packages out of the Debian and Fedora main repositories today.

The embedding engine is Flutter's at the pinned revision with Veshell's patches
(see [Working on the engine](#working-on-the-engine)). It is built from source,
for x86_64 and arm64, in the dedicated `free-explorers/flutter-engine`
repository; its releases are not held in this repository.

## Checks

```sh
bash extra/tests/packaging_install.sh
bash extra/tests/session_teardown.sh
rustc --edition 2021 --test extra/build/config.rs -o /tmp/veshell-build-config-tests
/tmp/veshell-build-config-tests
```

The staging and codegen fixtures do not download an engine or start a desktop.
Set `TEST_ARCHIVES=1` for staging tests to also inspect a Debian archive when
`cargo-deb`, a C compiler, and Debian archive tools are available.
