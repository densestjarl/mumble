# Copyright The Mumble Developers. All rights reserved.
# Use of this source code is governed by a BSD-style license
# that can be found in the LICENSE file at the root of the
# Mumble source tree or at <https://www.mumble.info/LICENSE>.

# Configure from the parent project's tests with -Dvideo-pipeline-benchmark=ON.
add_executable(BenchmarkVideoPipeline BenchmarkVideoPipeline.cpp)
target_include_directories(BenchmarkVideoPipeline PRIVATE "${CMAKE_SOURCE_DIR}/src/mumble")
target_link_libraries(BenchmarkVideoPipeline PRIVATE mumble_client_lib ${CMAKE_DL_LIBS})

find_package(PkgConfig REQUIRED)
pkg_check_modules(VIDEO_BENCH_CODEC REQUIRED IMPORTED_TARGET libavcodec)
add_library(video_allocations SHARED allocations.c)
target_link_libraries(video_allocations PRIVATE PkgConfig::VIDEO_BENCH_CODEC ${CMAKE_DL_LIBS})
