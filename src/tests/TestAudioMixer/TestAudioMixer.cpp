// Copyright The Mumble Developers. All rights reserved.
// BSD-style license: see LICENSE at the source root.

#include "AudioInput.h"
#include "AudioOutput.h"
#include "ClientTest.h"

#include <QScopeGuard>
#include <QTemporaryDir>
#include <QTest>

#include <array>
#include <limits>
#include <vector>

#include "Global.h"

namespace {
class MixerInput : public AudioInput {
public:
	void run() override {}
	void configure(unsigned int rate, unsigned int echoChannels) {
		iMicChannels  = 1;
		iEchoChannels = echoChannels;
		iMicFreq = iEchoFreq = rate;
		initializeMixer();
	}
	using AudioInput::addEcho;
	using AudioInput::addMic;
	int frameCount() const { return iFrameCounter; }
};

class MixerOutput : public AudioOutput {
public:
	void run() override {}
	bool render(void *buffer, unsigned int frames, unsigned int channels, bool floatingPoint) {
		eSampleFormat = floatingPoint ? SampleFloat : SampleShort;
		iChannels     = channels;
		return mix(buffer, frames);
	}
};
} // namespace

class TestAudioMixer : public QObject {
	Q_OBJECT
private slots:
	void inputBatchesAndRateChanges() {
		QTemporaryDir directory;
		QVERIFY(directory.isValid());
		Global global(directory.filePath("settings.json"));
		auto *previous          = Global::g_global_struct;
		Global::g_global_struct = &global;
		const auto restore      = qScopeGuard([previous]() { Global::g_global_struct = previous; });
		global.s.bMute          = true;
		global.s.echoOption     = EchoCancelOptionID::SPEEX_MULTICHANNEL;

		MixerInput input;
		std::vector< float > mic(3 * 480, 0.25f);
		std::vector< float > echo(2 * 3 * 480, 0.5f);
		input.configure(44100, 0);
		input.addMic(mic.data(), 3 * 441 + 1);
		QCOMPARE(input.frameCount(), 3);

		// Switching to the native rate discards the partial frame and retires the resampler.
		input.configure(48000, 0);
		input.addMic(mic.data(), 479);
		QCOMPARE(input.frameCount(), 3);
		input.addMic(mic.data(), 1);
		QCOMPARE(input.frameCount(), 4);
		QCOMPARE(input.dMaxMic, 8192.0f);

		// Prime the resynchronizer. Processor initialization resets its microphone queue.
		input.configure(44100, 2);
		input.addMic(mic.data(), 2 * 441);
		input.addEcho(echo.data(), 441);
		QCOMPARE(input.frameCount(), 5);
		input.addMic(mic.data(), 3 * 441);
		input.addEcho(echo.data(), 3 * 441);
		QCOMPARE(input.frameCount(), 8);
		QVERIFY(input.dPeakSpeaker > -10.0f);
		input.configure(48000, 2);
		input.addMic(mic.data(), 2 * 480);
		input.addEcho(echo.data(), 480);
		QCOMPARE(input.frameCount(), 9);
	}

	void interleavedOutput() {
		QTemporaryDir directory;
		QVERIFY(directory.isValid());
		Global global(directory.filePath("settings.json"));
		auto *previous          = Global::g_global_struct;
		Global::g_global_struct = &global;
		const auto restore      = qScopeGuard([previous]() { Global::g_global_struct = previous; });
		MixerOutput output;
		connect(&output, &AudioOutput::audioOutputAboutToPlay, this,
				[](float *samples, unsigned int frames, unsigned int channels, unsigned int, bool *modified) {
					QCOMPARE(frames, 3u);
					QCOMPARE(channels, 2u);
					for (unsigned int i = 0; i < 6; ++i) {
						QCOMPARE(samples[i], 0.0f);
						samples[i] = i % 2 ? -2.0f : 0.5f;
					}
					*modified = true;
				});
		std::array< float, 7 > floats;
		floats.fill(2.0f);
		QVERIFY(output.render(floats.data(), 3, 2, true));
		QCOMPARE(floats[4], 0.5f);
		QCOMPARE(floats[5], -1.0f);
		QCOMPARE(floats[6], 2.0f);
		std::array< short, 7 > shorts{};
		QVERIFY(output.render(shorts.data(), 3, 2, false));
		QCOMPARE(shorts[4], 16384);
		QCOMPARE(shorts[5], -32768);
		QCOMPARE(shorts[6], 0);

		constexpr auto maximum = std::numeric_limits< unsigned int >::max();
		QVERIFY(!output.render(shorts.data(), maximum, maximum, false));
	}
};

MUMBLE_CLIENT_TEST_MAIN(TestAudioMixer)
#include "TestAudioMixer.moc"
