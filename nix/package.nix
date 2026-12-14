# Call with explicit flutterSdk, shellBundle, flutterEngine and cargoHash.
# flutterSdk must match Cargo.toml; the bundle and engine must be built from
# that SDK's engine revision for the host architecture, in release mode.
# shellBundle contains lib/libapp.so and data/{icudtl.dat,flutter_assets}.
# flutterEngine contains flutter_embedder.h and release/libflutter_engine.so.
# cargoHash is the real fetchCargoVendor hash for Cargo.lock (including Smithay).
# It is deliberately mandatory: no dependencies are fetched during evaluation
# and no placeholder hashes or alternate Flutter versions are supplied here.
# Requires the offline build-script inputs VESHELL_PREBUILT_SHELL and
# VESHELL_ENGINE_DIR, and compile-time VESHELL_DATA_DIR support in the source.
{
  lib,
  stdenv,
  rustPlatform,
  pkg-config,
  makeWrapper,
  autoPatchelfHook,
  wayland,
  libinput,
  libdisplay-info,
  # libdisplay-info-sys 0.3 accepts libdisplay-info < 0.4. nixpkgs keeps 0.3
  # under this name once its libdisplay-info moves on; before that, the
  # default one is 0.3.
  libdisplay-info_0_3 ? libdisplay-info,
  seatd,
  libgbm,
  libGL,
  libepoxy,
  libxkbcommon,
  pixman,
  udev,
  openssl,
  pam,
  pipewire,
  gst_all_1,
  gtk4,
  webkitgtk_6_0,
  glib-networking,
  gsettings-desktop-schemas,
  fontconfig,
  makeFontsConf,
  roboto,
  noto-fonts,
  noto-fonts-cjk-sans,
  noto-fonts-color-emoji,
  libpulseaudio,
  vulkan-loader,
  xwayland,
  systemd,
  dbus,
  xdg-utils,
  bash,
  coreutils,
  gnugrep,
  gawk,
  procps,
  glibc,
  flutterSdk,
  shellBundle,
  flutterEngine,
  cargoHash,
  buildCommit ? null,
  buildChannel ? null,
}:
let
  manifest = builtins.fromTOML (builtins.readFile ../Cargo.toml);
  runtimeFonts = [ roboto noto-fonts noto-fonts-cjk-sans noto-fonts-color-emoji ];
  fontsConf = makeFontsConf { fontDirectories = runtimeFonts; };
  runtimeLibraries = [
    wayland
    libGL
    vulkan-loader
    libpulseaudio
    fontconfig
    libepoxy
    stdenv.cc.cc.lib
  ];
  runtimePrograms = [
    xwayland
    systemd
    dbus
    xdg-utils
    fontconfig
    bash
    coreutils
    gnugrep
    gawk
    procps
    glibc.bin
  ];
in
assert lib.assertMsg (flutterSdk.version == manifest.package.metadata.flutter_version)
  "Veshell requires the Flutter SDK pinned in Cargo.toml; supply a matching flutterSdk.";
assert lib.assertMsg (cargoHash != "") "Veshell requires a real cargoHash.";
rustPlatform.buildRustPackage {
  pname = "veshell";
  version = manifest.package.version;

  src = (import ./sources.nix { inherit lib; }).compositor;
  inherit cargoHash;

  nativeBuildInputs = [
    pkg-config
    rustPlatform.bindgenHook
    makeWrapper
    autoPatchelfHook
  ];
  buildInputs = [
    wayland
    libinput
    libdisplay-info_0_3
    seatd
    libgbm
    libxkbcommon
    pixman
    udev
    openssl
    pam
    pipewire
    gst_all_1.gstreamer
    gst_all_1.gst-plugins-base
    gtk4
    webkitgtk_6_0
  ] ++ runtimeLibraries;

  # Tests require a session bus and graphical/seat resources.
  doCheck = false;
  strictDeps = true;

  preBuild = ''
    export CARGO_TARGET_DIR="$PWD/target"
    test -f ${flutterEngine}/flutter_embedder.h
    test -f ${flutterEngine}/release/libflutter_engine.so
    test -f ${shellBundle}/lib/libapp.so
    test -f ${shellBundle}/data/icudtl.dat
    test -d ${shellBundle}/data/flutter_assets
    export VESHELL_PREBUILT_SHELL=${shellBundle}
    export VESHELL_ENGINE_DIR=${flutterEngine}
    export VESHELL_LIB_DIR="$out/lib/veshell"
    export VESHELL_DATA_DIR="$out/share/veshell/data"
    export VESHELL_DEFAULT_CONFIG_DIR="$out/share/veshell/settings/default"
    ${lib.optionalString (buildCommit != null) ''
      export VESHELL_BUILD_COMMIT=${lib.escapeShellArg buildCommit}
    ''}
    ${lib.optionalString (buildChannel != null) ''
      export VESHELL_BUILD_CHANNEL=${lib.escapeShellArg buildChannel}
    ''}
  '';

  installPhase = ''
    runHook preInstall
    make install PREFIX="$out" PROFILE=release INSTALL_ENGINE=0 \
      BIN="target/${stdenv.hostPlatform.rust.rustcTarget}/release/veshell" \
      APP_LIB="${shellBundle}/lib/libapp.so" DATA_DIR="${shellBundle}/data" \
      SYSTEMD_USER_DIR="$out/lib/systemd/user" PAMDIR="$out/etc/pam.d"
    chmod -R u+w "$out/lib/veshell"
    # Keep engine bytes in the independently published runtime closure.
    ln -s ${flutterEngine}/release/libflutter_engine.so "$out/lib/veshell/libflutter_engine.so"
    substituteInPlace "$out/bin/veshell-session" \
      --replace-fail '#!/bin/sh' '#!${bash}/bin/bash'
    patchShebangs "$out/bin"
    runHook postInstall
  '';

  postFixup = ''
    wrapProgram "$out/bin/veshell" \
      --set-default VESHELL_BROWSER_HELPER "$out/libexec/veshell-browser" \
      --set-default FONTCONFIG_FILE "${fontsConf}" \
      --set VESHELL_DEFAULT_CONFIG_DIR "$out/share/veshell/settings/default" \
      --prefix PATH : ${lib.makeBinPath runtimePrograms} \
      --prefix LD_LIBRARY_PATH : "$out/lib/veshell:/run/opengl-driver/lib:${lib.makeLibraryPath runtimeLibraries}" \
      --prefix GST_PLUGIN_SYSTEM_PATH_1_0 : "${lib.makeSearchPath "lib/gstreamer-1.0" [ gst_all_1.gst-plugins-base gst_all_1.gst-plugins-good ]}"
    # The Browser's helper (`veshell browser`, started by the compositor with
    # its environment) also gets what WebKitGTK reads at run time (TLS,
    # GSettings schemas); the applications the session starts do not.
    makeWrapper "$out/bin/.veshell-wrapped" "$out/libexec/veshell-browser" \
      --prefix GIO_EXTRA_MODULES : "${glib-networking}/lib/gio/modules" \
      --prefix XDG_DATA_DIRS : "${gsettings-desktop-schemas}/share/gsettings-schemas/${gsettings-desktop-schemas.name}:${gtk4}/share/gsettings-schemas/${gtk4.name}"
    for program in veshell-session veshell-session-stop; do
      wrapProgram "$out/bin/$program" \
        --prefix PATH : "$out/bin:${lib.makeBinPath runtimePrograms}"
    done
  '';

  passthru = {
    inherit flutterSdk shellBundle flutterEngine runtimeFonts;
    providedSessions = [ "veshell" ];
  };
  meta = {
    description = manifest.package.description;
    homepage = manifest.package.repository;
    license = lib.licenses.gpl3Plus;
    platforms = [ "x86_64-linux" ];
    mainProgram = "veshell";
  };
}
