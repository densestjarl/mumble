// Copyright The Mumble Developers. All rights reserved.
// Use of this source code is governed by a BSD-style license
// that can be found in the LICENSE file at the root of the
// Mumble source tree or at <https://www.mumble.info/LICENSE>.

#include "VideoQualityProfile.h"

#include <QObject>
#include <QSize>
#include <QTest>

class TestVideoQualityProfile : public QObject {
	Q_OBJECT

private slots:
	void derivesEncoderAndWireRatesFromTheSameBudget() const {
		using namespace mumble::VideoQuality;
		QCOMPARE(encoderBitRate(screenShareProfile()), 2'000'000);
		QCOMPARE(encoderBitRate(webcamProfile()), 1'500'000);
		QVERIFY(wireBitRate(screenShareProfile()) < 2'500'000);
		QVERIFY(wireBitRate(screenShareProfile()) > wireBitRate(webcamProfile()));
		auto raised    = screenShareProfile();
		raised.bitRate = 10'000'000;
		QVERIFY(encoderBitRate(raised) < raised.bitRate);
		QVERIFY(wireBitRate(raised) <= 2'400'000);
		QVERIFY(wireBitRate(raised) > static_cast< std::uint64_t >(encoderBitRate(raised)));
		auto lowered = webcamProfile();
		lowered.bitRate /= 2;
		QVERIFY(wireBitRate(lowered) < wireBitRate(webcamProfile()));
	}

	void definesSourceAppropriateDefaults() const {
		const mumble::VideoQuality::Profile &screen = mumble::VideoQuality::screenShareProfile();
		QCOMPARE(screen.maximumFrameSize, QSize(1920, 1080));
		QCOMPARE(screen.framesPerSecond, 15);
		QCOMPARE(screen.bitRate, 2'000'000);
		QCOMPARE(screen.keyFrameInterval, 5);

		const mumble::VideoQuality::Profile &webcam = mumble::VideoQuality::webcamProfile();
		QCOMPARE(webcam.maximumFrameSize, QSize(1280, 720));
		QCOMPARE(webcam.framesPerSecond, 30);
		QCOMPARE(webcam.bitRate, 1'500'000);
		QCOMPARE(webcam.keyFrameInterval, 10);
	}

	void preservesSupportedEvenSizes() const {
		const QSize source(1280, 720);
		QCOMPARE(mumble::VideoQuality::constrainedFrameSize(source, mumble::VideoQuality::screenShareProfile()),
				 source);
	}

	void roundsOddDimensionsDown() const {
		QCOMPARE(
			mumble::VideoQuality::constrainedFrameSize(QSize(1279, 719), mumble::VideoQuality::screenShareProfile()),
			QSize(1278, 718));
	}

	void constrainsScreenContentTo1080p() const {
		const mumble::VideoQuality::Profile &profile = mumble::VideoQuality::screenShareProfile();
		QCOMPARE(mumble::VideoQuality::constrainedFrameSize(QSize(3840, 2160), profile), QSize(1920, 1080));
		QCOMPARE(mumble::VideoQuality::constrainedFrameSize(QSize(3440, 1440), profile), QSize(1920, 802));
		QCOMPARE(mumble::VideoQuality::constrainedFrameSize(QSize(2160, 3840), profile), QSize(606, 1080));
	}

	void constrainsWebcamContentTo720p() const {
		const mumble::VideoQuality::Profile &profile = mumble::VideoQuality::webcamProfile();
		QCOMPARE(mumble::VideoQuality::constrainedFrameSize(QSize(1920, 1080), profile), QSize(1280, 720));
	}

	void rejectsInvalidAndTinyFrames() const {
		const mumble::VideoQuality::Profile &profile = mumble::VideoQuality::screenShareProfile();
		QVERIFY(!mumble::VideoQuality::constrainedFrameSize(QSize(), profile).isValid());
		QVERIFY(!mumble::VideoQuality::constrainedFrameSize(QSize(1, 2), profile).isValid());
	}
};

QTEST_APPLESS_MAIN(TestVideoQualityProfile)
#include "TestVideoQualityProfile.moc"
