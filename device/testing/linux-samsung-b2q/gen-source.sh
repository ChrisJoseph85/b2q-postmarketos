#!/bin/sh
# Generate the pinned Linux source tarball from a local torvalds/linux clone.
# This is the tarball referenced by APKBUILD (source=linux-<commit>.tar.gz).
#
# Usage: ./gen-source.sh [path-to-linux-git-clone] [output-file]
#
# The archive is deterministic for a given commit: `git archive` writes the
# exact tree of the commit and `gzip -n` omits the timestamp.
set -eu

commit=d74658b96e25068f71203c4be3d2c2c827f8b10c
srcdir=${1:-/home/cj/flip3-scratch/kernels/mainline-linux}
out=${2:-linux-$commit.tar.gz}

git -C "$srcdir" cat-file -e "$commit^{commit}"
git -C "$srcdir" archive --format=tar --prefix="linux-$commit/" "$commit" |
	gzip -n -6 > "$out"

sha512sum "$out"
