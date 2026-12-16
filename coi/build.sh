#!/usr/bin/env bash
# A project's image: coi-default plus shellcheck and the project's language versions. `cobi build` puts lines that write
# the version files into $dir in front of this file; coi copies only the result into the build container and runs it
# there as root, so it must be self-contained.
# Everything installed here lands in every agent's and senior's container: keep it minimal.
set -euo pipefail
apt-get update
DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends shellcheck

dir=/opt/cobi/versions
mkdir -p "$dir"
chown -R code:code "$dir"
# mise as the container's user, on top of coi-default's global config.
as_code() { runuser -u code -- env -C "$dir" HOME=/home/code MISE_YES=1 "$@"; }
# Off by default: without it mise ignores .ruby-version, .nvmrc, go.mod and friends, here and in /workspace.
as_code mise settings set idiomatic_version_file_enable_tools ruby,node,python,go,java
[[ -n $(ls -A "$dir") ]] || exit 0   # the project declares no versions
# Language versions only, never packages: their install scripts would run here, and they are not versions. Short names
# that mise's registry resolves to a package (prettier, bundler) are ignored; a package backend named any other way fails.
pkg='npm|pypi|pipx|gem|go|cargo|spm|conda|dotnet'
skip=$(as_code mise registry | awk -v p="^($pkg):" '$2 ~ p { print $1 }' | paste -sd, -)
mise_lang() { as_code env MISE_DISABLE_TOOLS="$skip" MISE_DISABLE_BACKENDS="${pkg//|/,}" mise "$@"; }
mise_lang install
# Claude's Bash does not activate mise, so link the project's versions where every PATH has them.
tools=$(mise_lang ls --current --json |
  jq -r --arg d "$dir/" 'to_entries[] | select(any(.value[]; (.source.path // "") | startswith($d))) | .key')
for tool in $tools; do
  # Of several versions the first declared is the default. mise current keeps that order (ls sorts them): link it
  # last, so it wins the names that versions share (node, python3). Names of their own (python3.12) stay.
  versions=$(mise_lang current "$tool" | tr ' ' '\n' | tac)
  for v in $versions; do
    bins=$(mise_lang bin-paths "$tool@$v")
    for bin in $bins; do
      for f in "$bin"/*; do [[ ! -e $f ]] || ln -sf "$f" /usr/local/bin/; done   # an empty one must not link "*"
    done
  done
done
# cobi build must not report a broken image as built. A project's Go also replaces the mount of the host's.
[[ -z ${has_go:-} || -x /usr/local/bin/go ]] || { echo "cobi: Go was declared but not installed" >&2; exit 1; }
as_code claude --version >/dev/null || { echo "cobi: claude does not run with the project's versions linked" >&2; exit 1; }
# The image's Go, like the host's: never download another toolchain.
if [[ -x /usr/local/bin/go ]]; then as_code go env -w GOTOOLCHAIN=local; fi
