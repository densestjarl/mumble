# Copyright The Mumble Developers. All rights reserved.
# Use of this source code is governed by a BSD-style license
# that can be found in the LICENSE file at the root of the
# Mumble source tree or at <https://www.mumble.info/LICENSE>.

mumble_add_client_test(TestScreenCapture TestScreenCapture.cpp)
add_test(NAME TestScreenCapture COMMAND $<TARGET_FILE:TestGuiRunner> TestScreenCapture)
set_tests_properties(TestScreenCapture PROPERTIES TIMEOUT 60)
mumble_client_test_runtime(TestScreenCapture)
