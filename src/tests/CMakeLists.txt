# Copyright The Mumble Developers. All rights reserved.
# Use of this source code is governed by a BSD-style license
# that can be found in the LICENSE file at the root of the
# Mumble source tree or at <https://www.mumble.info/LICENSE>.

include(project-utils)

find_package("Qt6" COMPONENTS Test REQUIRED)

option(online-tests "Whether or not tests that need a working internet connection should be included" OFF)

# Set output directory
set(CMAKE_RUNTIME_OUTPUT_DIRECTORY "${CMAKE_BINARY_DIR}/tests")

if (static)
	find_package("Qt6" COMPONENTS Widgets REQUIRED)
	if (NOT TARGET Qt6::QOffscreenIntegrationPlugin)
		message(FATAL_ERROR "Unable to locate offscreen plugin (needed for tests)")
	endif()
	add_library(mumble_test_qt_plugins STATIC)
	include_qt_plugin(mumble_test_qt_plugins PRIVATE "QOffscreenIntegrationPlugin")
	target_link_libraries(mumble_test_qt_plugins PUBLIC Qt6::Widgets Qt6::QOffscreenIntegrationPlugin)

	link_libraries(mumble_test_qt_plugins)
endif()

# Call from the directory that owns the test: CMake TEST properties are
# directory-scoped, even though their executable targets are global.
function(mumble_client_test_runtime test_name)
	if(WIN32)
		# Client-object tests live outside the application/DLL directory.
		set_property(TEST ${test_name} APPEND PROPERTY ENVIRONMENT_MODIFICATION
			"PATH=path_list_prepend:$<TARGET_FILE_DIR:mumble>")
		get_target_property(ffmpeg_runtime_dir mumble_client_lib MUMBLE_FFMPEG_RUNTIME_DIRECTORY)
		if(ffmpeg_runtime_dir)
			set_property(TEST ${test_name} APPEND PROPERTY ENVIRONMENT_MODIFICATION
				"PATH=path_list_prepend:${ffmpeg_runtime_dir}")
		endif()
	endif()
endfunction()

# Keep each suite's Qt/custom main and compile settings, but link the large client
# library only once. CTest still invokes a fresh process for every suite.
function(mumble_add_client_test test_name)
	add_library(${test_name} OBJECT ${ARGN})
	set_target_properties(${test_name} PROPERTIES AUTOMOC ON)
	target_include_directories(${test_name} PRIVATE "${CMAKE_SOURCE_DIR}/src/tests"
		"${CMAKE_SOURCE_DIR}/src/mumble")
	target_compile_definitions(${test_name} PRIVATE MUMBLE_CLIENT_TEST_NAME="${test_name}")
	target_link_libraries(${test_name} PRIVATE mumble_client_lib Qt6::Test)
	target_link_libraries(TestGuiRunner PRIVATE ${test_name})
	set_property(TARGET TestGuiRunner APPEND PROPERTY MUMBLE_TEST_SUITES ${test_name})
endfunction()

if(client)
	# Keep test executables outside the Windows product artifact/signing globs
	# (mumble*.exe and *client*.exe), including case-insensitive matches.
	add_executable(TestGuiRunner)
	# Object libraries' PRIVATE dependencies provide link dependencies, but not
	# compile requirements. Match the suites' Qt/PIC/runtime compiler settings.
	target_link_libraries(TestGuiRunner PRIVATE mumble_client_lib Qt6::Test)
	add_subdirectory("TestChatWindow")
	add_subdirectory("TestServerHandlerCrypt")
	add_subdirectory("TestAudioMixer")
	add_subdirectory("TestAudioWizard")
	add_subdirectory("TestDatabasePath")
	add_subdirectory("TestReleaseUpdate")
	add_subdirectory("TestAnimatedImages")
	add_subdirectory("TestChatWebM")
	if(screen-sharing)
		add_subdirectory("TestScreenCapture")
	endif()
	add_subdirectory("TestVideoFramePacketizer")
	add_subdirectory("TestVideoPacketPacer")
	add_subdirectory("TestVideoQualityProfile")
	if(screen-sharing)
		add_subdirectory("TestScreenShareReceiver")
	endif()
	add_subdirectory("TestVideoViewUi")
	add_subdirectory("TestXMLTools")
	if(file-sharing)
		add_subdirectory("FileTransferSupport")
		add_subdirectory("TestFileTransferUi")
		add_subdirectory("TestFileTransferMainWindow")
		add_subdirectory("TestFileTransferManager")
		add_subdirectory("TestPQCrypto")
		add_subdirectory("TestFTIdentity")
		add_subdirectory("TestFileTransferSession")
		add_subdirectory("TestFileTransferEngine")
		if(TARGET mumble-server)
			add_subdirectory("TestFileTransferE2E")
		endif()
	endif()
	if(NOT "${CMAKE_SYSTEM_NAME}" STREQUAL "FreeBSD")
		# For some reason Qt segfaults when executing this test on FreeBSD without a display (even when using the offscreen plugin)
		add_subdirectory("TestSettingsJSONSerialization")
	endif()
	add_subdirectory("OverlayTest")

	get_target_property(client_test_suites TestGuiRunner MUMBLE_TEST_SUITES)
	foreach(test_name IN LISTS client_test_suites)
		string(APPEND CLIENT_TEST_DECLARATIONS "int mumbleTestMain_${test_name}(int, char **);\n")
		string(APPEND CLIENT_TEST_ENTRIES "\t{ \"${test_name}\", mumbleTestMain_${test_name} },\n")
	endforeach()
	configure_file("ClientTestRunner.cpp.in" "${CMAKE_CURRENT_BINARY_DIR}/ClientTestRunner.cpp" @ONLY)
	target_sources(TestGuiRunner PRIVATE "${CMAKE_CURRENT_BINARY_DIR}/ClientTestRunner.cpp")
	add_test(NAME TestClientTestRunner COMMAND Python::Interpreter
		"${CMAKE_CURRENT_SOURCE_DIR}/test_client_test_runner.py"
		$<TARGET_FILE:TestGuiRunner> ${client_test_suites})
	set_tests_properties(TestClientTestRunner PROPERTIES TIMEOUT 180)
	mumble_client_test_runtime(TestClientTestRunner)
endif()

if(server)
	add_subdirectory("TestCrypt")
	add_subdirectory("TestAudioReceiverBuffer")
endif()

# Shared tests
add_subdirectory("TestQtLogger")
add_subdirectory("TestBandwidthRecord")
add_subdirectory("TestConnectionOutputQueue")
add_subdirectory("TestCaseInsensitiveQString")
add_subdirectory("TestCryptographicHash")
add_subdirectory("TestCryptographicRandom")
add_subdirectory("TestDatabase")
add_subdirectory("TestFFDHE")
if(TARGET ipcutils)
	add_subdirectory("TestIPCUtils")
endif()
add_subdirectory("TestPacketDataStream")
add_subdirectory("TestPasswordGenerator")
add_subdirectory("TestMumbleProtocol")
add_subdirectory("TestSelfSignedCertificate")
add_subdirectory("TestServerAddress")
add_subdirectory("TestSSLCiphers")
add_subdirectory("TestSSLLocks")
add_subdirectory("TestStdAbs")
add_subdirectory("TestTimer")
add_subdirectory("TestUnresolvedServerAddress")
add_subdirectory("TestVersion")

if(online-tests)
	message(STATUS "Including online tests - These will fail if you don't have a working internet connection when running them")
	add_subdirectory("TestServerResolver")
else()
	message(STATUS "Omitting online tests - Testing can be performed without an active internet connection")
endif()

option(video-pipeline-benchmark "Build the Linux video pipeline measurement harness" OFF)
if(video-pipeline-benchmark)
	if(NOT client OR NOT screen-sharing OR NOT CMAKE_SYSTEM_NAME STREQUAL "Linux")
		message(FATAL_ERROR "The video pipeline benchmark requires a Linux screen-sharing client")
	endif()
	add_subdirectory("${CMAKE_SOURCE_DIR}/scripts/performance" "video-pipeline-benchmark")
endif()
