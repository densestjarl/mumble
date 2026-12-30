// Copyright The Mumble Developers. All rights reserved.
// BSD-style license: see LICENSE at the source root.

#include <QByteArray>
#include <cstdio>

int main() {
	QByteArray buffer(96000, 'x');
	const char *before       = buffer.constData();
	const qsizetype capacity = buffer.capacity();
	buffer.remove(0, 1920);
	const bool advanced = buffer.constData() == before + 1920;
	std::printf("{\"qt6_remove_advances_pointer\": %s, \"consumed_bytes\": 1920, \"remaining_bytes\": %lld, "
				"\"capacity_before\": %lld, \"capacity_after\": %lld}\n",
				advanced ? "true" : "false", static_cast< long long >(buffer.size()),
				static_cast< long long >(capacity), static_cast< long long >(buffer.capacity()));
	return advanced && buffer.size() == 94080 && buffer == QByteArray(94080, 'x') ? 0 : 1;
}
