// Copyright The Mumble Developers. All rights reserved.
// Use of this source code is governed by a BSD-style license
// that can be found in the LICENSE file at the root of the
// Mumble source tree or at <https://www.mumble.info/LICENSE>.

#include "MumbleProtocol.h"
#include "MumbleUDP.pb.h"
#include "VideoFramePacketizer.h"

#include <QByteArray>
#include <QObject>
#include <QTest>

#include <cstddef>
#include <cstdint>
#include <vector>

class TestVideoFramePacketizer : public QObject {
	Q_OBJECT

private slots:
	void preservesWireBytes_data() const {
		QTest::addColumn< int >("size");
		QTest::newRow("tiny") << 1;
		QTest::newRow("below-boundary") << 899;
		QTest::newRow("full-fragment") << 900;
		QTest::newRow("short-tail") << 901;
		QTest::newRow("large-keyframe") << 65536;
	}

	void preservesWireBytes() const {
		QFETCH(int, size);
		QByteArray data(size, Qt::Uninitialized);
		for (int i = 0; i < size; ++i) {
			data[i] = static_cast< char >((i + (i / 900)) & 0xff);
		}
		for (bool keyFrame : { false, true }) {
			const std::vector< std::vector< unsigned char > > packets =
				Mumble::Video::packetizeFrame(42, data, 99, 1920, 1080, keyFrame);
			QCOMPARE(packets.size(), static_cast< std::size_t >((size + 899) / 900));
			for (std::size_t i = 0; i < packets.size(); ++i) {
				// Fresh messages describe the original wire contract. In particular,
				// a short final fragment must not retain a previous payload's tail.
				MumbleUDP::Video expected;
				expected.set_sender_session(42);
				expected.set_codec(MumbleUDP::Video_Codec_H264);
				expected.set_width(1920);
				expected.set_height(1080);
				expected.set_frame_number(99);
				expected.set_fragment_index(static_cast< std::uint32_t >(i));
				expected.set_fragment_count(static_cast< std::uint32_t >(packets.size()));
				const QByteArray payload = data.mid(static_cast< qsizetype >(i) * 900, 900);
				expected.set_video_data(payload.constData(), static_cast< std::size_t >(payload.size()));
				expected.set_is_keyframe(keyFrame && i == 0);
				const std::string serialized = expected.SerializeAsString();
				QCOMPARE(packets[i].size(), serialized.size() + 1);
				QCOMPARE(QByteArray(reinterpret_cast< const char * >(packets[i].data() + 1),
									static_cast< qsizetype >(packets[i].size() - 1)),
						 QByteArray(serialized.data(), static_cast< qsizetype >(serialized.size())));
			}
		}
	}

	void rejectsInvalidFrames() const {
		QVERIFY(Mumble::Video::packetizeFrame(1, {}, 2, 1280, 720, false).empty());
		QVERIFY(Mumble::Video::packetizeFrame(1, QByteArray("frame"), 2, 0, 720, false).empty());
		QVERIFY(Mumble::Video::packetizeFrame(1, QByteArray("frame"), 2, 1280, 0, false).empty());
	}

	void preservesFrameMetadataAcrossFragments() const {
		QByteArray encodedData(2000, '\0');
		for (int i = 0; i < encodedData.size(); ++i)
			encodedData[i] = static_cast< char >(i % 127);

		const std::vector< std::vector< unsigned char > > packets =
			Mumble::Video::packetizeFrame(42, encodedData, 99, 1920, 1080, true);
		QCOMPARE(packets.size(), std::size_t(3));

		QByteArray reconstructed;
		for (std::size_t i = 0; i < packets.size(); ++i) {
			const std::vector< unsigned char > &packet = packets[i];
			QVERIFY(!packet.empty());
			QCOMPARE(packet[0], static_cast< unsigned char >(Mumble::Protocol::UDPMessageType::Video));

			MumbleUDP::Video videoMsg;
			QVERIFY(videoMsg.ParseFromArray(packet.data() + 1, static_cast< int >(packet.size() - 1)));
			QCOMPARE(videoMsg.sender_session(), std::uint32_t(42));
			QCOMPARE(videoMsg.codec(), MumbleUDP::Video_Codec_H264);
			QCOMPARE(videoMsg.width(), std::uint32_t(1920));
			QCOMPARE(videoMsg.height(), std::uint32_t(1080));
			QCOMPARE(videoMsg.frame_number(), std::uint64_t(99));
			QCOMPARE(videoMsg.fragment_index(), static_cast< std::uint32_t >(i));
			QCOMPARE(videoMsg.fragment_count(), std::uint32_t(3));
			QCOMPARE(videoMsg.is_keyframe(), i == 0);
			reconstructed.append(videoMsg.video_data().data(), static_cast< qsizetype >(videoMsg.video_data().size()));
		}

		QCOMPARE(reconstructed, encodedData);
	}
};

QTEST_APPLESS_MAIN(TestVideoFramePacketizer)
#include "TestVideoFramePacketizer.moc"
