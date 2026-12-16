# shellcheck shell=bash
# The image of one project (cobi build): coi-default, shellcheck and the language versions the project declares.

# Where a version is read from, at the root of origin/$MAIN. Nothing else of the project goes into a build.
VERSION_FILES=".tool-versions mise.toml .mise.toml .ruby-version .node-version .nvmrc .python-version .go-version .java-version go.mod"

# What goes into the build for version file $1 of origin/$MAIN: a new file that lib/versions.py writes from the
# validated versions, never the project's text. Fails, with the reason, on anything else in it.
version_data() {
  git -C "$TOP" show "refs/remotes/origin/$MAIN:$1" | python3 -I "$R/lib/versions.py" "$1"
}

have_tomllib() { python3 -I -c 'import tomllib' 2>/dev/null; }

# Prints the build script for $TOP: its regenerated version files as base64, then coi/build.sh. This is what an image
# is built from, and its hash tells whether one is current. Sets HAS_GO when they name a Go version.
render_build() {
  local f size data dir=/opt/cobi/versions
  HAS_GO=
  printf '#!/usr/bin/env bash\nset -euo pipefail\n'
  for f in $VERSION_FILES; do
    size=$(git -C "$TOP" cat-file -s "refs/remotes/origin/$MAIN:$f" 2>/dev/null) || continue
    (( size <= 65536 )) || die "$f on origin/$MAIN is over 64 KiB"
    data=$(version_data "$f" | base64 -w0) ||
      die "$f on origin/$MAIN: not built. If the project has an image and you want coi-default instead: incus image delete $(image_name "$P")"
    [[ -n $data ]] || continue
    case $f in
      go.mod|.go-version) HAS_GO=1 ;;
      .tool-versions|*mise.toml) if base64 -d <<< "$data" | grep -E '^(go|golang)[[:blank:]=]' >/dev/null; then HAS_GO=1; fi ;;
    esac
    printf 'mkdir -p %s && echo %s | base64 -d > %s/%s\n' "$dir" "$data" "$dir" "$f"
  done
  [[ -z $HAS_GO ]] || echo has_go=1   # coi/build.sh then checks that the image got it
  cat "$R/coi/build.sh"
}

# Whether image $1 was built from what render_build prints now.
image_current() {
  local hash
  hash=$(render_build | sha256sum) && [[ $hash == "$(head -n1 "$STATE/images/$1" 2>/dev/null)" ]]
}

# For cobi new and start ($1): a project that opted in with cobi build starts only on a current image. One that never
# did is not built for: it stays on coi-default, and new says so when there are versions it could use.
image_refresh() {
  [[ -z ${COBI_NO_COI:-} ]] || return 0
  local img; img=$(image_name "$P")
  if ! incus image info "$img" >/dev/null 2>&1; then
    if [[ $1 == new ]] && render_build 2>/dev/null | grep '^mkdir -p /opt/cobi/versions ' >/dev/null; then
      echo "hint: this project declares language versions: cobi build gives its agents an image with them"
    fi
    return 0
  fi
  image_current "$img" 2>/dev/null && return 0   # cobi build says why, if the files are refused
  echo "versions changed: building $img, ~a few minutes"
  IF_STALE=1 build_image   # two starts at once build once
}

cmd_build() { [[ $# -eq 0 ]] || usage 1; build_image; }

# Builds cobi-<project>. --force, because coi skips an image that exists.
build_image() {
  project
  have_tomllib || die "cobi build needs python3 3.11 or newer (tomllib)"
  git -C "$TOP" fetch -q origin
  local img prof; img=$(image_name "$P"); prof=$STATE/profiles/$img
  # A profile next to COI_CONFIG counts as your own config for coi.
  mkdir -p "$prof" "$STATE/images"
  coi_env
  (   # one build of an image at a time: they share the profile and the record
    flock -n 9 || { echo "another build of $img is running: waiting for it"; flock 9; }
    # For image_refresh: the build we waited for may have done it.
    [[ -z ${IF_STALE:-} ]] || ! image_current "$img" 2>/dev/null || exit 0
    printf '[container]\nimage = "%s"\n\n[container.build]\nbase = "coi-default"\nscript = "build.sh"\n' "$img" > "$prof/config.toml"
    render_build > "$prof/build.sh"
    (cd "$STATE" && coi build --profile "$img" --force 9>&-) ||   # not from the project: coi would read its ./.coi
      die "building $img failed. To go on without it (coi-default): incus image delete $img"
    # What it was built from, for doctor; "go" tells coi_env not to mount the host's Go over the image's.
    { sha256sum < "$prof/build.sh"; [[ -z $HAS_GO ]] || echo go; } > "$STATE/images/$img"
    echo "built $img: containers of $P started from now on use it"
  ) 9> "$STATE/images/$img.lock"
}

# For doctor, inside a project: its image. Optional, so only ok or warn.
image_check() {
  (project) >/dev/null 2>&1 || return 0
  project
  local img; img=$(image_name "$P")
  warn() { echo "  warn  $1"; echo "        -> ${2:-cobi build}"; }
  if ! have_tomllib; then
    warn "image $img for this project: cobi build needs python3 with tomllib" "install python3 3.11 or newer"
  elif ! incus image info "$img" >/dev/null 2>&1; then
    warn "image $img for this project: not built, optional"
  elif ! image_current "$img" 2>/dev/null; then   # cobi build says why, if the files are refused
    warn "image $img: version files or coi/build.sh changed since it was built"
  else
    echo "  ok    image $img for this project"
  fi
}
