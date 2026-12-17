#!/bin/sh
#
# Embeds and signs the frameworks the iOS app needs, the "Embed frameworks"
# phase of Cog.xcodeproj's "Cog iOS" target. Most of them come from projects
# only iOS/CogPlugins.xcodeproj references, which a Copy Files phase in
# Cog.xcodeproj cannot name, so generate_plugins_project.py lists them in
# CogPlugins/EmbeddedFrameworks.xcfilelist, the phase's input file list,
# which Xcode hands this script with the paths resolved.
#
# Does what an Embed Frameworks phase does with "Code Sign On Copy" and
# "Remove Headers On Copy".
#

set -eu

dest="${TARGET_BUILD_DIR}/${FRAMEWORKS_FOLDER_PATH}"
mkdir -p "$dest"

while IFS= read -r framework; do
	[ -n "$framework" ] || continue
	# The list names each framework's binary too, which orders this phase
	# after the links and shows the build system a relink. Only the
	# directories are copied.
	case "$framework" in
	*.framework) ;;
	*) continue ;;
	esac
	name=$(basename "$framework")
	if [ ! -d "$framework" ]; then
		echo "error: $framework was not built"
		exit 1
	fi
	rsync -a --delete --exclude Headers --exclude PrivateHeaders --exclude Modules "$framework/" "$dest/$name/"
	if [ "${CODE_SIGNING_ALLOWED:-NO}" = YES ] && [ -n "${EXPANDED_CODE_SIGN_IDENTITY:-}" ]; then
		codesign --force --sign "$EXPANDED_CODE_SIGN_IDENTITY" ${OTHER_CODE_SIGN_FLAGS:-} \
			--preserve-metadata=identifier,entitlements,flags "$dest/$name"
	fi
done < "$SCRIPT_INPUT_FILE_LIST_0"
