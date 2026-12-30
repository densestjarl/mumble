#!/usr/bin/env bash

set -e
set -x

source "$( dirname "$0" )/common.sh"

verify_required_env_variables_set

if [[ -z "${MUMBLE_MACOS_TOOLS:-}" ]]; then
	brew install coreutils aria2 gnu-tar xz ffmpeg
fi

make_build_env_available "tar.xz"

if [[ -n "${MUMBLE_MACOS_TOOLS:-}" ]]; then
	# CMake appends vcpkg to PKG_CONFIG_PATH. Discard inherited entries
	# so the shared libraries in FFmpeg's prefix are only a fallback.
	echo "PKG_CONFIG_PATH=" >> "$GITHUB_ENV"
	echo "PKG_CONFIG_LIBDIR=$MUMBLE_MACOS_TOOLS/lib/pkgconfig" >> "$GITHUB_ENV"

	# The prebuilt FFmpeg libraries use @rpath install names.
	echo "ADDITIONAL_CMAKE_OPTIONS=$ADDITIONAL_CMAKE_OPTIONS -DCMAKE_BUILD_RPATH=$MUMBLE_MACOS_TOOLS/lib" >> "$GITHUB_ENV"

	# Use the job's own cluster. The database tests connect over TCP.
	pgdata="$RUNNER_TEMP/mumble-postgres"
	initdb -D "$pgdata" --encoding=UTF8 --locale=C --auth-local=peer --auth-host=scram-sha-256
	if ! pg_ctl -D "$pgdata" -l "$RUNNER_TEMP/postgres.log" -o "-h 127.0.0.1" -w start; then
		cat "$RUNNER_TEMP/postgres.log" >&2
		exit 1
	fi
else
	brew install postgresql
	brew link postgresql
	brew services start postgresql
	sleep 5
fi

configure_database_tables "postgresql"
