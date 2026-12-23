#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
# A private overlay: files an owner adds to the image of his own unit and that
# must never be in a repository, a release or anybody else's hands. Nothing
# here knows what such files are. Last step of the gt-be98-os target-finalize
# hook (after /etc/gt-be98-release is written); it changes nothing in a build
# without the key below, and it never deletes anything.
#
# Key of the local configuration ($GT_BE98_LOCAL_CONF):
#   PRIVATE_OVERLAY   an absolute directory, mode 0700, in no git work tree:
#     DIR/root/   files, directories and symbolic links ADDED to the rootfs with
#                 their modes. A path the image already has is refused
#                 (LAB_OVERLAY replaces defaults), so is a path with unusual
#                 characters or a special file.
#     DIR/check   optional, executable: runs before anything is added, with
#                 TARGET_DIR, BUILD_DIR and GT_BE98_RELEASE in the environment;
#                 if it fails, the build fails.
#     DIR/finish  optional, executable, the same environment: runs after the
#                 files were added; if it fails, the build fails.
# The image then carries the marker /etc/gt-be98-private-overlay, and
# ml-bootfs.info says so (post-image.sh). What was added is listed in
# $BUILD_DIR/gt-be98-private-overlay.list: a rebuild of the same output
# directory may refresh exactly these files. A file of that list that the
# overlay no longer has, or the marker without the key, stops the build: that
# output directory needs a person, or a new one is used.
#
# RELEASE=1 (GT_BE98_RELEASE=y): the build fails when the key is set, and when
# the target directory carries the marker, whatever put it there: a release is
# built in an output directory that never held a private overlay. build.sh,
# post-image.sh and release-check.sh check the same, before and after.
set -eu
: "${TARGET_DIR:?}"
CONF=${GT_BE98_LOCAL_CONF:-}
PRIVATE_OVERLAY=
if [ -n "$CONF" ]; then
	[ -f "$CONF" ] || { echo "gt-be98-os: local configuration $CONF missing" >&2; exit 1; }
	. "$CONF"
fi
MARK=etc/gt-be98-private-overlay
LIST=${BUILD_DIR:+$BUILD_DIR/gt-be98-private-overlay.list}
die() { echo "gt-be98-os: private overlay: $*" >&2; exit 1; }
there() { [ -e "$1" ] || [ -L "$1" ]; }

if [ "${GT_BE98_RELEASE:-}" = y ]; then
	[ -z "$PRIVATE_OVERLAY" ] || die "RELEASE=1: PRIVATE_OVERLAY must be empty in a release image"
	! there "$TARGET_DIR/$MARK" ||
		die "RELEASE=1: the target directory carries /$MARK: it held a private overlay. Build a release in a new output directory"
	exit 0
fi
if [ -z "$PRIVATE_OVERLAY" ]; then
	! there "$TARGET_DIR/$MARK" ||
		die "the target directory carries /$MARK, but PRIVATE_OVERLAY is not set: its files are still there. Use a new output directory"
	exit 0
fi

D=$PRIVATE_OVERLAY
[ -n "$LIST" ] || die "BUILD_DIR is not set"
case "$D" in /*) ;; *) die "PRIVATE_OVERLAY: an absolute path" ;; esac
[ -d "$D/root" ] && [ ! -L "$D" ] || die "$D: no directory with root/ in it"
[ "$(stat -c %a "$D")" = 700 ] || die "$D: mode $(stat -c %a "$D"), must be 700"
if command -v git > /dev/null 2>&1 && git -C "$D" rev-parse --git-dir > /dev/null 2>&1; then
	die "$D is inside a git repository: keep a private overlay out of every work tree"
fi
x=$(cd "$D/root" && find . ! -type d ! -type f ! -type l)
[ -z "$x" ] || die "only files, directories and symbolic links:" $x
x=$(cd "$D/root" && find . -name '*[!A-Za-z0-9._+-]*')
[ -z "$x" ] || die "unexpected characters in a name"
L=$(cd "$D/root" && find . ! -type d | sed 's|^\./||' | LC_ALL=C sort)
[ -n "$L" ] || die "$D/root is empty"
# what an earlier build of this output directory added
OLD=
if there "$TARGET_DIR/$MARK"; then
	[ -f "$LIST" ] || die "the target directory carries /$MARK, but there is no list of what was added. Use a new output directory"
	OLD=$(cat "$LIST")
	for p in $OLD; do
		printf '%s\n' "$L" | grep -qxF -- "$p" || die "$p was added by an earlier build and is no longer in the overlay. Use a new output directory"
	done
fi
for p in $L; do
	there "$TARGET_DIR/$p" || continue
	printf '%s\n' "$OLD" | grep -qxF -- "$p" || die "$p: the image has it already"
	if [ -L "$D/root/$p" ]; then [ -L "$TARGET_DIR/$p" ]; else [ -f "$TARGET_DIR/$p" ] && [ ! -L "$TARGET_DIR/$p" ]; fi ||
		die "$p: a file and a link changed places since the earlier build. Use a new output directory"
done
export TARGET_DIR BUILD_DIR
export GT_BE98_RELEASE=${GT_BE98_RELEASE:-}
if [ -e "$D/check" ]; then
	[ -x "$D/check" ] || die "$D/check is not executable"
	"$D/check" || die "its own check refused this build"
fi
# the list and the marker first: a build that stops half way is recognised
printf '%s\n' "$L" > "$LIST"
printf 'private overlay: this image is for one unit and must never be published\n' > "$TARGET_DIR/$MARK"
for p in $L; do
	mkdir -p "$TARGET_DIR/$(dirname "$p")"
	if [ -L "$D/root/$p" ]; then ln -sfn "$(readlink "$D/root/$p")" "$TARGET_DIR/$p"
	else cp --preserve=mode "$D/root/$p" "$TARGET_DIR/$p"; fi
done
if [ -e "$D/finish" ]; then
	[ -x "$D/finish" ] || die "$D/finish is not executable"
	"$D/finish" || die "its own last step failed"
fi
echo "gt-be98-os: private overlay: $(printf '%s\n' "$L" | wc -l) file(s) added, marker /$MARK. NEVER PUBLISH THIS IMAGE"
