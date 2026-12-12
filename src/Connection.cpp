// Copyright The Mumble Developers. All rights reserved.
// Use of this source code is governed by a BSD-style license
// that can be found in the LICENSE file at the root of the
// Mumble source tree or at <https://www.mumble.info/LICENSE>.

#include "Connection.h"

#include "Logger.h"
#include "Mumble.pb.h"
#include "SSL.h"

#include <QtCore/QtEndian>
#include <QtNetwork/QHostAddress>

#ifdef Q_OS_WIN
#	include <qos2.h>
#else
#	include <netinet/in.h>
#	include <netinet/tcp.h>
#	include <sys/socket.h>
#	include <sys/types.h>
#endif

#ifdef Q_OS_WIN
HANDLE Connection::hQoS = nullptr;
#endif

using namespace mumble;

Connection::Connection(QObject *p, QSslSocket *qtsSock) : QObject(p) {
	qtsSocket = qtsSock;
	qtsSocket->setParent(this);
	iPacketLength        = -1;
	bDisconnectedEmitted = false;

	connect(qtsSocket, &QSslSocket::bytesWritten, this, [this](qint64) { emit outputProgress(pendingSendBytes()); });
	connect(qtsSocket, &QSslSocket::encryptedBytesWritten, this,
			[this](qint64) { emit outputProgress(pendingSendBytes()); });

	static bool bDeclared = false;
	if (!bDeclared) {
		bDeclared = true;
		qRegisterMetaType< QAbstractSocket::SocketError >("QAbstractSocket::SocketError");
	}

	int nodelay = 1;
	setsockopt(static_cast< int >(qtsSocket->socketDescriptor()), IPPROTO_TCP, TCP_NODELAY,
			   reinterpret_cast< char * >(&nodelay), static_cast< socklen_t >(sizeof(nodelay)));

	connect(qtsSocket, SIGNAL(errorOccurred(QAbstractSocket::SocketError)), this,
			SLOT(socketError(QAbstractSocket::SocketError)));
	connect(qtsSocket, SIGNAL(encrypted()), this, SIGNAL(encrypted()));
	connect(qtsSocket, SIGNAL(readyRead()), this, SLOT(socketRead()));
	connect(qtsSocket, SIGNAL(disconnected()), this, SLOT(socketDisconnected()));
	connect(qtsSocket, SIGNAL(sslErrors(const QList< QSslError > &)), this,
			SLOT(socketSslErrors(const QList< QSslError > &)));
	m_readRetry.setSingleShot(true);
	connect(&m_readRetry, &QTimer::timeout, this, &Connection::socketRead);
#ifdef Q_OS_WIN
	dwFlow = 0;
#endif
}

Connection::~Connection() {
#ifdef Q_OS_WIN
	if (dwFlow && hQoS) {
		if (!QOSRemoveSocketFromFlow(hQoS, 0, dwFlow, 0))
			warn("Connection: Failed to remove flow from QoS");
	}
#endif
}

void Connection::setToS() {
#if defined(Q_OS_WIN)
	if (dwFlow || peerAddress().toAddress().isLoopback() || !hQoS) {
		return;
	}

	if (!QOSAddSocketToFlow(hQoS, qtsSocket->socketDescriptor(), nullptr, QOSTrafficTypeAudioVideo,
							QOS_NON_ADAPTIVE_FLOW, reinterpret_cast< PQOS_FLOWID >(&dwFlow)))
		warn("Connection: Failed to add flow to QOS");
#elif defined(Q_OS_UNIX)
	const int fd = static_cast< int >(qtsSocket->socketDescriptor());
	int val      = 0xa0;

	auto setTos = [&](const int level, const int optname) {
		if (setsockopt(fd, level, optname, &val, sizeof(val)) == 0) {
			return true;
		}

		val = 0x60;
		return setsockopt(fd, level, optname, &val, sizeof(val)) == 0;
	};

	bool ok = false;
	if (qtsSocket->peerAddress().protocol() == QAbstractSocket::IPv6Protocol) {
		ok = setTos(IPPROTO_IPV6, IPV6_TCLASS);
		// Dual-stack listen: peer may be IPv4-mapped on an AF_INET6 fd.
		if (qtsSocket->peerAddress().toIPv4Address()) {
			val = 0xa0;
			setTos(IPPROTO_IP, IP_TOS);
		}
	} else {
		ok = setTos(IPPROTO_IP, IP_TOS);
	}

	if (!ok) {
		warn("Connection: Failed to set TOS/TCLASS");
	}
#	if defined(SO_PRIORITY)
	socklen_t optlen = sizeof(val);
	if (getsockopt(static_cast< int >(qtsSocket->socketDescriptor()), SOL_SOCKET, SO_PRIORITY, &val, &optlen) == 0) {
		if (val == 0) {
			val = 6;
			setsockopt(static_cast< int >(qtsSocket->socketDescriptor()), SOL_SOCKET, SO_PRIORITY, &val, sizeof(val));
		}
	}
#	endif

#endif
}

void Connection::setReadAdmission(std::function< ReadAdmission(Mumble::Protocol::TCPMessageType, qint64) > admission,
								  int timeoutMSecs) {
	m_readAdmission    = std::move(admission);
	m_readPauseTimeout = qMax(1, timeoutMSecs);
	// Large enough for every valid protocol frame, bounded while reads pause.
	qtsSocket->setReadBufferSize(8 * 1024 * 1024);
}

/**
 * This function waits until a complete package is received and then emits it as a message.
 * It gets called everytime new data is available and interprets the message prefix header
 * to figure out the type and length. It then waits until the complete message is buffered
 * and emits it as a message so it can be handled by the corresponding message handler
 * routine.
 *
 * @see QSslSocket::readyRead()
 * @see void ServerHandler::message(unsigned int msgType, const QByteArray &qbaMsg)
 * @see void Server::message(unsigned int uiType, const QByteArray &qbaMsg, ServerUser *u)
 */
void Connection::socketRead() {
	while (true) {
		qint64 iAvailable = qtsSocket->bytesAvailable();
		if (iPacketLength == -1) {
			if (iAvailable < 6)
				return;

			unsigned char a_ucBuffer[6];

			qtsSocket->read(reinterpret_cast< char * >(a_ucBuffer), 6);
			m_type        = static_cast< Mumble::Protocol::TCPMessageType >(qFromBigEndian< quint16 >(&a_ucBuffer[0]));
			iPacketLength = qFromBigEndian< int >(&a_ucBuffer[2]);
			iAvailable -= 6;

			// Check the length before waiting for the body, so a peer cannot make us buffer
			// a body we would reject anyway.
			if (iPacketLength < 0 || iPacketLength > 0x7fffff) {
				warn("Host tried to send huge or invalid packet");
				disconnectSocket(true);
				return;
			}
		}

		if (iAvailable < iPacketLength)
			return;

		const auto admission = m_readAdmission ? m_readAdmission(m_type, iPacketLength) : ReadAdmission::Ready;
		bool rejected        = false;
		if (admission == ReadAdmission::Defer) {
			if (!m_readPauseClock.isValid()
				|| (!m_frameDeferred && m_lastReadDeferral.isValid()
					&& m_lastReadDeferral.elapsed() > m_readPauseTimeout))
				m_readPauseClock.start();
			m_lastReadDeferral.restart();
			m_frameDeferred = true;
			if (m_readPauseClock.elapsed() < m_readPauseTimeout) {
				m_readRetry.start(20);
				return;
			}
			rejected = true;
		} else if (admission == ReadAdmission::Ready) {
			m_readPauseClock.invalidate();
			m_lastReadDeferral.invalidate();
		}
		m_readRetry.stop();
		m_frameDeferred      = false;
		QByteArray qbaBuffer = qtsSocket->read(iPacketLength);
		iPacketLength        = -1;

		if (rejected)
			emit messageRejected(m_type, qbaBuffer);
		else
			emit message(m_type, qbaBuffer);
	}
}

void Connection::socketError(QAbstractSocket::SocketError err) {
	emit connectionClosed(err, qtsSocket->errorString());
}

void Connection::socketSslErrors(const QList< QSslError > &qlErr) {
	emit handleSslErrors(qlErr);
}

void Connection::proceedAnyway() {
	qtsSocket->ignoreSslErrors();
}

void Connection::socketDisconnected() {
	emit connectionClosed(QAbstractSocket::UnknownSocketError, QString());
}

[[nodiscard]] bool Connection::messageToNetwork(const ::google::protobuf::Message &msg,
												Mumble::Protocol::TCPMessageType msgType, QByteArray &cache) {
#if GOOGLE_PROTOBUF_VERSION >= 3004000
	std::size_t len = msg.ByteSizeLong();
#else
	// ByteSize() has been deprecated as of protobuf v3.4
	std::size_t len = msg.ByteSize();
#endif
	if (len > 0x7fffff)
		return false;
	cache.resize(static_cast< int >(len + 6));
	unsigned char *uc = reinterpret_cast< unsigned char * >(cache.data());
	qToBigEndian< quint16 >(static_cast< quint16 >(msgType), &uc[0]);
	qToBigEndian< quint32 >(static_cast< unsigned int >(len), &uc[2]);

	bool success = msg.SerializeToArray(uc + 6, static_cast< int >(len));
	if (!success) {
		log::warn("Failed to serialize protobuf message");
		cache.clear();
		return false;
	}
	return true;
}

void Connection::sendMessage(const QByteArray &qbaMsg) {
	if (qbaMsg.isEmpty() || m_sendQueueBlocked || qtsSocket->state() != QAbstractSocket::SocketState::ConnectedState) {
		return;
	}

	if (m_maxPendingSendBytes > 0) {
		const qint64 plaintext = qtsSocket->bytesToWrite();
		const qint64 encrypted = qtsSocket->encryptedBytesToWrite();
		// Subtract rather than add potentially large queue sizes. Count both Qt
		// buffers: bytesToWrite() alone excludes already encrypted output.
		if (plaintext > m_maxPendingSendBytes || encrypted > m_maxPendingSendBytes - plaintext
			|| qbaMsg.size() > m_maxPendingSendBytes - plaintext - encrypted) {
			m_sendQueueBlocked = true;
			// A synchronous abort can remove a ServerUser from a channel while
			// its broadcast loop is still iterating that channel's users.
			QMetaObject::invokeMethod(
				this,
				[this]() {
					qWarning("Outgoing TCP queue exceeded connection limit; disconnecting slow peer");
					disconnectSocket(true);
				},
				Qt::QueuedConnection);
			return;
		}
	}

	qtsSocket->write(qbaMsg);
	emit outputProgress(pendingSendBytes());
}

qint64 Connection::pendingSendBytes() const {
	return qtsSocket->bytesToWrite() + qtsSocket->encryptedBytesToWrite();
}

void Connection::setMaxPendingSendBytes(qint64 bytes) {
	m_maxPendingSendBytes = qMax< qint64 >(0, bytes);
}

void Connection::forceFlush() {
	if (qtsSocket->state() != QAbstractSocket::ConnectedState)
		return;

	if (!qtsSocket->isEncrypted())
		return;

	qtsSocket->flush();
}

void Connection::disconnectSocket(bool force) {
	if (qtsSocket->state() == QAbstractSocket::UnconnectedState) {
		emit connectionClosed(QAbstractSocket::UnknownSocketError, QString());
		return;
	}

	if (force)
		qtsSocket->abort();
	else
		qtsSocket->disconnectFromHost();
}

HostAddress Connection::peerAddress() const {
	return qtsSocket->peerAddress();
}

quint16 Connection::peerPort() const {
	return qtsSocket->peerPort();
}

HostAddress Connection::localAddress() const {
	return qtsSocket->localAddress();
}

quint16 Connection::localPort() const {
	return qtsSocket->localPort();
}

QSslCertificate Connection::peerCertificate() const {
	return qtsSocket->peerCertificate();
}

QList< QSslCertificate > Connection::peerCertificateChain() const {
	// The documentation of QSslSocket::peerCertificateChain() actually says nothing
	// about the order of the certificates in the chain. The sentence in this functions
	// documentation is taken from QSslConfiguration::peerCertificateChain().
	// Through tests and by looking into Qt's source code it was validated,
	// that these two functions do the same thing.
	// See mumble-voip/mumble#5280 for more information.
	return qtsSocket->peerCertificateChain();
}

QSslCipher Connection::sessionCipher() const {
	return qtsSocket->sessionCipher();
}

QSsl::SslProtocol Connection::sessionProtocol() const {
	return qtsSocket->sessionProtocol();
}

QString Connection::sessionProtocolString() const {
	return MumbleSSL::protocolToString(sessionProtocol());
}

#ifdef Q_OS_WIN
void Connection::setQoS(HANDLE hParentQoS) {
	hQoS = hParentQoS;
}
#endif
