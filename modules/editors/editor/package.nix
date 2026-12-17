# Grok Build desktop (Agents Window), the official Linux deb.
# Download page: https://grok.com/product/download (links go through
# https://api2.cursor.sh/updates/download/golden/linux-x64-deb/cursor/3.34).
# No checksum is published upstream; the hash below was computed from the
# downloaded deb (SRI sha256-ImK02MqGNbSC65UtHOET4+5KpTW/QezbwqHh+L2f8s0=).
{
  lib,
  # Add native Wayland flags to the launcher wrapper. Off by default, so the
  # app keeps whatever platform Electron picks (XWayland on a Wayland session
  # unless flags are passed). Set by the module's wayland option.
  waylandSupport ? false,
  stdenv,
  fetchurl,
  dpkg,
  autoPatchelfHook,
  makeWrapper,
  wrapGAppsHook3,
  alsa-lib,
  at-spi2-atk,
  at-spi2-core,
  atk,
  cairo,
  cups,
  dbus,
  expat,
  gdk-pixbuf,
  glib,
  gtk3,
  libGL,
  libdrm,
  libgbm,
  libglvnd,
  libnotify,
  libsecret,
  libuuid,
  libxkbcommon,
  mesa,
  nspr,
  nss,
  pango,
  systemd,
  wayland,
  libx11,
  libxscrnsaver,
  libxcomposite,
  libxcursor,
  libxdamage,
  libxext,
  libxfixes,
  libxi,
  libxrandr,
  libxrender,
  libxtst,
  libxcb,
  libxkbfile,
  libxshmfence,
}:

stdenv.mkDerivation rec {
  pname = "grok-build-desktop";
  version = "3.35.4";

  src = fetchurl {
    url = "https://downloads.cursor.com/production/212f328bc5d0111a7380463c78912885b648b440/linux/x64/deb/amd64/deb/cursor_${version}_amd64.deb";
    hash = "sha256-ImK02MqGNbSC65UtHOET4+5KpTW/QezbwqHh+L2f8s0=";
  };

  nativeBuildInputs = [
    dpkg
    autoPatchelfHook
    makeWrapper
    wrapGAppsHook3
  ];

  buildInputs = [
    alsa-lib
    at-spi2-atk
    at-spi2-core
    atk
    cairo
    cups
    dbus
    expat
    gdk-pixbuf
    glib
    gtk3
    libGL
    libdrm
    libgbm
    libglvnd
    libnotify
    libsecret
    libuuid
    libxkbcommon
    mesa
    nspr
    nss
    pango
    stdenv.cc.cc
    systemd
    wayland
    libx11
    libxscrnsaver
    libxcomposite
    libxcursor
    libxdamage
    libxext
    libxfixes
    libxi
    libxrandr
    libxrender
    libxtst
    libxcb
    libxkbfile
    libxshmfence
  ];

  unpackPhase = ''
    runHook preUnpack
    # Not dpkg-deb -x: the deb ships chrome-sandbox setuid, and restoring
    # that mode fails inside the build sandbox.
    dpkg-deb --fsys-tarfile "$src" | tar -x --no-same-permissions --no-same-owner
    runHook postUnpack
  '';

  installPhase = ''
    runHook preInstall

    mkdir -p "$out/lib" "$out/share/applications" "$out/share/pixmaps" "$out/share/mime/packages"
    cp -a usr/share/cursor "$out/lib/grok-build"
    chmod 0755 "$out/lib/grok-build/chrome-sandbox" || true

    # Desktop files are renamed so they never collide with cursor.desktop
    # from pkgs.code-cursor on hosts that still install it.
    cp usr/share/applications/cursor.desktop "$out/share/applications/grok-build.desktop"
    cp usr/share/applications/cursor-url-handler.desktop "$out/share/applications/grok-build-url-handler.desktop"
    substituteInPlace "$out/share/applications/grok-build.desktop" \
      --replace-fail "/usr/share/cursor/cursor" "grok-build"
    substituteInPlace "$out/share/applications/grok-build-url-handler.desktop" \
      --replace-fail "/usr/share/cursor/cursor" "grok-build"

    cp usr/share/pixmaps/co.anysphere.cursor.png "$out/share/pixmaps/"
    # The app also ships a cursor command. Do not expose it: kiss must have
    # no other provider of cursor once code-cursor is removed, and nothing
    # should shadow a cursor binary from elsewhere.
    test ! -e "$out/bin/cursor"

    cp usr/share/mime/packages/cursor-workspace.xml "$out/share/mime/packages/grok-build-workspace.xml"

    runHook postInstall
  '';

  dontWrapGApps = true;

  preFixup = ''
    gappsWrapperArgs+=(
      --prefix LD_LIBRARY_PATH : "${lib.makeLibraryPath [ libglvnd libGL ]}:/run/opengl-driver/lib"
      --set __EGL_VENDOR_LIBRARY_DIRS /run/opengl-driver/share/glvnd/egl_vendor.d
    )
  '' + lib.optionalString waylandSupport ''
      # Force native Wayland instead of XWayland. The X11 libraries stay in
      # buildInputs so XWayland remains available as a fallback.
      gappsWrapperArgs+=(
        --add-flags "--ozone-platform=wayland --enable-features=WaylandLinuxDrmSyncobj,WaylandWindowDecorations --enable-wayland-ime --wayland-text-input-version=3"
      )
  '';

  postFixup = ''
    makeWrapper "$out/lib/grok-build/bin/grok-build" "$out/bin/grok-build" "''${gappsWrapperArgs[@]}"
  '';

  meta = {
    description = "Grok Build desktop app (Agents Window and editor)";
    homepage = "https://grok.com/product/download";
    license = lib.licenses.unfree;
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
    platforms = [ "x86_64-linux" ];
    mainProgram = "grok-build";
  };
}
