// Copyright The Mumble Developers. All rights reserved.
// Use of this source code is governed by a BSD-style license
// that can be found in the LICENSE file at the root of the
// Mumble source tree or at <https://www.mumble.info/LICENSE>.

#include "ClientTest.h"
#include "MumbleProtocol.h"
#include "ScreenCapture.h"
#include "ScreenShareReceiver.h"
#include "Version.h"
#include "VideoFramePacketizer.h"

#include <QPainter>
#include <QtTest/QtTest>

class TestScreenCapture : public QObject {
  Q_OBJECT
private slots:
  void imageFormats_data() {
    QTest::addColumn<int>("format");
    QTest::addColumn<QSize>("size");
    for (QImage::Format format :
         {QImage::Format_RGB32, QImage::Format_ARGB32, QImage::Format_RGB888,
          QImage::Format_RGBA8888, QImage::Format_ARGB32_Premultiplied,
          QImage::Format_RGBA8888_Premultiplied}) {
      for (QSize size : {QSize(320, 180), QSize(318, 178)}) {
        QTest::newRow(qPrintable(QStringLiteral("%1-%2x%3")
                                     .arg(format)
                                     .arg(size.width())
                                     .arg(size.height())))
            << static_cast<int>(format) << size;
      }
    }
  }

  void imageFormats() {
    if (!avcodec_find_encoder_by_name("libx264")) {
      QSKIP("The runtime FFmpeg has no libx264 encoder");
    }
    QFETCH(int, format);
    QFETCH(QSize, size);
    QImage original(size, QImage::Format_RGBA8888);
    original.fill(QColor(180, 60, 140, 128));
    {
      QPainter painter(&original);
      painter.fillRect(size.width() / 2, 0, size.width() / 2, size.height(),
                       QColor(40, 170, 220));
    }
    const QImage image =
        original.convertToFormat(static_cast<QImage::Format>(format));
    const QImage before = image.copy();
    const QImage normalized = image.convertToFormat(QImage::Format_RGBA8888);

    ScreenCapture capture;
    ScreenShareReceiver receiver;
    QSignalSpy decoded(&receiver, &ScreenShareReceiver::frameDecoded);
    connect(&capture, &ScreenCapture::frameEncoded, &receiver,
            [&](const QByteArray &data, quint64 number, quint32 width,
                quint32 height, bool key) {
              const std::vector<std::vector<unsigned char>> packets =
                  Mumble::Video::packetizeFrame(42, data, number, width, height,
                                                key);
              for (const std::vector<unsigned char> &packet : packets) {
                Mumble::Protocol::UDPDecoder<Mumble::Protocol::Role::Client>
                    decoder(Version::fromComponents(1, 5, 0));
                QVERIFY(decoder.decode(packet));
                receiver.handleVideoPacket(decoder.getVideoData());
              }
            });
    capture.startCapture();
    capture.m_captureTimer->stop(); // Feed synthetic frames without grabbing
                                    // the offscreen desktop.
    // Switch from RGBA to the source format and back at fixed dimensions. This
    // also checks that the cached scaler updates its input format.
    for (const QImage &input : {normalized, image, normalized}) {
      const qsizetype previous = decoded.size();
      capture.encodeImage(input);
      QCOMPARE(decoded.size(), previous + 1);
      const QImage output = qvariant_cast<QImage>(decoded.last().at(1));
      QCOMPARE(output.size(), size);
      for (int x : {size.width() / 4, size.width() * 3 / 4}) {
        const QColor expected = normalized.pixelColor(x, size.height() / 2);
        const QColor actual = output.pixelColor(x, size.height() / 2);
        QVERIFY(qAbs(actual.red() - expected.red()) <= 8);
        QVERIFY(qAbs(actual.green() - expected.green()) <= 8);
        QVERIFY(qAbs(actual.blue() - expected.blue()) <= 8);
      }
    }
    QCOMPARE(image, before);
  }
};

MUMBLE_CLIENT_TEST_MAIN(TestScreenCapture)
#include "TestScreenCapture.moc"
