// Copyright The Mumble Developers. All rights reserved.
// Use of this source code is governed by a BSD-style license
// that can be found in the LICENSE file at the root of the
// Mumble source tree or at <https://www.mumble.info/LICENSE>.

#include "ChatWindow.h"
#include "ClientTest.h"
#include "CustomElements.h"
#include "Database.h"
#include "LCD.h"
#include "Log.h"
#include "MainWindow.h"
#include "PluginManager.h"
#include "Global.h"
#include "GlobalShortcut.h"
#ifdef USE_OVERLAY
#	include "Overlay.h"
#	include "OverlayClient.h"
#endif

#include <QtCore/QFile>
#include <QtCore/QTemporaryDir>
#include <QtNetwork/QLocalSocket>
#include <QtTest/QtTest>
#include <QtWidgets/QApplication>
#include <QtWidgets/QGraphicsProxyWidget>
#include <QtWidgets/QGraphicsScene>
#include <QtWidgets/QHBoxLayout>
#include <QtWidgets/QMainWindow>
#include <QtWidgets/QTextEdit>
#include <QtWidgets/QToolButton>
#include <QtWidgets/QVBoxLayout>

#include <memory>

namespace {

// Inert shortcut engine so MainWindow can register its actions offscreen
// without installing native desktop hooks. The final GlobalShortcut deletes it.
class FixtureShortcuts : public GlobalShortcutEngine {
public:
	ButtonInfo buttonInfo(const QVariant &) override { return {}; }
};

struct MainWindowFixture {
	QTemporaryDir directory;
	std::unique_ptr< Global > global;
	std::unique_ptr< Database > database;
	std::unique_ptr< PluginManager > plugins;
	std::unique_ptr< LCD > lcd;
#ifdef USE_OVERLAY
	std::unique_ptr< Overlay > overlay;
#endif
	std::unique_ptr< MainWindow > window;
	std::unique_ptr< Log > log;

	bool init() {
		if (!directory.isValid()) {
			return false;
		}
		const QString settingsPath   = directory.filePath(QStringLiteral("settings.json"));
		global                       = std::make_unique< Global >(settingsPath);
		Global::g_global_struct      = global.get();
		global->s.settingsLocation   = settingsPath;
		global->s.qsDatabaseLocation = directory.filePath(QStringLiteral("client.sqlite"));
		QFile databaseFile(global->s.qsDatabaseLocation);
		if (!databaseFile.open(QIODevice::WriteOnly)) {
			return false;
		}
		databaseFile.close();
		global->s.bShortcutEnable = false;
		global->s.bTTS            = false;
		for (auto it = global->s.qmMessages.begin(); it != global->s.qmMessages.end(); ++it) {
			it.value() = Settings::LogConsole;
		}

		database              = std::make_unique< Database >(QStringLiteral("chat-window-fixture"));
		global->db            = database.get();
		plugins               = std::make_unique< PluginManager >();
		global->pluginManager = plugins.get();
		lcd                   = std::make_unique< LCD >();
		global->lcd           = lcd.get();
#ifdef USE_OVERLAY
		overlay   = std::make_unique< Overlay >();
		global->o = overlay.get();
#endif
		GlobalShortcutEngine::engine = new FixtureShortcuts();
		window                       = std::make_unique< MainWindow >(nullptr);
		global->mw                   = window.get();
		log                          = std::make_unique< Log >();
		global->l                    = log.get();
		window->resize(800, 600);
		window->show();
		QApplication::processEvents();
		return true;
	}

	~MainWindowFixture() {
		window.reset();
		QApplication::sendPostedEvents(nullptr, QEvent::DeferredDelete);
		if (global) {
			global->mw = nullptr;
		}
		lcd.reset();
		if (global) {
			global->lcd = nullptr;
		}
#ifdef USE_OVERLAY
		overlay.reset();
		if (global) {
			global->o = nullptr;
		}
#endif
		log.reset();
		if (global) {
			global->l = nullptr;
		}
		plugins.reset();
		if (global) {
			global->pluginManager = nullptr;
		}
		database.reset();
		if (global) {
			global->db = nullptr;
		}
		Global::g_global_struct = nullptr;
	}
};

} // namespace

class TestChatWindow : public QObject {
	Q_OBJECT

private:
	std::unique_ptr< MainWindowFixture > m_fixture;

	MainWindowFixture *ensureFixture() {
		if (!m_fixture) {
			auto fixture = std::make_unique< MainWindowFixture >();
			if (!fixture->init()) {
				return nullptr;
			}
			m_fixture = std::move(fixture);
		}
		MainWindow &mw = *m_fixture->window;
		if (mw.chatWindow()) {
			mw.qaConfigPopOutChat->setChecked(false);
			mw.on_qaConfigPopOutChat_triggered(false);
			QApplication::processEvents();
		}
		if (m_fixture->global->s.bMinimalView) {
			mw.qaConfigMinimal->setChecked(false);
			mw.on_qaConfigMinimal_triggered();
			QApplication::processEvents();
		}
		mw.show();
		mw.qdwLog->show();
		mw.qdwChat->show();
		mw.qteChat->clear();
		QApplication::processEvents();
		return m_fixture.get();
	}

private slots:
	void cleanupTestCase() { m_fixture.reset(); }
	void escapePreservesChat() {
		ChatWindow window;
		QTextEdit input;
		window.layout()->addWidget(&input);
		QSignalSpy finished(&window, &QDialog::finished);
		window.show();
		input.setFocus();
		QTest::keyClicks(&input, "unsent draft");

		// Exercise the propagation from the input, as well as the window itself.
		QTest::keyClick(&input, Qt::Key_Escape);
		QTest::keyClick(&window, Qt::Key_Escape);
		QVERIFY(window.isVisible());
		QCOMPARE(finished.count(), 0);
		QCOMPARE(input.toPlainText(), QStringLiteral("unsent draft"));

		QTest::keyClicks(&input, " continued");
		QCOMPARE(input.toPlainText(), QStringLiteral("unsent draft continued"));
	}

	void explicitCloseNotifiesRestore() {
		ChatWindow window;
		QSignalSpy finished(&window, &QDialog::finished);
		window.show();
		const bool closed = window.close();
		QVERIFY(closed);
		QVERIFY(!window.isVisible());
		QCOMPARE(finished.count(), 1);
		QCOMPARE(finished.at(0).at(0).toInt(), static_cast< int >(QDialog::Rejected));
	}

	void popOutRestoresDockContents() {
		// Mirror MainWindow.ui: the chat dock holds a container with the input and send-file button.
		QMainWindow main;
		auto *logDock   = new QDockWidget(QStringLiteral("Log"), &main);
		auto *chatDock  = new QDockWidget(QStringLiteral("Chatbar"), &main);
		auto *log       = new QTextEdit;
		auto *chatBar   = new QWidget;
		auto *barLayout = new QHBoxLayout(chatBar);
		auto *input     = new QTextEdit;
		auto *sendFile  = new QToolButton;
		barLayout->addWidget(input);
		barLayout->addWidget(sendFile);
		logDock->setWidget(log);
		chatDock->setWidget(chatBar);
		main.addDockWidget(Qt::LeftDockWidgetArea, logDock);
		main.addDockWidget(Qt::BottomDockWidgetArea, chatDock);
		main.show();
		log->setPlainText(QStringLiteral("history"));
		input->setPlainText(QStringLiteral("unsent draft"));

		for (int cycle = 0; cycle < 3; ++cycle) {
			auto *window = new ChatWindow(&main);
			window->takeDockContents(logDock, chatDock);
			window->show();
			QCOMPARE(log->window(), window);
			QCOMPARE(input->window(), window);
			QCOMPARE(sendFile->window(), window);
			QVERIFY(sendFile->isVisible());

			window->restoreDockContents();
			delete window;
			QCOMPARE(logDock->widget(), log);
			QCOMPARE(chatDock->widget(), chatBar);
			QCOMPARE(sendFile->parentWidget(), chatBar);
			QVERIFY(input->isVisible());
			QVERIFY(sendFile->isVisible());
			QCOMPARE(log->toPlainText(), QStringLiteral("history"));
			QCOMPARE(input->toPlainText(), QStringLiteral("unsent draft"));
		}
	}

	void mainWindowStatePersistenceAcrossMinimalViewAndClose() {
		MainWindowFixture *fixture = ensureFixture();
		QVERIFY(fixture != nullptr);
		MainWindow &mw = *fixture->window;

		mw.qdwLog->show();
		mw.qdwChat->show();
		QVERIFY(!mw.qdwLog->isHidden());
		QVERIFY(!mw.qdwChat->isHidden());

		// Pop out chat and toggle minimal view on and off; docks must remain hidden while detached,
		// while the saved normal-view state preserves their pre-pop-out visibility.
		mw.qaConfigPopOutChat->trigger();
		QApplication::processEvents();
		QVERIFY(mw.chatWindow() != nullptr);
		QVERIFY(mw.chatWindow()->isVisible());
		QVERIFY(mw.qdwLog->isHidden());
		QVERIFY(mw.qdwChat->isHidden());

		mw.qaConfigMinimal->trigger();
		QApplication::processEvents();
		QVERIFY(fixture->global->s.bMinimalView);
		QVERIFY(!fixture->global->s.qbaMainWindowState.isEmpty());
		QVERIFY(mw.qdwLog->isHidden());
		QVERIFY(mw.qdwChat->isHidden());
		QVERIFY(mw.chatWindow() != nullptr);

		mw.qaConfigMinimal->trigger();
		QApplication::processEvents();
		QVERIFY(!fixture->global->s.bMinimalView);
		QVERIFY(!fixture->global->s.qbaMinimalViewState.isEmpty());
		QVERIFY(mw.qdwLog->isHidden());
		QVERIFY(mw.qdwChat->isHidden());
		QVERIFY(mw.chatWindow() != nullptr);

		// Saving normal state while popped out must record the docks as visible for the next launch.
		mw.storeState(false);
		QVERIFY(mw.qdwLog->isHidden());
		QVERIFY(mw.qdwChat->isHidden());

		mw.chatWindow()->close();
		QApplication::processEvents();
		QVERIFY(mw.chatWindow() == nullptr);
		QVERIFY(!mw.qaConfigPopOutChat->isChecked());
		QVERIFY(!mw.qdwLog->isHidden());
		QVERIFY(!mw.qdwChat->isHidden());

		// Hide both docks, then reload the saved normal-view state to verify both return visible.
		mw.qdwLog->hide();
		mw.qdwChat->hide();
		mw.loadState(false);
		QVERIFY(!mw.qdwLog->isHidden());
		QVERIFY(!mw.qdwChat->isHidden());

		// Repeat with the chat dock hidden beforehand: state persistence must preserve it hidden.
		mw.qdwChat->hide();
		mw.qaConfigPopOutChat->trigger();
		QApplication::processEvents();
		mw.storeState(false);
		mw.chatWindow()->close();
		QApplication::processEvents();
		QVERIFY(!mw.qdwLog->isHidden());
		QVERIFY(mw.qdwChat->isHidden());

		mw.qdwLog->hide();
		mw.qdwChat->show();
		mw.loadState(false);
		QVERIFY(!mw.qdwLog->isHidden());
		QVERIFY(mw.qdwChat->isHidden());
	}

	void popOutKeyboardNavigationStaysInOwningWindow() {
		MainWindowFixture *fixture = ensureFixture();
		QVERIFY(fixture != nullptr);
		MainWindow &mw = *fixture->window;

		mw.qaConfigPopOutChat->trigger();
		QApplication::processEvents();
		ChatWindow *chatWin = mw.chatWindow();
		QVERIFY(chatWin != nullptr);

		mw.qteChat->setEnabled(true);
		mw.qteChat->setPlainText(QStringLiteral("plain text"));
		chatWin->activateWindow();
		mw.qteChat->setFocus();
		QApplication::processEvents();
		QCOMPARE(chatWin->focusWidget(), mw.qteChat);

		// Tab without a leading "@" must navigate inside the pop-out window instead of
		// asserting in MainWindow::focusNextMainWidget() or stealing focus back to MainWindow.
		QTest::keyClick(mw.qteChat, Qt::Key_Tab);
		QApplication::processEvents();
		QVERIFY(chatWin->focusWidget() != nullptr);
		QVERIFY(chatWin->focusWidget() != mw.qteChat);
		QCOMPARE(chatWin->focusWidget()->window(), chatWin);

		// Shift+Tab must also cycle focus inside the pop-out window.
		mw.qteChat->setFocus();
		QApplication::processEvents();
		QTest::keyClick(mw.qteChat, Qt::Key_Backtab);
		QApplication::processEvents();
		QVERIFY(chatWin->focusWidget() != nullptr);
		QVERIFY(chatWin->focusWidget() != mw.qteChat);
		QCOMPARE(chatWin->focusWidget()->window(), chatWin);

		// F6 in MainWindow must only cycle main-window widgets without asserting or moving focus out.
		mw.activateWindow();
		mw.qtvUsers->setFocus();
		QApplication::processEvents();
		QTest::keyClick(&mw, Qt::Key_F6);
		QApplication::processEvents();
		QCOMPARE(mw.focusWidget(), mw.qtvUsers);
	}

	void popOutTrayHideShowAndActivation() {
		MainWindowFixture *fixture = ensureFixture();
		QVERIFY(fixture != nullptr);
		MainWindow &mw = *fixture->window;

		mw.qaConfigPopOutChat->trigger();
		QApplication::processEvents();
		ChatWindow *chatWin = mw.chatWindow();
		QVERIFY(chatWin != nullptr);
		QVERIFY(chatWin->isVisible());
		// Chat input remains visible inside the pop-out even though qdwChat is hidden.
		QVERIFY(mw.qdwChat->isHidden());
		QVERIFY(mw.qteChat->isVisible());

		// Hiding MainWindow (as TrayIcon::on_hideAction_triggered does) hides the pop-out too.
		mw.hide();
		QApplication::processEvents();
		QVERIFY(!mw.isVisible());
		QVERIFY(!chatWin->isVisible());
		QVERIFY(mw.chatWindow() == chatWin);
		QVERIFY(mw.qaConfigPopOutChat->isChecked());
		QVERIFY(!mw.qteChat->isVisible());

		// Showing MainWindow restores the pop-out alongside it.
		mw.show();
		QApplication::processEvents();
		QVERIFY(mw.isVisible());
		QVERIFY(chatWin->isVisible());
		QVERIFY(mw.qteChat->isVisible());

		// Activating the pop-out must emit MainWindow::windowActivated so the tray highlight clears,
		// and mark qteLog's owning window active for link tooltips and notification suppression.
		mw.activateWindow();
		QApplication::processEvents();
		QSignalSpy activatedSpy(&mw, &MainWindow::windowActivated);
		chatWin->activateWindow();
		QApplication::processEvents();
		QVERIFY(activatedSpy.count() >= 1);
		QVERIFY(mw.qteLog->window()->isActiveWindow());
		// Also verify unchecking Pop Out Chat while hidden to tray restores cleanly without leaving a dangling window.
		mw.hide();
		QApplication::processEvents();
		QVERIFY(!chatWin->isVisible());
		mw.qaConfigPopOutChat->trigger();
		QApplication::processEvents();
		QVERIFY(mw.chatWindow() == nullptr);
		QVERIFY(!mw.qaConfigPopOutChat->isChecked());
	}

#ifdef USE_OVERLAY
	void overlayShowGuiWorksWithPopOutChat() {
		MainWindowFixture *fixture = ensureFixture();
		QVERIFY(fixture != nullptr);
		MainWindow &mw = *fixture->window;

		mw.qaConfigPopOutChat->trigger();
		QApplication::processEvents();
		ChatWindow *chatWin = mw.chatWindow();
		QVERIFY(chatWin != nullptr);
		QVERIFY(chatWin->isVisible());

		// OverlayClient::showGui() skips the pop-out in its modal-dialog top-level count
		// and embeds both MainWindow and ChatWindow into QGraphicsProxyWidgets.
		QLocalSocket socket;
		OverlayClient client(&socket, nullptr);
		client.iWidth  = 1280;
		client.iHeight = 720;

		QSignalSpy finishedSpy(chatWin, &QDialog::finished);
		client.showGui();
		QApplication::processEvents();

		QCOMPARE(fixture->global->ocIntercept, &client);
		QVERIFY(mw.graphicsProxyWidget() != nullptr);
		QVERIFY(chatWin->graphicsProxyWidget() != nullptr);
		QCOMPARE(finishedSpy.count(), 0);

		client.hideGui();
		QApplication::processEvents();

		QVERIFY(fixture->global->ocIntercept == nullptr);
		QVERIFY(mw.graphicsProxyWidget() == nullptr);
		QVERIFY(chatWin->graphicsProxyWidget() == nullptr);
		QCOMPARE(finishedSpy.count(), 0);
		QVERIFY(mw.chatWindow() == chatWin);
		QVERIFY(mw.isVisible());
		QVERIFY(chatWin->isVisible());
		QVERIFY(mw.qdwLog->isHidden());
		QVERIFY(mw.qdwChat->isHidden());

		// Also verify overlay showGui/hideGui when MainWindow and pop-out are hidden to tray.
		mw.hide();
		QApplication::processEvents();
		QVERIFY(!mw.isVisible());
		QVERIFY(!chatWin->isVisible());

		client.showGui();
		QApplication::processEvents();
		QCOMPARE(fixture->global->ocIntercept, &client);
		QVERIFY(mw.graphicsProxyWidget() != nullptr);
		QVERIFY(chatWin->graphicsProxyWidget() != nullptr);

		client.hideGui();
		QApplication::processEvents();
		QVERIFY(fixture->global->ocIntercept == nullptr);
		QVERIFY(!mw.isVisible());
		QVERIFY(!chatWin->isVisible());

		mw.show();
		QApplication::processEvents();
		QVERIFY(mw.isVisible());
		QVERIFY(chatWin->isVisible());
	}
#endif
};

MUMBLE_CLIENT_TEST_MAIN(TestChatWindow)
#include "TestChatWindow.moc"
