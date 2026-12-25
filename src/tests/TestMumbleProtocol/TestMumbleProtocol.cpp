// Copyright The Mumble Developers. All rights reserved.
// Use of this source code is governed by a BSD-style license
// that can be found in the LICENSE file at the root of the
// Mumble source tree or at <https://www.mumble.info/LICENSE>.

#include "Mumble.pb.h"
#include "MumbleProtocol.h"
#include "MumbleUDP.pb.h"
#include "Version.h"

#include <QObject>
#include <QtTest>

#include <cstring>
#include <span>
#include <sstream>
#include <string>
#include <utility>

using namespace mumble;

namespace mumble {
namespace Protocol {
	// Add toString functions for use by QCOMPARE

	char *toString(const Protocol::AudioData &data) {
		std::stringstream stream;
		stream << "{ payload: {" << static_cast< const void * >(data.payload.data()) << ", " << data.payload.size()
			   << "}, frameNumber: " << data.frameNumber << ", isLastFrame: " << data.isLastFrame
			   << ", senderSession: " << data.senderSession << ", targetOrContext: " << data.targetOrContext
			   << ", usedCodec: " << static_cast< int >(data.usedCodec)
			   << ", containsPositionalData: " << data.containsPositionalData;
		if (data.containsPositionalData) {
			stream << ", position: {";

			for (unsigned int i = 0; i < data.position.size(); ++i) {
				stream << data.position[i];

				if (i + 1 < data.position.size()) {
					stream << ", ";
				}
			}

			stream << "}";
		}
		stream << ", volumeAdjustment: " << data.volumeAdjustment.factor << " }";

		std::string str = stream.str();

		char *charArray = new char[str.size() + 1];

		std::strcpy(charArray, str.c_str());

		return charArray;
	}

	char *toString(const Protocol::PingData &data) {
		std::stringstream stream;

		stream << "{ timestamp: " << data.timestamp
			   << ", requestAdditionalInformation: " << data.requestAdditionalInformation
			   << ", containsAdditionalInformation: " << data.containsAdditionalInformation
			   << ", userCount: " << data.userCount << ", maxUserCount: " << data.maxUserCount
			   << ", maxBandwidthPerUser: " << data.maxBandwidthPerUser << " }";

		std::string str = stream.str();

		char *charArray = new char[str.size() + 1];

		std::strcpy(charArray, str.c_str());

		return charArray;
	}


	template< Role role > class TestAudioEncoder : public UDPAudioEncoder< role > {
	public:
		using UDPAudioEncoder< role >::UDPAudioEncoder;

		// Expose these functions publicly for testing-purposes
		using UDPAudioEncoder< role >::getPreEncodedContext;
		using UDPAudioEncoder< role >::getPreEncodedVolumeAdjustment;
	};

} // namespace Protocol
} // namespace mumble

// Video is an additive protobuf UDP type; exercise both client and server decoders.
template< mumble::Protocol::Role role > void do_test_video() {
	using namespace mumble::Protocol;
	UDPDecoder< role > decoder;
	decoder.setProtocolVersion(PROTOBUF_INTRODUCTION_VERSION);
	QCOMPARE(static_cast< int >(UDPMessageType::Audio), 0);
	QCOMPARE(static_cast< int >(UDPMessageType::Ping), 1);
	QCOMPARE(static_cast< int >(UDPMessageType::Video), 2);

	MumbleUDP::Video msg;
	msg.set_sender_session(42);
	msg.set_codec(MumbleUDP::Video_Codec_H264);
	msg.set_width(1280);
	msg.set_height(720);
	msg.set_frame_number(123);
	msg.set_fragment_index(1);
	msg.set_fragment_count(2);
	msg.set_video_data("fragment");
	msg.set_is_keyframe(true);
	std::vector< byte > packet;
	const auto encode = [&msg, &packet]() {
		packet.resize(msg.ByteSizeLong() + 1);
		packet[0] = static_cast< byte >(UDPMessageType::Video);
		return msg.SerializeToArray(packet.data() + 1, static_cast< int >(packet.size() - 1));
	};
	QVERIFY(encode());
	QVERIFY(decoder.decode(packet));
	QCOMPARE(decoder.getMessageType(), UDPMessageType::Video);
	const auto data = decoder.getVideoData();
	QCOMPARE(data.senderSession, 42u);
	QCOMPARE(data.codec, MumbleUDP::Video_Codec_H264);
	QCOMPARE(data.width, 1280u);
	QCOMPARE(data.height, 720u);
	QCOMPARE(data.frameNumber, 123u);
	QCOMPARE(data.fragmentIndex, 1u);
	QCOMPARE(data.fragmentCount, 2u);
	QVERIFY(data.isKeyFrame);
	QCOMPARE(std::string(reinterpret_cast< const char * >(data.payload.data()), data.payload.size()), "fragment");
	QVERIFY(!decoder.decode(packet, true)); // Unauthenticated UDP probing only permits pings.

	msg.set_fragment_index(2);
	QVERIFY(encode());
	QVERIFY(!decoder.decode(packet));
	msg.set_fragment_index(1);
	msg.set_width(0);
	QVERIFY(encode());
	QVERIFY(!decoder.decode(packet));
	msg.set_width(1280);
	msg.clear_video_data();
	QVERIFY(encode());
	QVERIFY(!decoder.decode(packet));
}

template< mumble::Protocol::Role encoderRole, mumble::Protocol::Role decoderRole > void do_test_ping() {
	mumble::Protocol::UDPPingEncoder< encoderRole > encoder;
	mumble::Protocol::UDPDecoder< decoderRole > decoder;

	for (Version::full_t version : { Version::fromComponents(1, 3, 0), Protocol::PROTOBUF_INTRODUCTION_VERSION }) {
		qWarning("Using protocol version %s", Version::toString(Version::get()).toStdString().c_str());

		// Note: When the decoder is set to a version < PROTOBUF_INTRODUCTION_VERSION, it can decode pings in
		// either format
		encoder.setProtocolVersion(version);

		Protocol::PingData data;
		data.timestamp = 42;

		// Regular connectivity ping
		auto encodedData = encoder.encodePingPacket(data);
		QVERIFY(decoder.decode(encodedData));

		QCOMPARE(decoder.getMessageType(), Protocol::UDPMessageType::Ping);
		QCOMPARE(decoder.getPingData(), data);

		// Extended ping (request)
#ifdef _MSVC_LANG
#	pragma warning(push)
		// Disable warning about this if condition being constant
		// TODO: Use if constexpr as soon as we have moved to C++17 (or higher)
#	pragma warning(disable : 4127)
#endif
		if (decoderRole == Protocol::Role::Server) {
#ifdef _MSVC_LANG
#	pragma warning(pop)
#endif
			QVERIFY(encoderRole == Protocol::Role::Client);

			data.requestAdditionalInformation = true;

			encodedData = encoder.encodePingPacket(data);
			QVERIFY(decoder.decode(encodedData));

			QCOMPARE(decoder.getMessageType(), Protocol::UDPMessageType::Ping);
			QCOMPARE(decoder.getPingData(), data);
		} else {
			QVERIFY(encoderRole == Protocol::Role::Server);

			data.containsAdditionalInformation = true;
			data.userCount                     = 12;
			data.maxUserCount                  = 42;
			data.maxBandwidthPerUser           = 512;

			encodedData = encoder.encodePingPacket(data);
			QVERIFY(decoder.decode(encodedData));

			QCOMPARE(decoder.getMessageType(), Protocol::UDPMessageType::Ping);
		}
	}
}

void printData(std::span< const Protocol::byte > data) {
	QString str = "Data is: { ";
	for (Protocol::byte current : data) {
		str += QString::number(static_cast< int >(current)) + " ";
	}
	str += " }";

	qDebug() << str;
}

template< Protocol::Role encoderRole, Protocol::Role decoderRole > void do_test_audio() {
	Protocol::UDPAudioEncoder< encoderRole > encoder;
	Protocol::UDPDecoder< decoderRole > decoder;

	std::string payloadData = "I am the payload";

	for (Version::full_t version : { Version::fromComponents(1, 3, 0), Protocol::PROTOBUF_INTRODUCTION_VERSION }) {
		Version::component_t major, minor, patch;
		Version::getComponents(major, minor, patch, version);
		qWarning("Using protocol version %d.%d.%d", major, minor, patch);

		encoder.setProtocolVersion(version);
		decoder.setProtocolVersion(version);

		Protocol::AudioData data;
		data.payload = { reinterpret_cast< const Protocol::byte * >(payloadData.c_str()), payloadData.size() };

		data.frameNumber            = 12;
		data.containsPositionalData = true;
		data.position               = { 3, 2, 1 };
		data.isLastFrame            = true;
		data.usedCodec              = Protocol::AudioCodec::Opus;
		if (version >= Protocol::PROTOBUF_INTRODUCTION_VERSION && decoderRole == Protocol::Role::Client) {
			// Transmitting volume adjustment is only supported in the new packet format
			// and only in the server->client direction
			data.volumeAdjustment = VolumeAdjustment::fromFactor(1.4f);
		}

#ifdef _MSVC_LANG
#	pragma warning(push)
		// Disable warning about this if condition being constant
		// TODO: Use if constexpr as soon as we have moved to C++17 (or higher)
#	pragma warning(disable : 4127)
#endif
		if (decoderRole == Protocol::Role::Client) {
#ifdef _MSVC_LANG
#	pragma warning(pop)
#endif
			QVERIFY(encoder.getRole() == Protocol::Role::Server);

			data.targetOrContext = Protocol::AudioContext::SHOUT;
			data.senderSession   = 42;
		} else {
			QVERIFY(encoder.getRole() == Protocol::Role::Client);

			data.targetOrContext = Protocol::ReservedTargetIDs::SERVER_LOOPBACK;
		}

		auto encodedData = encoder.encodeAudioPacket(data);
		QVERIFY(!encodedData.empty());

		QVERIFY(decoder.decode(encodedData));

		QCOMPARE(decoder.getMessageType(), Protocol::UDPMessageType::Audio);
		QCOMPARE(decoder.getAudioData(), data);

		qWarning() << "Partial re-encoding";

		// Re-encode fields from the "variable" part
		data.targetOrContext = Protocol::AudioContext::LISTEN;
		if (version >= Protocol::PROTOBUF_INTRODUCTION_VERSION && decoderRole == Protocol::Role::Client) {
			data.volumeAdjustment = VolumeAdjustment::fromFactor(0.9f);
		}

		encodedData = encoder.updateAudioPacket(data);
		QVERIFY(!encodedData.empty());

		QVERIFY(decoder.decode(encodedData));

		QCOMPARE(decoder.getMessageType(), Protocol::UDPMessageType::Audio);
		QCOMPARE(decoder.getAudioData(), data);

		qWarning() << "Removing positional data";
		// Update the audio packet to no longer contain positional data.
		data.containsPositionalData = false;
		data.targetOrContext        = Protocol::AudioContext::NORMAL;

		encoder.dropPositionalData();

		encodedData = encoder.updateAudioPacket(data);
		QVERIFY(!encodedData.empty());

		QVERIFY(decoder.decode(encodedData));

		QCOMPARE(decoder.getMessageType(), Protocol::UDPMessageType::Audio);
		QCOMPARE(decoder.getAudioData(), data);
	}
}

class TestMumbleProtocol : public QObject {
	Q_OBJECT
private slots:
	void extensionFieldsAreOptional() {
		for (const google::protobuf::Descriptor *message :
			 { MumbleProto::FileTransferControl::descriptor(), MumbleProto::FileData::descriptor() }) {
			for (int i = 0; i < message->field_count(); ++i) {
				const std::string fieldName(message->field(i)->full_name());
				QVERIFY2(!message->field(i)->is_required(), fieldName.c_str());
			}
		}
		MumbleProto::FileData data;
		QVERIFY(data.ParseFromString(""));
		QVERIFY(!data.has_chunk_index());
		data.set_chunk_index(0);
		MumbleProto::FileData decoded;
		QVERIFY(decoded.ParseFromString(data.SerializeAsString()));
		QVERIFY(decoded.has_chunk_index());
		QCOMPARE(decoded.chunk_index(), 0ULL);
	}

	void test_video_client_to_server() { do_test_video< mumble::Protocol::Role::Server >(); }
	void test_video_server_to_client() { do_test_video< mumble::Protocol::Role::Client >(); }

	void test_ping_client_to_server() {
		do_test_ping< mumble::Protocol::Role::Client, mumble::Protocol::Role::Server >();
	}

	void test_ping_server_to_client() { do_test_ping< Protocol::Role::Server, Protocol::Role::Client >(); }

	void test_audio_client_to_server() { do_test_audio< Protocol::Role::Client, Protocol::Role::Server >(); }

	void test_audio_server_to_client() { do_test_audio< Protocol::Role::Server, Protocol::Role::Client >(); }

	void test_preEncode_audio_context() {
		Protocol::TestAudioEncoder< Protocol::Role::Server > encoder;

		MumbleUDP::Audio msg;
		std::vector< Protocol::byte > buffer;

		for (Protocol::audio_context_t currentContext = Protocol::AudioContext::BEGIN;
			 currentContext < Protocol::AudioContext::END; currentContext++) {
			std::span< const Protocol::byte > snippet = encoder.getPreEncodedContext(currentContext);

			QVERIFY2(!snippet.empty(), "Unable to find pre-encoded snippet for audio context");

			msg.set_context(currentContext);

#if GOOGLE_PROTOBUF_VERSION >= 3002000
			// ByteSizeLong() was introduced in Protobuf v3.2 as a replacement for ByteSize()
			buffer.resize(msg.ByteSizeLong());
#else
			buffer.resize(msg.ByteSize());
#endif
			std::ignore = msg.SerializeWithCachedSizesToArray(buffer.data());

			QCOMPARE(snippet.size(), buffer.size());
			QVERIFY2(std::equal(snippet.begin(), snippet.end(), buffer.begin()), "Pre-encoded snippet is incorrect");
		}

		// Ensure that an unknown context yields an empty span
		QVERIFY(encoder.getPreEncodedContext(Protocol::AudioContext::END).empty());
	}

	void test_preEncode_volume_adjustments() {
		Protocol::TestAudioEncoder< Protocol::Role::Server > encoder;

		MumbleUDP::Audio msg;

		constexpr int MIN = -60;
		constexpr int MAX = 30;

		for (int currentAdjustment = MIN; currentAdjustment <= MAX; ++currentAdjustment) {
			msg.Clear();

			std::span< const Protocol::byte > snippet =
				encoder.getPreEncodedVolumeAdjustment(VolumeAdjustment::fromDBAdjustment(currentAdjustment));

			QVERIFY2(!snippet.empty(), "Unable to find pre-encoded snippet for volume adjustment");

			std::ignore = msg.ParseFromArray(snippet.data(), static_cast< int >(snippet.size()));

			// This will perform a fuzzy-compare
			QCOMPARE(msg.volume_adjustment(), std::pow(2.0f, static_cast< float >(currentAdjustment) / 6.0f));
		}

		// Ensure that an unknown/unexpected volume adjustment yields an empty span
		QVERIFY(encoder.getPreEncodedVolumeAdjustment(VolumeAdjustment::fromDBAdjustment(MIN - 1)).empty());
		// We only expect pre-encoded values for integer dB adjustments
		QVERIFY(encoder.getPreEncodedVolumeAdjustment(VolumeAdjustment(std::pow(2.0f, (MAX + 0.5f) / 6.0f))).empty());
	}
};

QTEST_MAIN(TestMumbleProtocol)
#include "TestMumbleProtocol.moc"
