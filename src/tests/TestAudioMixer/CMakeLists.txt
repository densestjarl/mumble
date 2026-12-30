# Copyright The Mumble Developers. All rights reserved.
# BSD-style license: see LICENSE at the source root.

mumble_add_client_test(TestAudioMixer TestAudioMixer.cpp)
add_test(NAME TestAudioMixer COMMAND $<TARGET_FILE:TestGuiRunner> TestAudioMixer -platform offscreen)
set_tests_properties(TestAudioMixer PROPERTIES TIMEOUT 30 WORKING_DIRECTORY "${CMAKE_BINARY_DIR}")
mumble_client_test_runtime(TestAudioMixer)
