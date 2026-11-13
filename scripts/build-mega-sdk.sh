#!/usr/bin/env bash
# Builds the pinned MEGA SDK once per pin into ~/Library/Caches/dev.ranokay.kumo/megasdk/<key>/,
# unpatched, with MEGA's CMake and vcpkg build, and links it at vendor/megasdk. After a build it
# deletes the keys no checkout links to. ADR-0009; docs/research/mega-sdk-build.md.
set -euo pipefail

# A git hook exports GIT_DIR and the like for its own repository. Every git command here names its
# repository, so drop them, or pruning could read another repository's worktrees.
while IFS= read -r var; do
  unset "$var"
done < <(git rev-parse --local-env-vars)

SDK_TAG=v10.22.0
SDK_COMMIT=76771e3b2603bbe0d1b61d0e70861e345ae96af5
VCPKG_COMMIT=788afd74ebab48bcb0993e68ee7c98d86cd59cae
TRIPLET=arm64-osx-mega
# The macros megaapi.h tests. The xcconfig publishes exactly those the library defines.
MEGAAPI_MACROS='ENABLE_CHAT ENABLE_SYNC HAVE_LIBUV ENABLE_LOG_PERFORMANCE HAVE_MEGAAPI_RPC'

SCRIPT=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")
REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
CACHE_ROOT=$HOME/Library/Caches/dev.ranokay.kumo/megasdk
LINK=$REPO_ROOT/vendor/megasdk
BUILD_LOCK=$CACHE_ROOT/lock
LINK_LOCK=$CACHE_ROOT/link.lock
CLONES=$CACHE_ROOT/clones
BINARY_CACHE=$CACHE_ROOT/vcpkg-cache
SDK_DIR=$CACHE_ROOT/src/sdk-$SDK_COMMIT
VCPKG_DIR=$CACHE_ROOT/src/vcpkg-$VCPKG_COMMIT
KEY="${SDK_COMMIT:0:7}-${VCPKG_COMMIT:0:7}-$(shasum -a 256 "$SCRIPT" | cut -c1-16)"
KEY_DIR=$CACHE_ROOT/$KEY

SECONDS=0
STAGE=
BUILD_LOCKED=0
LINK_LOCKED=0
LINKED=0

die() {
  printf 'error: %s\n' "$*" >&2
  exit 1
}

cleanup() {
  local status=$?
  trap - EXIT
  if [[ -n $STAGE && -d $STAGE ]]; then
    rm -rf "$STAGE"
  fi
  if [[ $LINK_LOCKED == 1 ]]; then
    rm -f "$LINK_LOCK"
  fi
  if [[ $BUILD_LOCKED == 1 ]]; then
    rm -f "$BUILD_LOCK"
  fi
  exit "$status"
}
trap cleanup EXIT

# Homebrew installs autoconf-archive with no binary, and GNU libtool as glibtool, so test the
# tools themselves: brew --prefix also prints a path for a formula that is not installed.
check_homebrew_tools() {
  local -a missing
  missing=()
  local aclocal_dir

  command -v autoconf >/dev/null 2>&1 || missing+=("autoconf")
  command -v automake >/dev/null 2>&1 || missing+=("automake")
  if ! command -v glibtool >/dev/null 2>&1 || ! command -v glibtoolize >/dev/null 2>&1; then
    missing+=("libtool")
  fi
  command -v nasm >/dev/null 2>&1 || missing+=("nasm")
  command -v pkg-config >/dev/null 2>&1 || missing+=("pkg-config")
  aclocal_dir="$(brew --prefix 2>/dev/null || true)/share/aclocal"
  if ! compgen -G "$aclocal_dir/ax_*.m4" >/dev/null; then
    missing+=("autoconf-archive")
  fi

  if (( ${#missing[@]} )); then
    die "missing Homebrew tools: ${missing[*]}. Install them with: brew install ${missing[*]}"
  fi
}

link_sdk() {
  if [[ -e $LINK && ! -L $LINK ]]; then
    die "$LINK exists and is not a symlink; remove it and rerun"
  fi
  mkdir -p "$REPO_ROOT/vendor"
  ln -sfn "$KEY_DIR" "$LINK"
  # git lists the worktrees of one clone, so each clone records its git directory here, and
  # pruning lists the worktrees of every recorded clone.
  local git_dir
  if git_dir=$(git_common_dir); then
    mkdir -p "$CLONES"
    printf '%s\n' "$git_dir" > "$CLONES/$(printf '%s' "$git_dir" | shasum -a 256 | cut -c1-16)"
  fi
}

git_common_dir() {
  git -C "$REPO_ROOT" rev-parse --path-format=absolute --git-common-dir 2>/dev/null
}

# shlock is the lock on macOS that treats a dead holder's lock as stale; a mkdir lock would
# wait forever after a kill. Two locks:
# - the build lock covers the shared clones, vcpkg's binary cache, staging folders and deleting
#   keys, for as long as a build takes;
# - the link lock covers linking a key and deleting keys, for a moment, so no run links a key
#   while another deletes it.
# A run takes the link lock while holding the build lock, never the other way round.
wait_for_lock() {
  local file=$1 waited=0
  until /usr/bin/shlock -f "$file" -p $$; do
    if (( waited == 0 )); then
      printf 'waiting for another run to release %s\n' "$file"
    fi
    sleep 1
    waited=$((waited + 1))
  done
  if (( waited )); then
    printf 'waited %ss for %s\n' "$waited" "$file"
  fi
}

lock_links() {
  wait_for_lock "$LINK_LOCK"
  LINK_LOCKED=1
}

unlock_links() {
  rm -f "$LINK_LOCK"
  LINK_LOCKED=0
}

link_if_cached() {
  LINKED=0
  lock_links
  if [[ -f $KEY_DIR/build-info.txt ]]; then
    link_sdk
    LINKED=1
  fi
  unlock_links
}

# A killed run leaves its staging folder, or a key it was deleting. Only the build lock's holder
# writes either, so whatever is left when it starts belongs to no one.
remove_leftovers() {
  rm -rf "$CACHE_ROOT"/.build-* "$CACHE_ROOT"/.trash-*
}

# Prints the key each worktree of the clone whose git directory is $1 links to. Fails when a
# worktree's link can't be read: git keeps a locked worktree whose folder is missing, such as one
# on an unmounted volume. A missing unlocked worktree is one git prunes, so it has no link to keep.
clone_links() {
  local worktrees line path=
  if ! worktrees=$(git --git-dir="$1" worktree list --porcelain 2>/dev/null); then
    printf 'kept every cache key: git cannot list the worktrees of %s\n' "$1" >&2
    return 1
  fi
  while IFS= read -r line; do
    case $line in
      'worktree '*)
        path=${line#worktree }
        readlink "$path/vendor/megasdk" 2>/dev/null || true
        ;;
      locked*)
        if [[ ! -d $path ]]; then
          printf 'kept every cache key: the locked worktree %s is unreachable\n' "$path" >&2
          return 1
        fi
        ;;
      *)
        # HEAD, branch, bare, detached and prunable lines don't affect which keys stay.
        ;;
    esac
  done <<< "$worktrees"
}

# Deletes every key that no worktree of a recorded clone links to, keeping the one just built. A
# branch that needs a deleted key again rebuilds it, in about 45 s when vcpkg's binary cache holds
# MEGA's ports. A key moves aside before it goes, so a killed run never leaves one that looks
# complete.
prune_keys() {
  local entry git_dir links linked key_dir trash
  # link_sdk recorded this clone only if git knows it.
  if ! git_common_dir >/dev/null; then
    printf 'kept every cache key: %s is not in a git clone\n' "$REPO_ROOT"
    return 0
  fi
  linked=$KEY_DIR
  for entry in "$CLONES"/*; do
    [[ -f $entry ]] || continue
    git_dir=$(<"$entry")
    if [[ ! -d $git_dir ]]; then
      rm -f "$entry"
      continue
    fi
    links=$(clone_links "$git_dir") || return 0
    linked+=$'\n'"$links"
  done

  for key_dir in "$CACHE_ROOT"/???????-???????-????????????????; do
    [[ -d $key_dir ]] || continue
    if grep -Fxq -- "$key_dir" <<< "$linked"; then
      continue
    fi
    trash=$(mktemp -d "$CACHE_ROOT/.trash-XXXXXX")
    mv "$key_dir" "$trash/"
    rm -rf "$trash"
    printf 'deleted cache key %s, which no checkout links to\n' "${key_dir##*/}"
  done
}

clone_sdk() {
  mkdir -p "$CACHE_ROOT/src"
  if [[ ! -d $SDK_DIR/.git ]]; then
    printf 'cloning MEGA SDK %s\n' "$SDK_TAG"
    git -c advice.detachedHead=false clone --quiet --depth 1 --branch "$SDK_TAG" \
      https://github.com/meganz/sdk.git "$SDK_DIR"
  fi
  local head
  head=$(git -C "$SDK_DIR" rev-parse HEAD)
  if [[ $head != "$SDK_COMMIT" ]]; then
    die "MEGA SDK $SDK_TAG is at $head, not $SDK_COMMIT; the tag moved"
  fi
  if [[ -n "$(git -C "$SDK_DIR" status --porcelain --untracked-files=no)" ]]; then
    die "the MEGA SDK clone at $SDK_DIR is modified; delete it and rerun"
  fi
}

clone_vcpkg() {
  mkdir -p "$CACHE_ROOT/src"
  if [[ ! -d $VCPKG_DIR/.git ]]; then
    printf 'cloning vcpkg\n'
    # A full clone: vcpkg reads port versions at the manifest's baseline from git history.
    git clone --quiet https://github.com/microsoft/vcpkg.git "$VCPKG_DIR"
    git -C "$VCPKG_DIR" -c advice.detachedHead=false checkout --quiet "$VCPKG_COMMIT"
  fi
  local head
  head=$(git -C "$VCPKG_DIR" rev-parse HEAD)
  if [[ $head != "$VCPKG_COMMIT" ]]; then
    die "vcpkg is at $head, not $VCPKG_COMMIT"
  fi
  if [[ -n "$(git -C "$VCPKG_DIR" status --porcelain --untracked-files=no)" ]]; then
    die "the vcpkg clone at $VCPKG_DIR is modified; delete it and rerun"
  fi
}

# The SDK's public definitions decide the listener vtables. The xcconfig takes exactly the ones
# megaapi.h reads from the compile commands, so a changed SDK default cannot leave consumers with
# different class layouts.
megaapi_defines() {
  local -a found
  found=()
  local define name
  while IFS= read -r define; do
    name=${define#-D}
    name=${name%%=*}
    case " $MEGAAPI_MACROS " in
      *" $name "*)
        found+=("$define")
        ;;
    esac
  done < <(grep -oE -- '-D[A-Za-z0-9_]+(=[^ "]*)?' "$BUILD/compile_commands.json" | sort -u)
  if (( ${#found[@]} )); then
    printf '%s' "${found[*]}"
  fi
}

assert_compile_flags() {
  local commands=$BUILD/compile_commands.json
  if [[ ! -f $commands ]]; then
    die "CMake wrote no compile_commands.json"
  fi
  grep -q -- '-DENABLE_CHAT' "$commands" || die "SDKlib was built without ENABLE_CHAT"
  grep -q -- '-DHAVE_LIBUV' "$commands" || die "SDKlib was built without HAVE_LIBUV"
  if grep -q -- '-DENABLE_SYNC' "$commands"; then
    die "SDKlib was built with ENABLE_SYNC"
  fi
  if grep -q -- '-DUSE_IOS' "$commands"; then
    die "SDKlib was built with USE_IOS"
  fi
  SDK_DEFINES=$(megaapi_defines)
  [[ -n $SDK_DEFINES ]] || die "the compile commands define none of megaapi.h's macros"
}

package_frameworks() {
  local -a sdk_libs
  local -a vcpkg_libs
  sdk_libs=()
  vcpkg_libs=()

  while IFS= read -r lib; do
    sdk_libs+=("$lib")
  done < <(find "$BUILD" -name '*.a' -not -path "$BUILD/vcpkg_installed/*" | sort)
  (( ${#sdk_libs[@]} )) || die "the build produced no SDK static libraries"
  /usr/bin/libtool -static -no_warning_for_no_symbols -o "$OUT/libmegasdk.a" "${sdk_libs[@]}"

  while IFS= read -r lib; do
    vcpkg_libs+=("$lib")
  done < <(find "$BUILD/vcpkg_installed/$TRIPLET/lib" -maxdepth 1 -name '*.a' | sort)
  (( ${#vcpkg_libs[@]} )) || die "vcpkg installed no static libraries"
  /usr/bin/libtool -static -no_warning_for_no_symbols -o "$OUT/libmegathirdparty.a" "${vcpkg_libs[@]}"

  # megaapi.h declares MegaApi, MegaGfxProvider and MegaGfxProcessor, and includes only the
  # C++ standard library, so it is all the next ticket's Objective-C++ layer needs.
  cp "$SDK_DIR/include/megaapi.h" "$OUT/headers/"
  xcodebuild -create-xcframework -library "$OUT/libmegasdk.a" -headers "$OUT/headers" \
    -output "$OUT/libmegasdk.xcframework" >/dev/null
  xcodebuild -create-xcframework -library "$OUT/libmegathirdparty.a" \
    -output "$OUT/libmegathirdparty.xcframework" >/dev/null
  # The xcframeworks hold their own copies; publish neither loose archives nor the header source.
  rm -rf "$OUT/headers" "$OUT/libmegasdk.a" "$OUT/libmegathirdparty.a"
}

# No paths: the key does not exist until the build is published, and the temporary directory goes
# away. Consumers find the xcframeworks through vendor/megasdk.
write_xcconfig() {
  cat > "$OUT/kumo-megasdk.xcconfig" <<'EOF'
// Generated by scripts/build-mega-sdk.sh for the key directory that holds this file. Do not edit.
//
// These are the PUBLIC definitions that megaapi.h reads, taken from the build. A mismatch
// changes the vtables of the SDK's listener classes.
EOF
  printf 'KUMO_MEGASDK_DEFINES = %s\n' "$SDK_DEFINES" >> "$OUT/kumo-megasdk.xcconfig"
  cat >> "$OUT/kumo-megasdk.xcconfig" <<'EOF'
KUMO_MEGASDK_FRAMEWORKS = -framework Security -framework CoreServices -framework Cocoa -framework SystemConfiguration -framework DiskArbitration -framework CoreFoundation -framework CoreGraphics -framework ImageIO -framework QuickLookThumbnailing -framework AVFoundation -framework UniformTypeIdentifiers
OTHER_CPLUSPLUSFLAGS = $(inherited) $(KUMO_MEGASDK_DEFINES)
OTHER_LDFLAGS = $(inherited) $(KUMO_MEGASDK_FRAMEWORKS)
EOF
}

run_smoke() {
  local -a defines
  local -a frameworks
  defines=()
  frameworks=()
  read -r -a defines <<< "$(sed -n 's/^KUMO_MEGASDK_DEFINES *= *//p' "$OUT/kumo-megasdk.xcconfig")"
  read -r -a frameworks <<< "$(sed -n 's/^KUMO_MEGASDK_FRAMEWORKS *= *//p' "$OUT/kumo-megasdk.xcconfig")"
  (( ${#defines[@]} )) || die "kumo-megasdk.xcconfig has no defines"
  (( ${#frameworks[@]} )) || die "kumo-megasdk.xcconfig has no frameworks"

  xcrun clang++ -std=c++17 -arch arm64 -mmacosx-version-min=26.0 \
    -I "$OUT/libmegasdk.xcframework/macos-arm64/Headers" \
    "${defines[@]}" "$REPO_ROOT/scripts/mega-sdk-smoke.cpp" \
    "$OUT/libmegasdk.xcframework/macos-arm64/libmegasdk.a" \
    "$OUT/libmegathirdparty.xcframework/macos-arm64/libmegathirdparty.a" \
    "${frameworks[@]}" -o "$STAGE/smoke"
  ( cd "$STAGE" && ./smoke )
}

assert_package() {
  local sdk=$OUT/libmegasdk.xcframework/macos-arm64/libmegasdk.a
  local thirdparty=$OUT/libmegathirdparty.xcframework/macos-arm64/libmegathirdparty.a
  local arch
  arch=$(lipo -archs "$sdk")
  [[ $arch == arm64 ]] || die "libmegasdk is $arch, not arm64"
  arch=$(lipo -archs "$thirdparty")
  [[ $arch == arm64 ]] || die "libmegathirdparty is $arch, not arm64"

  nm -g "$sdk" > "$STAGE/symbols.txt"
  # shellcheck disable=SC2016 # the $ is part of the Objective-C class symbol name
  if grep -q 'OBJC_CLASS_\$_MEGA' "$STAGE/symbols.txt"; then
    die "libmegasdk carries MEGA's Objective-C bindings"
  fi
}

write_build_info() {
  {
    printf 'key %s\n' "$KEY"
    printf 'sdk %s %s\n' "$SDK_TAG" "$SDK_COMMIT"
    printf 'vcpkg %s\n' "$VCPKG_COMMIT"
    printf 'triplet %s\n' "$TRIPLET"
    printf 'cmake %s\n' "$(cmake --version | head -n 1)"
    printf 'ninja %s\n' "$(ninja --version)"
    printf 'build RelWithDebInfo arm64 macOS 26.0\n'
    printf 'defines %s\n' "$(grep -o -- '-D[A-Za-z0-9_]*' "$BUILD/compile_commands.json" | sort -u | tr '\n' ' ')"
  } > "$OUT/build-info.txt"
}

build_sdk() {
  STAGE=$(mktemp -d "$CACHE_ROOT/.build-$KEY.XXXXXX")
  BUILD=$STAGE/build
  OUT=$STAGE/out
  mkdir -p "$OUT/headers" "$BINARY_CACHE"
  export VCPKG_DEFAULT_BINARY_CACHE=$BINARY_CACHE

  # The arm64-osx-mega overlay triplet builds the dependencies as static libraries for macOS
  # 11.1. It is MEGA's, stays as MEGA ships it, and links into a 26.0 SDK.
  printf 'configuring MEGA SDK %s\n' "$SDK_TAG"
  cmake -G Ninja -S "$SDK_DIR" -B "$BUILD" \
    -DCMAKE_BUILD_TYPE=RelWithDebInfo \
    -DCMAKE_OSX_ARCHITECTURES=arm64 \
    -DCMAKE_OSX_DEPLOYMENT_TARGET=26.0 \
    -DCMAKE_EXPORT_COMPILE_COMMANDS=ON \
    -DVCPKG_ROOT="$VCPKG_DIR" \
    -DENABLE_SDKLIB_EXAMPLES=OFF \
    -DENABLE_SDKLIB_TESTS=OFF \
    -DENABLE_SYNC=OFF \
    -DENABLE_CHAT=ON \
    -DUSE_LIBUV=ON \
    -DENABLE_MEDIA_FILE_METADATA=ON \
    -DUSE_FREEIMAGE=OFF \
    -DENABLE_ISOLATED_GFX=OFF \
    -DUSE_FFMPEG=OFF \
    -DUSE_PDFIUM=OFF \
    -DUSE_READLINE=OFF

  printf 'building SDKlib\n'
  cmake --build "$BUILD" --target SDKlib

  assert_compile_flags
  package_frameworks
  assert_package
  write_xcconfig
  run_smoke
  write_build_info

  if [[ -e $KEY_DIR ]]; then
    die "cache key $KEY_DIR appeared while building"
  fi
  mv "$OUT" "$KEY_DIR"
}

main() {
  mkdir -p "$CACHE_ROOT"
  link_if_cached
  if (( LINKED )); then
    printf 'MEGA SDK %s is cached; linked %s in %ss\n' "$KEY" "$LINK" "$SECONDS"
    return 0
  fi

  wait_for_lock "$BUILD_LOCK"
  BUILD_LOCKED=1
  link_if_cached
  if (( LINKED )); then
    printf 'MEGA SDK %s is cached; linked %s after waiting for the build lock\n' "$KEY" "$LINK"
    return 0
  fi

  check_homebrew_tools
  remove_leftovers
  clone_sdk
  clone_vcpkg
  build_sdk
  lock_links
  link_sdk
  prune_keys
  unlock_links
  printf 'MEGA SDK %s built in %ss; linked %s\n' "$KEY" "$SECONDS" "$LINK"
}

main "$@"
