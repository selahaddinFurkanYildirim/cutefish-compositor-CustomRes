#!/usr/bin/env bash
# Build a prebuilt release from the current tree, push it, and publish it
# on GitHub with the tarball install.sh downloads. The release's changes
# are recorded on top of CHANGES.md and quoted in the release notes.
#
#   ./push.sh                             # commit pending changes, then release
#   ./push.sh "fix(wm): bir şey"          # ... with this commit message
#   TAG=fork-2027.01.05 ./push.sh         # override the tag name
#
# Overrides: CUTEFISH_FORK_HOME (sysroot/staging home, as in install.sh),
# BUILD_DIR (default /tmp/opencode/cfc-build-release).
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")"

WORKDIR="${CUTEFISH_FORK_HOME:-${XDG_DATA_HOME:-$HOME/.local/share}/cutefish-compositor-fork}"
SYSROOT="$WORKDIR/sysroot"
BUILD_DIR="${BUILD_DIR:-/tmp/opencode/cfc-build-release}"

step() { printf '\n==> %s\n' "$*"; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

command -v gh >/dev/null || die "gh not found"
gh auth status >/dev/null 2>&1 || die "gh is not logged in"
# With several remotes (origin is this fork, upstream is cutefishos) gh
# cannot pick a default repository, so name it explicitly everywhere.
REPO=$(git remote get-url origin | sed -E 's#.*github\.com[:/]##; s#\.git$##')
[ -n "$REPO" ] || die "cannot parse the origin remote"
# Build against the local sysroot when there is one, else the system
# packages (as install.sh decides).
USE_SYSROOT=0
if [ -d "$SYSROOT/usr/lib/x86_64-linux-gnu/pkgconfig" ]; then
    USE_SYSROOT=1
    step "Using sysroot at $SYSROOT"
else
    step "No sysroot at $SYSROOT; using system build dependencies"
fi

git fetch origin --tags >/dev/null 2>&1 || true
PREV_TAG=$(git tag -l 'fork-*' --sort=-v:refname | head -1 || true)

# --- Tag ---------------------------------------------------------------------
TAG="${TAG:-fork-$(date +%Y.%m.%d)}"
for suffix in "" b c d e f; do
    candidate="$TAG$suffix"
    git rev-parse -q --verify "refs/tags/$candidate" >/dev/null && continue
    gh release view "$candidate" --repo "$REPO" >/dev/null 2>&1 && continue
    TAG="$candidate"
    break
done
git rev-parse -q --verify "refs/tags/$TAG" >/dev/null && die "tag $TAG already exists"
gh release view "$TAG" --repo "$REPO" >/dev/null 2>&1 && die "release $TAG already exists"

# --- Commit pending changes --------------------------------------------------
if [ -n "$(git status --porcelain)" ]; then
    step "Committing pending changes"
    git add -A
    git commit -m "${1:-chore: local build $(date '+%Y-%m-%d %H:%M')}"
fi

# --- Record this release's changes in CHANGES.md -----------------------------
step "Recording changes in CHANGES.md"
CHANGELOG_SECTION=$(mktemp)
{
    printf '## %s — %s\n\n' "$TAG" "$(date +%Y-%m-%d)"
    if [ -n "$PREV_TAG" ]; then range="$PREV_TAG..HEAD"; else range="HEAD"; fi
    changes=$(git log --reverse --no-merges --format='- %s (%h)' "$range" \
        | grep -vE '^- (chore\(installer\): point prebuilt|docs: changelog|chore\(release\):)' || true)
    if [ -n "$changes" ]; then
        printf '%s\n' "$changes"
    else
        printf -- '- No changes since the previous release.\n'
    fi
    printf '\n'
} > "$CHANGELOG_SECTION"
if [ -f CHANGES.md ]; then
    { head -n 1 CHANGES.md; printf '\n'; cat "$CHANGELOG_SECTION"; tail -n +2 CHANGES.md; } > CHANGES.md.tmp
else
    { printf '# Changelog\n\n'; cat "$CHANGELOG_SECTION"; } > CHANGES.md.tmp
fi
mv CHANGES.md.tmp CHANGES.md
rm -f "$CHANGELOG_SECTION"

# --- Point the installer at the new prebuilt ---------------------------------
step "Bumping install.sh prebuilt tag to $TAG"
sed -i "s|PREBUILT_TAG=\"\${CUTEFISH_FORK_TAG:-[^}]*}\"|PREBUILT_TAG=\"\${CUTEFISH_FORK_TAG:-$TAG}\"|" install.sh
if ! git diff --quiet -- install.sh CHANGES.md; then
    git add install.sh CHANGES.md
    git commit -m "chore(release): changelog and prebuilt bump for $TAG"
fi

step "Pushing main"
git push origin main

# --- Build (Release) ---------------------------------------------------------
CMAKE_ARGS=(-DCMAKE_INSTALL_PREFIX=/usr -DBUILD_TESTING=OFF)
PAM_INCLUDE=()
PAM_LIBDIR=()
if [ "$USE_SYSROOT" = "1" ]; then
    export PATH="$SYSROOT/usr/bin:$PATH"
    export LD_LIBRARY_PATH="$SYSROOT/usr/lib/x86_64-linux-gnu"
    export LIBRARY_PATH="$SYSROOT/usr/lib/x86_64-linux-gnu"
    export PKG_CONFIG_SYSROOT_DIR="$SYSROOT"
    export PKG_CONFIG_PATH="$SYSROOT/usr/lib/x86_64-linux-gnu/pkgconfig:$SYSROOT/usr/share/pkgconfig"
    CMAKE_ARGS+=(-DCutefishClients_DIR="$SYSROOT/usr/lib/x86_64-linux-gnu/cmake/CutefishClients")
    PAM_INCLUDE=(-I"$SYSROOT/usr/include")
    PAM_LIBDIR=(-L"$SYSROOT/usr/lib/x86_64-linux-gnu")
fi

step "Configuring ($BUILD_DIR)"
rm -f "$BUILD_DIR/CMakeCache.txt"
cmake -S . -B "$BUILD_DIR" -G Ninja -DCMAKE_BUILD_TYPE=Release "${CMAKE_ARGS[@]}"

step "Building"
cmake --build "$BUILD_DIR" -j"$(nproc)" --target \
    cutefish-compositor cutefish-displayctl cutefish-screenshot \
    cutefish-compositor-translations

step "Building cutefish-auth-helper"
g++ -O3 -DNDEBUG -std=c++20 "${PAM_INCLUDE[@]}" \
    src/auth/auth_helper.cpp -o "$BUILD_DIR/cutefish-auth-helper" \
    "${PAM_LIBDIR[@]}" -lpam

# --- Package -----------------------------------------------------------------
STAGE="$WORKDIR/prebuilt-$TAG/root"
ASSET_DIR="$WORKDIR/prebuilt-$TAG"
ASSET="$ASSET_DIR/cutefish-compositor-$TAG-debian-x86_64.tar.gz"
step "Packaging $ASSET"
rm -rf "$STAGE"
mkdir -p "$STAGE/etc/pam.d"
# DESTDIR, not --prefix: the PAM service files install to an absolute
# /etc/pam.d path, which --prefix does not relocate (it would try to
# write the host's /etc and fail without root).
DESTDIR="$STAGE" cmake --install "$BUILD_DIR" --prefix /usr >/dev/null
cp data/cutefish-auth data/cutefish-auth-fingerprint "$STAGE/etc/pam.d/"
tar -czf "$ASSET" -C "$STAGE" usr etc

# --- Portable bundle ---------------------------------------------------------
# The same tree plus every non-system library the binaries link
# against (the cutefish toolkit/framework clients, ICU, and friends
# whose sonames move between distro releases), found again through
# an $ORIGIN-relative rpath. The libc/libstdc++/GL/EGL/GBM/DRM stack
# stays the host's — those sonames are stable and the GL drivers
# must match the running kernel. This is the asset install.sh
# prefers on distros without cutefish packages (Arch and friends),
# so those users get the one-command install, not a source build.
PORTABLE_STAGE="$WORKDIR/prebuilt-$TAG/portable-root"
PORTABLE_ASSET="$ASSET_DIR/cutefish-compositor-$TAG-archlinux-x86_64.tar.gz"
step "Packaging portable bundle $PORTABLE_ASSET"
rm -rf "$PORTABLE_STAGE"
mkdir -p "$PORTABLE_STAGE"
cp -a "$STAGE/usr" "$STAGE/etc" "$PORTABLE_STAGE/"
# The portable bundle targets Arch/Fedora-style PAM layouts, where
# system-auth replaces Debian's common-* includes; the plain tree above
# keeps the Debian variants for Debian-family systems.
cp data/cutefish-auth-fedora "$PORTABLE_STAGE/etc/pam.d/cutefish-auth"
cp data/cutefish-auth-fingerprint-fedora "$PORTABLE_STAGE/etc/pam.d/cutefish-auth-fingerprint"
python3 - "$PORTABLE_STAGE" <<'PYEOF'
import os, re, shutil, subprocess, sys
stage = sys.argv[1]
lib_dir = os.path.join(stage, "usr/lib/cutefish-compositor")
os.makedirs(lib_dir, exist_ok=True)
skip = re.compile(r"^(ld-linux|libc\.|libm\.|libstdc\+\+|libgcc_s|libEGL\.|libGLESv2|libGLdispatch|libgbm\.|libdrm\.|libudev\.|libsystemd\.)")
def libs_of(path):
    out = subprocess.run(["ldd", path], capture_output=True, text=True).stdout
    found = []
    for line in out.splitlines():
        m = re.match(r"\s*(\S+)\s+=>\s+(\S+)", line)
        if m and not skip.match(os.path.basename(m.group(1))):
            found.append((m.group(1), m.group(2)))
    return found
queue = []
for root, _, files in os.walk(os.path.join(stage, "usr")):
    for name in files:
        p = os.path.join(root, name)
        if os.path.isfile(p) and os.access(p, os.X_OK) and not p.endswith(".so"):
            queue.append(p)
seen = set()
while queue:
    lib = queue.pop()
    for soname, resolved in libs_of(lib):
        dest = os.path.join(lib_dir, os.path.basename(soname))
        if dest in seen:
            continue
        seen.add(dest)
        shutil.copyfile(os.path.realpath(resolved), dest)
        queue.append(dest)
print(f"bundled {len(seen)} libraries")
PYEOF
find "$PORTABLE_STAGE/usr/bin" "$PORTABLE_STAGE/usr/libexec" -type f \
    -exec patchelf --set-rpath '$ORIGIN/../lib/cutefish-compositor' {} + 2>/dev/null || true
find "$PORTABLE_STAGE/usr/lib/cutefish-compositor" -type f \
    -exec patchelf --set-rpath '$ORIGIN' {} + 2>/dev/null || true
tar -czf "$PORTABLE_ASSET" -C "$PORTABLE_STAGE" usr etc

# --- Publish -----------------------------------------------------------------
NOTES=$(mktemp)
{
    printf 'Prebuilt x86_64 build of this fork (main at %s), built on Debian trixie (glibc 2.41).\n\n' \
        "$(git rev-parse --short HEAD)"
    printf 'Two assets, by distro family: -debian- is the plain tree for\nDebian-family systems (with the distro cutefish packages), and\n-archlinux- is the portable bundle with the cutefish libraries\nbundled, for Arch and any distro without them. install.sh picks\nthe asset for your distro family and installs the runtime\ndependencies with pacman, dnf or apt.\n'
    section=$(awk -v tag="## $TAG" '$0 ~ "^" tag " " { flag = 1; next } /^## / { flag = 0 } flag' CHANGES.md)
    if [ -n "$(printf '%s' "$section" | tr -d '[:space:]')" ]; then
        printf '\nChanges in this release:\n'
        printf '%s\n' "$section"
    fi
    printf '\nInstall with the one-liner (downloads this asset, falls back to building from source):\n\n'
    printf 'curl -fsSL https://raw.githubusercontent.com/selahaddinFurkanYildirim/cutefish-compositor-CustomRes/main/install.sh | bash\n\n'
    printf 'Or manually: extract as root (sudo tar -xzf *.tar.gz -C /), then sudo apt-mark hold cutefish-compositor, then log out and back in.\n'
} > "$NOTES"

step "Publishing release $TAG"
gh release create "$TAG" "$ASSET" "$PORTABLE_ASSET" --repo "$REPO" \
    --title "Fork prebuilt $(printf '%s' "${TAG#fork-}" | tr '.' '-')" \
    --notes-file "$NOTES"
rm -f "$NOTES"
git fetch origin tag "$TAG" >/dev/null 2>&1 || true

printf '\nReleased: https://github.com/%s/releases/tag/%s\n' "$REPO" "$TAG"
