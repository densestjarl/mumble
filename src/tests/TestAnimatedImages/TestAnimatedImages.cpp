// Copyright The Mumble Developers. All rights reserved.
// Use of this source code is governed by a BSD-style license
// that can be found in the LICENSE file at the root of the
// Mumble source tree or at <https://www.mumble.info/LICENSE>.

#include "ClientTest.h"
#include "CustomElements.h"
#include "Log.h"

#include <memory>

#include <QtCore/QMimeData>
#include <QtCore/QTemporaryDir>
#include <QtGui/QMovie>
#include <QtGui/QTextBlock>
#include <QtGui/QTextCursor>
#include <QtGui/QTextFragment>
#include <QtGui/QTextImageFormat>
#include <QtTest/QtTest>

// Global.h defines the global macro g and therefore has to be the final include.
#include "Global.h"

namespace {
const QByteArray ANIMATED_GIF = QByteArray::fromBase64(
	"R0lGODlhAgACAPAAAP8AAAAAACH/C05FVFNDQVBFMi4wAwEAAAAh+QQAAAAAACwAAAAAAgACAAACAoRRACH5BAAAAAAALAAA"
	"AAACAAIAgAAA/wAAAAIChFEAOw==");

class TestChatbarTextEdit : public ChatbarTextEdit {
public:
	using ChatbarTextEdit::canInsertFromMimeData;
	using ChatbarTextEdit::insertFromMimeData;
};

QString animatedImageHtml() {
	return Log::imageToImg(QByteArray("gif"), ANIMATED_GIF);
}

QUrl animatedImageUrl() {
	const QString html = animatedImageHtml();
	return QUrl(html.mid(10, html.size() - 14));
}

QTextImageFormat firstImageFormat(const QTextDocument &document) {
	for (QTextBlock block = document.begin(); block.isValid(); block = block.next()) {
		for (auto it = block.begin(); !it.atEnd(); ++it) {
			const QTextFragment fragment = it.fragment();
			if (fragment.isValid() && fragment.charFormat().isImageFormat()) {
				return fragment.charFormat().toImageFormat();
			}
		}
	}

	return QTextImageFormat();
}

void loadAnimatedResource(LogDocument &document, const QUrl &url) {
	QVERIFY(document.resource(QTextDocument::ImageResource, url).canConvert< QImage >());
	QCOMPARE(document.findChildren< QMovie * >().size(), 1);
}
} // namespace

class TestAnimatedImages : public QObject {
	Q_OBJECT

private slots:
	void initTestCase();
	void cleanupTestCase();
	void dataUrlCompatibility_data();
	void dataUrlCompatibility();
	void mediaEmbeddingBenchmark_data();
	void mediaEmbeddingBenchmark();
	void acceptsRawGifMimeData();
	void pastesRawGifMimeDataWithStaticFallback();
	void rawGifHasStaticFallback();
	void releasesAnimationOnClear();
	void retainsAnimationUntilLastReferenceIsRemoved();
	void releasesAnimationOnMaximumBlockEviction();
	void scalesStaticImageWithChatWindow();
	void scalesAnimatedGifWithoutStoppingAnimation();

private:
	std::unique_ptr< QTemporaryDir > m_configDir;
	std::unique_ptr< Global > m_global;
};

void TestAnimatedImages::initTestCase() {
	m_configDir             = std::make_unique< QTemporaryDir >();
	m_global                = std::make_unique< Global >(m_configDir->path());
	Global::g_global_struct = m_global.get();
}

void TestAnimatedImages::cleanupTestCase() {
	m_global.reset();
	Global::g_global_struct = nullptr;
	m_configDir.reset();
}

// Keep the historical wire representation: escaped base64, wrapped at 72 input
// characters, no trailing newline, and a strict final-HTML size budget.
void TestAnimatedImages::dataUrlCompatibility_data() {
	QTest::addColumn< QByteArray >("payload");
	for (int size : { 0, 1, 2, 3, 52, 53, 54, 55, 107, 108, 109, 256, 4096 }) {
		QByteArray payload(size, Qt::Uninitialized);
		for (int i = 0; i < size; ++i) {
			payload[i] = static_cast< char >(i % 256);
		}
		QTest::newRow(qPrintable(QString::number(size))) << payload;
	}
	QTest::newRow("escapes") << QByteArray::fromHex("fbfffffbff");
}

void TestAnimatedImages::dataUrlCompatibility() {
	QFETCH(QByteArray, payload);
	const QByteArray base64 = payload.toBase64();
	QByteArray escaped;
	for (qsizetype offset = 0; offset < base64.size(); offset += 72) {
		if (offset != 0) {
			escaped += '\n';
		}
		escaped += QUrl::toPercentEncoding(QString::fromLatin1(base64.mid(offset, 72)));
	}
	const QString expected =
		QStringLiteral("<img src=\"data:image/gif;base64,%1\" />").arg(QString::fromLatin1(escaped));
	QCOMPARE(Log::imageToImg(QByteArray("gif"), payload), expected);
	QByteArray format;
	QCOMPARE(Log::imageDataFromDataUrl(QUrl(expected.mid(10, expected.size() - 14)), format), payload);
	QCOMPARE(format, QByteArray("gif"));

	payload.prepend(QByteArray::fromHex("1a45dfa3"));
	const QString video = Log::videoToImg(payload, 0);
	QVERIFY(!video.isEmpty());
	QVERIFY(Log::videoToImg(payload, static_cast< int >(video.size())).isEmpty());
	QCOMPARE(Log::videoToImg(payload, static_cast< int >(video.size()) + 1), video);
}

void TestAnimatedImages::mediaEmbeddingBenchmark_data() {
	QTest::addColumn< int >("size");
	QTest::newRow("32B") << 32;
	QTest::newRow("64KiB") << 64 * 1024;
	QTest::newRow("1MiB") << 1024 * 1024;
}

void TestAnimatedImages::mediaEmbeddingBenchmark() {
	if (!qEnvironmentVariableIsSet("MUMBLE_BENCHMARK_MEDIA")) {
		QSKIP("Set MUMBLE_BENCHMARK_MEDIA=1 to measure chat media embedding");
	}
	QFETCH(int, size);
	QByteArray payload(size, Qt::Uninitialized);
	for (int i = 0; i < size; ++i) {
		payload[i] = static_cast< char >(i % 256);
	}
	payload.replace(0, 4, QByteArray::fromHex("1a45dfa3"));
	QString html;
	QBENCHMARK {
		html = Log::videoToImg(payload, 0);
	}
	QVERIFY(!html.isEmpty());
}

void TestAnimatedImages::acceptsRawGifMimeData() {
	QMimeData mimeData;
	mimeData.setData(QLatin1String("image/gif"), ANIMATED_GIF);

	QVERIFY(!mimeData.hasImage());
	TestChatbarTextEdit chatbar;
	QVERIFY(chatbar.canInsertFromMimeData(&mimeData));
	QSignalSpy pastedImageSpy(&chatbar, &ChatbarTextEdit::pastedImage);
	chatbar.insertFromMimeData(&mimeData);
	QCOMPARE(pastedImageSpy.size(), 1);
	QVERIFY(pastedImageSpy.first().first().toString().contains(QLatin1String("data:image/gif;")));
}

void TestAnimatedImages::pastesRawGifMimeDataWithStaticFallback() {
	QByteArray oversizedGif = ANIMATED_GIF;
	oversizedGif.append(10000, 'x');
	QMimeData mimeData;
	mimeData.setData(QLatin1String("image/gif"), oversizedGif);

	const unsigned int previousImageLength = Global::get().uiImageLength;
	Global::get().uiImageLength            = 5000;
	TestChatbarTextEdit chatbar;
	QSignalSpy pastedImageSpy(&chatbar, &ChatbarTextEdit::pastedImage);
	chatbar.insertFromMimeData(&mimeData);
	QCOMPARE(pastedImageSpy.size(), 1);
	QVERIFY(pastedImageSpy.first().first().toString().contains(QLatin1String("data:image/jpeg;"), Qt::CaseInsensitive));
	Global::get().uiImageLength = previousImageLength;
}

void TestAnimatedImages::rawGifHasStaticFallback() {
	QByteArray oversizedGif = ANIMATED_GIF;
	oversizedGif.append(10000, 'x');
	const QImage firstFrame = QImage::fromData(oversizedGif, "GIF");
	QVERIFY(!firstFrame.isNull());

	const QString html = Log::imageToImg(oversizedGif, firstFrame, 5000);
	QVERIFY(!html.isEmpty());
	QVERIFY(html.startsWith(QLatin1String("<img src=\"data:image/jpeg;"), Qt::CaseInsensitive));
}

void TestAnimatedImages::releasesAnimationOnClear() {
	LogDocument document(nullptr, true);
	const QUrl url = animatedImageUrl();
	document.setHtml(animatedImageHtml());
	loadAnimatedResource(document, url);

	document.clear();
	QCoreApplication::sendPostedEvents(nullptr, QEvent::DeferredDelete);
	QCOMPARE(document.findChildren< QMovie * >().size(), 0);
}

void TestAnimatedImages::retainsAnimationUntilLastReferenceIsRemoved() {
	LogDocument document(nullptr, true);
	const QUrl url      = animatedImageUrl();
	const QString image = animatedImageHtml();
	document.setHtml(image + image);
	loadAnimatedResource(document, url);

	document.setHtml(image);
	QCoreApplication::sendPostedEvents(nullptr, QEvent::DeferredDelete);
	QCOMPARE(document.findChildren< QMovie * >().size(), 1);

	document.clear();
	QCoreApplication::sendPostedEvents(nullptr, QEvent::DeferredDelete);
	QCOMPARE(document.findChildren< QMovie * >().size(), 0);
}

void TestAnimatedImages::releasesAnimationOnMaximumBlockEviction() {
	LogDocument document(nullptr, true);
	document.setMaximumBlockCount(1);
	const QUrl url = animatedImageUrl();
	document.setHtml(animatedImageHtml());
	loadAnimatedResource(document, url);

	QTextCursor cursor(&document);
	cursor.movePosition(QTextCursor::End);
	cursor.insertBlock();
	cursor.insertText(QLatin1String("evict image block"));
	QCoreApplication::sendPostedEvents(nullptr, QEvent::DeferredDelete);
	QCOMPARE(document.findChildren< QMovie * >().size(), 0);
}

void TestAnimatedImages::scalesStaticImageWithChatWindow() {
	QImage image(600, 300, QImage::Format_RGB32);
	image.fill(Qt::blue);

	LogTextBrowser browser;
	browser.resize(240, 160);
	browser.setHtml(Log::imageToImg(image));
	browser.resizeImagesToFit();

	QTextImageFormat format = firstImageFormat(*browser.document());
	QVERIFY(format.isValid());
	QVERIFY(format.width() <= browser.viewport()->width());
	QVERIFY(format.height() <= browser.viewport()->height());
	QCOMPARE(format.width() / format.height(), 2.0);
	const QImage storedImage =
		browser.document()->resource(QTextDocument::ImageResource, QUrl(format.name())).value< QImage >();
	QCOMPARE(storedImage.size(), image.size());

	browser.resize(800, 500);
	browser.resizeImagesToFit();
	format = firstImageFormat(*browser.document());
	QCOMPARE(format.width(), 600.0);
	QCOMPARE(format.height(), 300.0);
}

void TestAnimatedImages::scalesAnimatedGifWithoutStoppingAnimation() {
	QString html = animatedImageHtml();
	html.replace(QLatin1String(" />"), QLatin1String(" width=\"600\" height=\"300\" />"));

	LogTextBrowser browser;
	browser.resize(240, 160);
	auto document = new LogDocument(&browser, true);
	browser.setDocument(document);
	browser.setHtml(html);
	browser.resizeImagesToFit();

	const QTextImageFormat format = firstImageFormat(*document);
	QVERIFY(format.isValid());
	QVERIFY(format.width() <= browser.viewport()->width());
	QVERIFY(format.height() <= browser.viewport()->height());
	QCOMPARE(format.width() / format.height(), 2.0);
	QCOMPARE(document->findChildren< QMovie * >().size(), 1);
}

MUMBLE_CLIENT_TEST_MAIN(TestAnimatedImages)
#include "TestAnimatedImages.moc"
