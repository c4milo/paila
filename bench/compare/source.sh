# shellcheck shell=bash
#
# paila's version and commit at a checkout, which compare.sh writes to <out-dir>/source.txt and
# each chart names under its title (bench/compare/chart.py). The version is the release tag at the
# commit, or the latest tag before it and the count of commits after that tag, as `v0.3.2+4`. A
# checkout with no tag in its history names `unknown`, and a chart then exits.
#
# compare.sh sources this file. chart.py --test runs it.

# Prints `version=<version>` and `commit=<commit>` for the checkout at $1.
paila_source() {
  local described
  if ! described="$(git -C "$1" describe --tags --match 'v[0-9]*' 2>/dev/null)"; then
    described=unknown
  fi
  if [[ "$described" =~ ^(.*)-([0-9]+)-g[0-9a-f]+$ ]]; then
    described="${BASH_REMATCH[1]}+${BASH_REMATCH[2]}"
  fi
  echo "version=$described"
  echo "commit=$(git -C "$1" rev-parse --short HEAD 2>/dev/null || echo unknown)"
}
