#!/usr/bin/env bash
# cutefish-compositor fork — one-line installer.
#
#   curl -fsSL https://raw.githubusercontent.com/selahaddinFurkanYildirim/cutefish-compositor-CustomRes/main/install.sh | bash
#
# Clones this fork, builds Release (using the system build dependencies
# when they are complete, otherwise a local sysroot; the system is not
# modified for building) and installs to /usr with sudo. Re-running
# updates the checkout in place. The
# cutefish-compositor apt package is then held so upgrades do not overwrite
# the fork build (undo with: sudo apt-mark unhold cutefish-compositor).
#
# Overrides: CUTEFISH_FORK_HOME (work directory), CUTEFISH_FORK_REPO,
# CUTEFISH_FORK_BRANCH, CUTEFISH_FORK_TAG (prebuilt release tag),
# CUTEFISH_FORK_NO_PREBUILD=1 (always build from source).
# CUTEFISH_FORK_NO_DEPS=1 skips the runtime dependency install.
# --build-only stops before installing.
# Uninstalling is uninstall.sh's job.
set -euo pipefail

WORKDIR="${CUTEFISH_FORK_HOME:-${XDG_DATA_HOME:-$HOME/.local/share}/cutefish-compositor-fork}"
SRC="$WORKDIR/src"
SYSROOT="$WORKDIR/sysroot"
DEBDIR="$WORKDIR/debs"
BUILD="$WORKDIR/build"
REPO_URL="${CUTEFISH_FORK_REPO:-https://github.com/selahaddinFurkanYildirim/cutefish-compositor-CustomRes.git}"
BRANCH="${CUTEFISH_FORK_BRANCH:-main}"

SKIP_INSTALL=0
case "${1:-}" in
    --build-only) SKIP_INSTALL=1 ;;
    --help | -h)
        echo "Usage: install.sh [--build-only]"
        echo "Work directory: $WORKDIR (override with CUTEFISH_FORK_HOME)"
        exit 0
        ;;
    "") ;;
    *)
        echo "Unknown argument: $1" >&2
        exit 2
        ;;
esac

step() { printf '\n==> %s\n' "$*"; }

# Runtime libraries the compositor links against that are not
# bundled (the GL stack, libc, and friends whose sonames are
# stable). Installed with whichever package manager the distro
# uses, so a machine without the cutefish packages gets the same
# one-command install as one with them.
install_runtime_deps() {
    [ "${CUTEFISH_FORK_NO_DEPS:-0}" = "1" ] && return 0
    step "Installing runtime dependencies"
    if command -v pacman >/dev/null 2>&1; then
        sudo pacman -Sy --needed --noconfirm \
            wayland mesa seatd libinput systemd-libs libxkbcommon \
            harfbuzz freetype2 fontconfig icu libxcb pipewire \
            gdk-pixbuf2 xorg-xwayland adwaita-icon-theme pam polkit
    elif command -v dnf >/dev/null 2>&1; then
        sudo dnf install -y \
            wayland libdrm mesa-libgbm mesa-libEGL mesa-libGLES \
            libseat libinput systemd-libs libxkbcommon harfbuzz \
            freetype fontconfig libicu libxcb pipewire gdk-pixbuf2 \
            xwayland adwaita-icon-theme pam polkit
    elif command -v apt-get >/dev/null 2>&1; then
        sudo apt-get update -qq
        sudo apt-get install -y --no-install-recommends \
            libwayland-server0 libdrm2 libgbm1 libegl1 libgles2 \
            libseat1 libinput10 libudev1 libxkbcommon0 libharfbuzz0b \
            libfontconfig1 libfreetype6 libxcb1 libxcb-composite0 \
            libxcb-xfixes0 libxcb-shape0 libxcb-sync1 libxcb-render0 \
            libpipewire-0.3-0 libpam0g xwayland adwaita-icon-theme \
            polkitd \
            || printf 'Warning: some apt runtime dependencies failed to install.\n' >&2
    else
        printf 'Warning: no supported package manager found (pacman/dnf/apt);\ninstall the runtime libraries manually.\n' >&2
    fi
}

portal_note() {
    printf '\nNote: if screen recording (OBS, portal screencast) stops working after\nthis install, the portal backend is still connected to the previous\ncompositor. Restart it (or log out and back in):\n'
    printf '  systemctl --user restart xdg-desktop-portal-cutefish\n'
}

# The compositor's frame thread raises its own scheduling priority
# (a modest nice drop at start, then a late SCHED_FIFO once the
# session is up) so animations stay smooth under full CPU load from
# clients. Both need a little headroom in the login limits: grant
# it in a pam_limits drop-in for the user who logs in. Takes effect
# at the next login; uninstall.sh removes the file again.
install_limits() {
    local user="${SUDO_USER:-${USER:-}}"
    [ -n "$user" ] && [ "$user" != "root" ] || return 0
    printf '+ sudo tee /etc/security/limits.d/10-cutefish-compositor.conf (rtprio 10, nice -5 for %s)\n' "$user"
    if ! printf '%s - rtprio 10\n%s - nice -5\n' "$user" "$user" \
            | sudo tee /etc/security/limits.d/10-cutefish-compositor.conf >/dev/null; then
        printf 'Warning: could not write the priority limits file; frame\npriority will stay best-effort only.\n' >&2
    fi
}

# --- Prebuilt fast path ---------------------------------------------------------
# Downloads the published release tree instead of compiling. The
# portable bundle (cutefish libraries bundled) is tried first — it
# is the one that works on distros without cutefish packages — then
# the plain tree. Any failure falls through to the source build.
PREBUILT_TAG="${CUTEFISH_FORK_TAG:-fork-2026.12.31c}"
if [ "$SKIP_INSTALL" = "0" ] && [ "$(uname -m)" = "x86_64" ] \
        && [ "${CUTEFISH_FORK_NO_PREBUILD:-0}" != "1" ]; then
    PREBUILT_DIR="$WORKDIR/prebuilt-$PREBUILT_TAG"
    # Asset for this distro family first: the archlinux bundle
    # (cutefish libraries bundled) on pacman systems, the plain
    # debian tree on apt systems, the bundle everywhere else.
    ARCH_ASSET="cutefish-compositor-$PREBUILT_TAG-archlinux-x86_64.tar.gz"
    DEBIAN_ASSET="cutefish-compositor-$PREBUILT_TAG-debian-x86_64.tar.gz"
    if command -v pacman >/dev/null 2>&1; then
        PREBUILT_CANDIDATES="$ARCH_ASSET $DEBIAN_ASSET"
    elif command -v apt-get >/dev/null 2>&1; then
        PREBUILT_CANDIDATES="$DEBIAN_ASSET $ARCH_ASSET"
    else
        PREBUILT_CANDIDATES="$ARCH_ASSET $DEBIAN_ASSET"
    fi
    for PREBUILT_ASSET in $PREBUILT_CANDIDATES; do
        step "Trying prebuilt release $PREBUILT_TAG ($PREBUILT_ASSET)"
        mkdir -p "$PREBUILT_DIR"
        PREBUILT_ROOT="$PREBUILT_DIR/root-${PREBUILT_ASSET%.tar.gz}"
        mkdir -p "$PREBUILT_ROOT"
        if curl -fsSL --retry 3 -o "$PREBUILT_DIR/$PREBUILT_ASSET" \
                "https://github.com/selahaddinFurkanYildirim/cutefish-compositor-CustomRes/releases/download/$PREBUILT_TAG/$PREBUILT_ASSET" 2>/dev/null \
                && tar -xzf "$PREBUILT_DIR/$PREBUILT_ASSET" -C "$PREBUILT_ROOT" \
                && [ -x "$PREBUILT_ROOT/usr/bin/cutefish-compositor" ]; then
            install_runtime_deps
            step "Installing prebuilt package (sudo password may be asked)"
            # Show every privileged command before sudo asks for a password, so
            # the user sees exactly what is about to run.
            printf '%s\n' \
                "+ sudo install -m 0755 \"$PREBUILT_ROOT/usr/bin/cutefish-compositor\" /usr/bin/cutefish-compositor.new" \
                "+ sudo mv /usr/bin/cutefish-compositor.new /usr/bin/cutefish-compositor" \
                "+ sudo tar --no-same-owner --exclude='./usr/bin/cutefish-compositor' --exclude='usr/bin/cutefish-compositor' -xzf \"$PREBUILT_DIR/$PREBUILT_ASSET\" -C /" \
                "+ sudo apt-mark hold cutefish-compositor"
            # A running compositor cannot be overwritten in place; rename over
            # it, then lay down the rest of the tree around it.
            sudo install -m 0755 "$PREBUILT_ROOT/usr/bin/cutefish-compositor" \
                /usr/bin/cutefish-compositor.new
            sudo mv /usr/bin/cutefish-compositor.new /usr/bin/cutefish-compositor
            sudo tar --no-same-owner --exclude='./usr/bin/cutefish-compositor' \
                --exclude='usr/bin/cutefish-compositor' \
                -xzf "$PREBUILT_DIR/$PREBUILT_ASSET" -C /
            sudo apt-mark hold cutefish-compositor >/dev/null 2>&1 || true
            install_limits
            step "Installed prebuilt $PREBUILT_TAG. Log out and back in for the new compositor to start."
            portal_note
            exit 0
        fi
        step "Prebuilt $PREBUILT_ASSET unavailable; trying next"
    done
    step "Prebuilt unavailable; falling back to building from source"
fi

# --- 1. Source ------------------------------------------------------------------
step "Fetching fork source ($REPO_URL @ $BRANCH)"
if [ -d "$SRC/.git" ]; then
    git -C "$SRC" fetch --depth 1 origin "$BRANCH" >/dev/null 2>&1 || git -C "$SRC" fetch origin "$BRANCH"
    git -C "$SRC" reset --hard FETCH_HEAD >/dev/null
else
    rm -rf "$SRC"
    git clone --depth 1 --branch "$BRANCH" "$REPO_URL" "$SRC"
fi

# --- 2. Build dependencies: system packages if complete, else sysroot ----------
USE_SYSROOT=1
if command -v cmake >/dev/null 2>&1 && command -v pkg-config >/dev/null 2>&1 \
        && command -v wayland-scanner >/dev/null 2>&1 && command -v msgfmt >/dev/null 2>&1 \
        && pkg-config --exists wayland-server libdrm gbm egl glesv2 libseat libinput libudev \
            xkbcommon harfbuzz freetype2 fontconfig icu-uc icu-i18n wayland-protocols \
            xcb xcb-composite xcb-xfixes xcb-shape xcb-sync xcb-render 2>/dev/null; then
    USE_SYSROOT=0
    step "Using system build dependencies"
fi

if [ "$USE_SYSROOT" = "1" ]; then
if [ ! -x "$SYSROOT/usr/bin/cmake" ]; then
    step "Bootstrapping build dependencies into $SYSROOT (first run only)"
    mkdir -p "$DEBDIR" "$SYSROOT"
    cat > "$WORKDIR/fetch_sysroot.py" <<'PYEOF'
import glob, os, re, subprocess

DEBDIR = os.environ["DEBDIR"]
SYSROOT = os.environ["SYSROOT"]

SEEDS = [
    "cmake", "pkgconf", "libwayland-dev", "wayland-protocols", "libdrm-dev",
    "libgbm-dev", "libegl-dev", "libgles-dev", "libxkbcommon-dev",
    "libinput-dev", "libudev-dev", "libseat-dev", "libharfbuzz-dev",
    "libfreetype-dev", "libfontconfig-dev", "libicu-dev", "libxcb1-dev",
    "libxcb-composite0-dev", "libxcb-xfixes0-dev", "libxcb-shape0-dev",
    "libxcb-sync-dev", "libpam0g-dev", "libsystemd-dev",
    "libpipewire-0.3-dev", "libglib2.0-dev", "libgtest-dev",
    "gettext", "gettext-base", "libunistring5",
]
env = dict(os.environ, LC_ALL="C")

def run(args, **kw):
    return subprocess.run(args, env=env, capture_output=True, text=True, **kw)

out = run(["apt-cache", "depends", "--recurse", "--no-recommends",
           "--no-suggests", "--no-conflicts", "--no-breaks", "--no-replaces",
           "--no-enhances"] + SEEDS).stdout
names = set(SEEDS)
for line in out.splitlines():
    tok = line.strip()
    if re.fullmatch(r"[a-z0-9][a-z0-9+.\-]*", tok):
        names.add(tok)
print(f"closure: {len(names)} packages")

for name in sorted(names):
    if glob.glob(os.path.join(DEBDIR, name + "_*.deb")):
        continue
    run(["apt-get", "download", name], cwd=DEBDIR)

for deb in sorted(glob.glob(DEBDIR + "/*.deb")):
    subprocess.run(["dpkg-deb", "-x", deb, SYSROOT], capture_output=True)
print("extracted into", SYSROOT)
PYEOF
    DEBDIR="$DEBDIR" SYSROOT="$SYSROOT" python3 "$WORKDIR/fetch_sysroot.py"
fi
ln -sf pkgconf "$SYSROOT/usr/bin/pkg-config"
for f in /usr/lib/x86_64-linux-gnu/libcutefish-*-client.so.1.0; do
    [ -e "$f" ] || continue
    ln -sf "$f" "$SYSROOT/usr/lib/x86_64-linux-gnu/$(basename "$f")"
done
CLIENTS_CMAKE="$SYSROOT/usr/lib/x86_64-linux-gnu/cmake/CutefishClients"
if [ ! -f "$CLIENTS_CMAKE/CutefishClientsConfig.cmake" ] \
        && [ -d /usr/lib/x86_64-linux-gnu/cmake/CutefishClients ]; then
    mkdir -p "$SYSROOT/usr/lib/x86_64-linux-gnu/cmake"
    cp -r /usr/lib/x86_64-linux-gnu/cmake/CutefishClients \
          "$SYSROOT/usr/lib/x86_64-linux-gnu/cmake/"
    sed -i 's|/usr/include/pipewire-0.3|${_IMPORT_PREFIX}/include/pipewire-0.3|g; s|/usr/include/spa-0.2|${_IMPORT_PREFIX}/include/spa-0.2|g' \
        "$CLIENTS_CMAKE"/*.cmake
fi

fi

# --- 3. Configure + build ---------------------------------------------------------
CMAKE_ARGS=(-DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX=/usr)
PAM_INCLUDE=()
PAM_LIBDIR=()
if [ "$USE_SYSROOT" = "1" ]; then
    export PATH="$SYSROOT/usr/bin:$PATH"
    export LD_LIBRARY_PATH="$SYSROOT/usr/lib/x86_64-linux-gnu${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
    export LIBRARY_PATH="$SYSROOT/usr/lib/x86_64-linux-gnu"
    export PKG_CONFIG_SYSROOT_DIR="$SYSROOT"
    export PKG_CONFIG_PATH="$SYSROOT/usr/lib/x86_64-linux-gnu/pkgconfig:$SYSROOT/usr/share/pkgconfig"
    CMAKE_BIN="$SYSROOT/usr/bin/cmake"
    [ -x "$CMAKE_BIN" ] || CMAKE_BIN=cmake
    CMAKE_ARGS+=(-DCutefishClients_DIR="$CLIENTS_CMAKE")
    PAM_INCLUDE=(-I"$SYSROOT/usr/include")
    PAM_LIBDIR=(-L"$SYSROOT/usr/lib/x86_64-linux-gnu")
else
    CMAKE_BIN=cmake
fi

step "Configuring (Release, prefix /usr)"
"$CMAKE_BIN" -S "$SRC" -B "$BUILD" "${CMAKE_ARGS[@]}"

step "Building"
"$CMAKE_BIN" --build "$BUILD" -j"$(nproc)" --target \
    cutefish-compositor cutefish-displayctl cutefish-screenshot \
    cutefish-compositor-translations

# The CMake target expects system PAM headers; with a sysroot, use its PAM.
step "Building cutefish-auth-helper"
g++ -O3 -DNDEBUG -std=c++20 "${PAM_INCLUDE[@]}" \
    "$SRC/src/auth/auth_helper.cpp" -o "$BUILD/cutefish-auth-helper" \
    "${PAM_LIBDIR[@]}" -lpam

if [ "$SKIP_INSTALL" = "1" ]; then
    step "Build only: skipping install (binary in $BUILD)"
    exit 0
fi

# --- 4. Install ---------------------------------------------------------------------
install_runtime_deps
step "Installing to /usr (sudo password may be asked)"
# Show every privileged command before sudo asks for a password, so the
# user sees exactly what is about to run.
printf '%s\n' \
    "+ sudo install -m 0755 \"$BUILD/cutefish-compositor\" /usr/bin/cutefish-compositor.new" \
    "+ sudo mv /usr/bin/cutefish-compositor.new /usr/bin/cutefish-compositor"
if [ "$USE_SYSROOT" = "1" ]; then
    printf '+ sudo env LD_LIBRARY_PATH=%s %s --install %s\n' \
        "$SYSROOT/usr/lib/x86_64-linux-gnu" "$CMAKE_BIN" "$BUILD"
else
    printf '+ sudo %s --install %s\n' "$CMAKE_BIN" "$BUILD"
fi
printf '%s\n' "+ sudo apt-mark hold cutefish-compositor"
# A running compositor cannot be overwritten in place; rename over it.
sudo install -m 0755 "$BUILD/cutefish-compositor" /usr/bin/cutefish-compositor.new
sudo mv /usr/bin/cutefish-compositor.new /usr/bin/cutefish-compositor
if [ "$USE_SYSROOT" = "1" ]; then
    sudo env LD_LIBRARY_PATH="$SYSROOT/usr/lib/x86_64-linux-gnu" \
        "$CMAKE_BIN" --install "$BUILD"
else
    sudo "$CMAKE_BIN" --install "$BUILD"
fi
sudo apt-mark hold cutefish-compositor >/dev/null 2>&1 || true
install_limits

step "Installed. Log out and back in for the new compositor to start."
portal_note
