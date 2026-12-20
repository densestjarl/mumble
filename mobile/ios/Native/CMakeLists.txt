# SPDX-License-Identifier: BSD-3-Clause
cmake_minimum_required(VERSION 3.28)
project(NobleFileCrypto LANGUAGES C)

# CMake can leave CMAKE_SYSTEM_PROCESSOR empty for an iPhoneOS SDK.
if(CMAKE_SYSTEM_NAME STREQUAL "iOS" AND CMAKE_OSX_ARCHITECTURES)
    set(CMAKE_SYSTEM_PROCESSOR "${CMAKE_OSX_ARCHITECTURES}")
endif()

get_filename_component(deps "${CMAKE_CURRENT_SOURCE_DIR}/../../../3rdparty" ABSOLUTE)
set(CMAKE_ARCHIVE_OUTPUT_DIRECTORY "${CMAKE_BINARY_DIR}/lib")
set(BUILD_SHARED_LIBS OFF)
set(CMAKE_POSITION_INDEPENDENT_CODE ON)

# Use the same submodule revisions and algorithms as the desktop client.
# The portable implementations need neither OpenSSL nor runtimes on iOS.
set(OQS_BUILD_ONLY_LIB ON CACHE BOOL "" FORCE)
if(CMAKE_SYSTEM_NAME STREQUAL "Linux")
    # Swift Crypto already supplies XKCP on Linux. Select liboqs's OpenSSL
    # backend there so the two copies do not export duplicate symbols.
    set(OQS_USE_OPENSSL ON CACHE BOOL "" FORCE)
    set(OQS_USE_SHA3_OPENSSL ON CACHE BOOL "" FORCE)
else()
    set(OQS_USE_OPENSSL OFF CACHE BOOL "" FORCE)
endif()
set(OQS_DIST_BUILD OFF CACHE BOOL "" FORCE)
set(OQS_OPT_TARGET "generic" CACHE STRING "" FORCE)
set(OQS_MINIMAL_BUILD "KEM_ml_kem_768;SIG_ml_dsa_65" CACHE STRING "" FORCE)
add_subdirectory("${deps}/liboqs" oqs EXCLUDE_FROM_ALL)
set_target_properties(oqs PROPERTIES OUTPUT_NAME nobleoqs ARCHIVE_OUTPUT_DIRECTORY "${CMAKE_BINARY_DIR}/lib")

set(argon "${deps}/argon2")
add_library(nobleargon STATIC
    "${argon}/src/argon2.c"
    "${argon}/src/core.c"
    "${argon}/src/encoding.c"
    "${argon}/src/thread.c"
    "${argon}/src/ref.c"
    "${argon}/src/blake2/blake2b.c"
)
target_include_directories(nobleargon PRIVATE "${argon}/include")
configure_file("${argon}/include/argon2.h" include/argon2.h COPYONLY)
add_custom_target(file-crypto ALL DEPENDS oqs nobleargon)
if(APPLE)
    set(wrapper "${CMAKE_CURRENT_SOURCE_DIR}/../Sources/CFileCrypto")
    add_library(filewrapper STATIC "${wrapper}/CFileCrypto.c")
    target_include_directories(filewrapper PRIVATE "${wrapper}/include"
        "${CMAKE_BINARY_DIR}/oqs/include" "${CMAKE_BINARY_DIR}/include")
    add_dependencies(file-crypto filewrapper)
endif()
