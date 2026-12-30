// Copyright The Mumble Developers. All rights reserved.
// Use of this source code is governed by a BSD-style license
// that can be found in the LICENSE file at the root of the Mumble source
// tree or at <https://www.mumble.info/LICENSE>.

#include "SelfSharePreview.h"
#include "VideoViewUi.h"

#include <QtGui/QPainter>
#include <QtWidgets/QHBoxLayout>
#include <QtWidgets/QLabel>
#include <QtWidgets/QVBoxLayout>

#include <utility>

/// Paints preview frames directly into the available area without allocating a full-resolution
/// QPixmap and round-tripping through QPixmap::scaled() on every incoming frame.
class SelfSharePreview::PreviewFrameWidget : public QWidget {
public:
	explicit PreviewFrameWidget(QWidget *parent = nullptr) : QWidget(parent) {
		setMinimumSize(240, 135);
		setSizePolicy(QSizePolicy::Expanding, QSizePolicy::Expanding);
	}

	void setFrame(QImage frame, bool repaintIfVisible) {
		m_frame = std::move(frame);
		if (repaintIfVisible)
			update();
	}

	void clearFrame() {
		m_frame = QImage();
		update();
	}

protected:
	void paintEvent(QPaintEvent *) override {
		QPainter painter(this);
		painter.fillRect(rect(), palette().color(QPalette::Base));

		if (m_frame.isNull()) {
			painter.setPen(palette().color(QPalette::Text));
			painter.drawText(rect().adjusted(16, 16, -16, -16), Qt::AlignCenter | Qt::TextWordWrap,
							 SelfSharePreview::tr("Starting your video…"));
			return;
		}

		QSize frameSize = m_frame.size();
		frameSize.scale(size(), Qt::KeepAspectRatio);
		const QRect target(QPoint((width() - frameSize.width()) / 2, (height() - frameSize.height()) / 2), frameSize);

		painter.setRenderHint(QPainter::SmoothPixmapTransform);
		painter.drawImage(target, m_frame);
	}

private:
	QImage m_frame;
};

SelfSharePreview::SelfSharePreview(QWidget *parent) : QDialog(parent, Qt::Window | Qt::WindowStaysOnTopHint) {
	setAttribute(Qt::WA_DeleteOnClose, false);
	VideoViewUi::style(this);

	m_preview = new PreviewFrameWidget(this);

	QVBoxLayout *layout = new QVBoxLayout(this);
	layout->setContentsMargins(8, 8, 8, 8);
	layout->setSpacing(8);
	layout->addWidget(m_preview, 1);
	auto *controls = new QHBoxLayout;
	m_status       = new QLabel(this);
	m_status->setObjectName(QStringLiteral("sharingStatus"));
	controls->addWidget(m_status, 1);
	auto *stop = new QPushButton(tr("Stop sharing"), this);
	stop->setObjectName(QStringLiteral("stopSharing"));
	connect(stop, &QPushButton::clicked, this, &SelfSharePreview::stopSharingRequested);
	controls->addWidget(stop);
	layout->addLayout(controls);
	auto *hint = new QLabel(tr("Closing this preview keeps sharing on."), this);
	hint->setObjectName(QStringLiteral("videoHint"));
	hint->setWordWrap(true);
	layout->addWidget(hint);

	resize(480, 320);
}

void SelfSharePreview::startSharing(bool isWebcam) {
	setWindowTitle(isWebcam ? tr("Your camera") : tr("Your screen"));
	m_status->setText(isWebcam ? tr("● Camera is on") : tr("● You are sharing"));
	// Drop any frame from a previous share so reopening never flashes stale content.
	m_preview->clearFrame();
	show();
	raise();
}

void SelfSharePreview::showAndRefresh() {
	show();
	raise();
	activateWindow();
	m_preview->update();
}

void SelfSharePreview::updateFrame(QImage frame) {
	if (frame.isNull())
		return;

	// Always store the latest frame so the preview shows it when re-opened via the menu.
	m_preview->setFrame(std::move(frame), isVisible());
}
