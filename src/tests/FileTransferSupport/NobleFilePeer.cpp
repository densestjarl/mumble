// Copyright The Mumble Developers. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file at the root of the Mumble source tree.

// Test-only peer for the Swift package. The production desktop engine owns
// all handshake, manifest, chunk and receipt handling. Pipes replace only
// relay routing. Each invocation uses a fresh, in-memory test identity.
#include "PQFileTransfer/crypto/SigMLDSA65.h"
#include "PQFileTransfer/engine/FileTransferEngine.h"
#include "PQFileTransfer/identity/FTIdentity.h"

#include <QCoreApplication>
#include <QFile>
#include <QSocketNotifier>
#include <QTemporaryDir>
#include <QTimer>

#include <cstdio>
#include <unistd.h>

namespace {
constexpr unsigned int remote = 42;

void sendLine(const QByteArray &line) {
	if (std::fwrite(line.constData(), 1, static_cast< std::size_t >(line.size()), stdout)
			!= static_cast< std::size_t >(line.size())
		|| std::fputc('\n', stdout) == EOF || std::fflush(stdout) != 0)
		QCoreApplication::exit(1);
}
} // namespace

int main(int argc, char **argv) {
	QCoreApplication app(argc, argv);
	const bool sending        = app.arguments().contains(QStringLiteral("--send"));
	const bool protectedFile  = app.arguments().contains(QStringLiteral("--password"));
	const QByteArray password = protectedFile ? QByteArray("test-only password") : QByteArray();
	const QByteArray sample(71 * 1024 + 7, 'n');
	QTemporaryDir directory;
	const auto path = directory.filePath(QStringLiteral("sample.bin"));

	PQFT::SigMLDSA65 signer;
	PQFT::SecureBytes secret;
	QByteArray key;
	if (!directory.isValid() || !signer.keypair(key, secret))
		return 1;

	PQFT::FileTransferEngine engine;
	PQFT::FileTransferEngine::Config config;
	config.chunkSize              = 32 * 1024;
	config.sendRateBytesPerSecond = 0;
	engine.setConfig(config);
	engine.setIdentity(key, [&](QByteArray &signature, const QByteArray &message, const QByteArray &context) {
		return signer.sign(signature, secret, message, context);
	});
	engine.setTransport([](unsigned int, const QByteArray &frame) { sendLine("C " + frame.toBase64()); },
						[](const QByteArray &id, quint64 index, quint64 count, const QByteArray &data) {
							sendLine("D " + id.toBase64() + " " + QByteArray::number(index) + " "
									 + QByteArray::number(count) + " " + data.toBase64());
						});

	using Info = PQFT::FTTransferInfo;
	QObject::connect(&engine, &PQFT::FileTransferEngine::transferUpdated, &app, [&](const Info &info) {
		if (info.state == Info::State::WaitingPassword) {
			QTimer::singleShot(0, &engine, [&, id = info.transferId]() { engine.providePassword(id, password); });
		} else if (info.state == Info::State::Ready) {
			QTimer::singleShot(0, &engine, [&, id = info.transferId]() { engine.saveTransferAs(id, path); });
		} else if (info.state == Info::State::Saved) {
			QFile file(path);
			if ((sending && !info.deliveredRecipients.contains(remote))
				|| (!sending && (!file.open(QIODevice::ReadOnly) || file.readAll() != sample))) {
				app.exit(1);
				return;
			}
			sendLine("OK");
			app.quit();
		} else if (info.state == Info::State::Failed || info.state == Info::State::Aborted) {
			app.exit(1);
		}
	});

	const auto localPin = PQFT::identityFingerprint(key);
	sendLine("P " + localPin.toBase64());
	bool paired = false;
	auto handle = [&](const QList< QByteArray > &fields) {
		if (!paired && fields.size() == 2 && fields[0] == "P") {
			const auto pin = QByteArray::fromBase64(fields[1]);
			if (pin.size() != 48)
				return false;
			paired = true;
			engine.setPinLookup([pin](unsigned int) { return pin; });
			sendLine("Q " + PQFT::safetyQrPayload(localPin, pin).toBase64());
			sendLine("S " + PQFT::safetyNumber(localPin, pin).toUtf8());
			if (sending) {
				QFile file(path);
				if (!file.open(QIODevice::WriteOnly) || file.write(sample) != sample.size())
					return false;
				file.close();
				return engine.startSend(path, QStringLiteral("application/octet-stream"), protectedFile, password,
										{ { remote, pin } })
					   > 0;
			}
		} else if (paired && fields.size() == 2 && fields[0] == "C") {
			engine.onControlMessage(remote, QByteArray::fromBase64(fields[1]));
		} else if (paired && fields.size() == 5 && fields[0] == "D") {
			engine.onDataMessage(remote, QByteArray::fromBase64(fields[1]), fields[2].toULongLong(),
								 fields[3].toULongLong(), QByteArray::fromBase64(fields[4]));
		} else {
			return false;
		}
		return true;
	};

	QByteArray pending;
	QSocketNotifier input(STDIN_FILENO, QSocketNotifier::Read);
	QObject::connect(&input, &QSocketNotifier::activated, &app, [&]() {
		char buffer[8192];
		const auto size = ::read(STDIN_FILENO, buffer, sizeof(buffer));
		if (size <= 0 || pending.size() > 2 * 1024 * 1024) {
			app.exit(1);
			return;
		}
		pending.append(buffer, size);
		qsizetype newline;
		while ((newline = pending.indexOf('\n')) >= 0) {
			const auto line = pending.left(newline);
			pending.remove(0, newline + 1);
			if (!handle(line.split(' '))) {
				app.exit(1);
				return;
			}
		}
	});
	QTimer::singleShot(30000, &app, [&]() { app.exit(1); });
	return app.exec();
}
