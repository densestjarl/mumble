#!/usr/bin/env bash

set -e
set -x

os=$1
build_type=$2
arch=$3

# Turn variables into lowercase
os="${os,,}"
# only consider name up to the hyphen
os=$(echo "$os" | sed 's/-.*//')
build_type="${build_type,,}"
arch="${arch,,}"


OS_SPECIFIC_CMAKE_OPTIONS=""
CI_SPECIFIC_CMAKE_OPTIONS=""

if [[ -n "${MUMBLE_CI_TESTS:-}" ]]; then
	CI_SPECIFIC_CMAKE_OPTIONS="$CI_SPECIFIC_CMAKE_OPTIONS -Dtests=$MUMBLE_CI_TESTS"
fi

if [[ -n "${MUMBLE_CI_LTO:-}" ]]; then
	CI_SPECIFIC_CMAKE_OPTIONS="$CI_SPECIFIC_CMAKE_OPTIONS -Dlto=$MUMBLE_CI_LTO"
fi

if ! [[ "$build_type" = "static" ]]; then
	OS_SPECIFIC_CMAKE_OPTIONS="$OS_SPECIFIC_CMAKE_OPTIONS -DCMAKE_PROJECT_TOP_LEVEL_INCLUDES=cmake/mumble_dependency_provider.cmake -DBoost_NO_BOOST_CMAKE=ON"
fi

case "$os" in
	"ubuntu")
		OS_SPECIFIC_CMAKE_OPTIONS="$OS_SPECIFIC_CMAKE_OPTIONS -Ddatabase-sqlite-tests=ON"
		OS_SPECIFIC_CMAKE_OPTIONS="$OS_SPECIFIC_CMAKE_OPTIONS -Ddatabase-mysql-tests=ON"
		OS_SPECIFIC_CMAKE_OPTIONS="$OS_SPECIFIC_CMAKE_OPTIONS -Ddatabase-postgresql-tests=ON"
		if [[ "$build_type" = "shared" ]]; then
			OS_SPECIFIC_CMAKE_OPTIONS="$OS_SPECIFIC_CMAKE_OPTIONS -Dvideo-pipeline-benchmark=ON"
		fi
		;;
	"debian")
		OS_SPECIFIC_CMAKE_OPTIONS="$OS_SPECIFIC_CMAKE_OPTIONS -Ddatabase-sqlite-tests=ON"
		OS_SPECIFIC_CMAKE_OPTIONS="$OS_SPECIFIC_CMAKE_OPTIONS -Ddatabase-mysql-tests=OFF"
		OS_SPECIFIC_CMAKE_OPTIONS="$OS_SPECIFIC_CMAKE_OPTIONS -Ddatabase-postgresql-tests=OFF"
		;;
	"windows")
		if ! [[ "$arch" = "x86_64" ]]; then
			echo "Unsupported architecture '$arch'"
			exit 1
		fi

		eval "$( "C:/vcvars-bash/vcvarsall.sh" x64 )"

		PATH="$PATH:/C/WixSharp"
		echo "PATH=$(cygpath --windows --path "$PATH")" >> "$GITHUB_ENV"

		OS_SPECIFIC_CMAKE_OPTIONS="$OS_SPECIFIC_CMAKE_OPTIONS -Ddatabase-sqlite-tests=ON"
		OS_SPECIFIC_CMAKE_OPTIONS="$OS_SPECIFIC_CMAKE_OPTIONS -Ddatabase-mysql-tests=ON"
		OS_SPECIFIC_CMAKE_OPTIONS="$OS_SPECIFIC_CMAKE_OPTIONS -Ddatabase-postgresql-tests=OFF"
		OS_SPECIFIC_CMAKE_OPTIONS="$OS_SPECIFIC_CMAKE_OPTIONS -Dpackaging=ON"
		if [[ -n "${MUMBLE_CI_PACKAGING:-}" ]]; then
			CI_SPECIFIC_CMAKE_OPTIONS="$CI_SPECIFIC_CMAKE_OPTIONS -Dpackaging=$MUMBLE_CI_PACKAGING"
		fi
		OS_SPECIFIC_CMAKE_OPTIONS="$OS_SPECIFIC_CMAKE_OPTIONS -Dasio=ON"
		OS_SPECIFIC_CMAKE_OPTIONS="$OS_SPECIFIC_CMAKE_OPTIONS -Dg15=ON"

		if [[ "$MUMBLE_SKIP_MSI_REBUILD" = "ON" ]]; then
			OS_SPECIFIC_CMAKE_OPTIONS="$OS_SPECIFIC_CMAKE_OPTIONS -Dskip-msi-rebuild=ON"
		fi

		if [[ -n "$MUMBLE_USE_ELEVATION" ]]; then
			OS_SPECIFIC_CMAKE_OPTIONS="$OS_SPECIFIC_CMAKE_OPTIONS -Delevation=ON"
		fi
		;;
	"macos")
		OS_SPECIFIC_CMAKE_OPTIONS="$OS_SPECIFIC_CMAKE_OPTIONS -Ddatabase-sqlite-tests=ON"
		OS_SPECIFIC_CMAKE_OPTIONS="$OS_SPECIFIC_CMAKE_OPTIONS -Ddatabase-mysql-tests=OFF"
		OS_SPECIFIC_CMAKE_OPTIONS="$OS_SPECIFIC_CMAKE_OPTIONS -Ddatabase-postgresql-tests=ON"
		OS_SPECIFIC_CMAKE_OPTIONS="$OS_SPECIFIC_CMAKE_OPTIONS -DCMAKE_OSX_ARCHITECTURES=$arch"
		;;
	*)
		echo "OS $os is not supported"
		exit 1
		;;
esac


buildDir="${GITHUB_WORKSPACE}/build"

mkdir -p "$buildDir"

cd "$buildDir"

# Run cmake with all necessary options
cmake -G Ninja \
	  -S "$GITHUB_WORKSPACE" \
	  -DCMAKE_BUILD_TYPE=$BUILD_TYPE \
	  -DBUILD_NUMBER=$MUMBLE_BUILD_NUMBER \
	  -DCMAKE_C_COMPILER=$MUMBLE_CC \
	  -DCMAKE_CXX_COMPILER=$MUMBLE_CXX \
	  $OS_SPECIFIC_CMAKE_OPTIONS \
	  $CMAKE_OPTIONS \
	  $CI_SPECIFIC_CMAKE_OPTIONS \
      -DCMAKE_UNITY_BUILD=ON \
	  -Ddisplay-install-paths=ON \
	  $ADDITIONAL_CMAKE_OPTIONS \
	  $VCPKG_CMAKE_OPTIONS

# Actually build
cmake --build . --config $BUILD_TYPE

if [[ "$os" = "macos" && -n "${MUMBLE_MACOS_TOOLS:-}" ]]; then
	# FFmpeg's runtime search path can hide accidental direct links to
	# its shared audio libraries, even when the playback tests pass.
	executable="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' Mumble.app/Contents/Info.plist)"
	dependencies="$(otool -L "Mumble.app/Contents/MacOS/$executable")"
	if grep -E '[/[:space:]]lib(opus|sndfile)(\.[0-9]+)*\.dylib[[:space:]]' <<< "$dependencies"; then
		echo "Expected static Opus and libsndfile in the Intel client" >&2
		exit 1
	fi
fi

if [[ "$os" = "macos" && "${MUMBLE_SKIP_MACOS_DMG:-}" != "ON" ]]; then
	# Build the .dmg file
	cd ..
	RELEASE_VERSION="$(./scripts/mumble-version.py).${MUMBLE_BUILD_NUMBER}"
	./macx/scripts/osxdist.py --version ${RELEASE_VERSION} --source-dir . --binary-dir "$buildDir"
fi
