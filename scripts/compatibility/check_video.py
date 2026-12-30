#!/usr/bin/env python3
"""Exercise private video subscriptions through a real fork server's TLS tunnel."""

import argparse
import socket
import ssl
import struct
import subprocess
import sys
import tempfile
import time
from contextlib import ExitStack
from pathlib import Path

from fixture import free_port, server_command, start_server, stop_process, wait_for_server


class Peer:
    def __init__(self, stack, context, port, tcp, udp, name, minor=5, receive=None):
        self.tcp = tcp
        self.udp = udp
        raw = stack.enter_context(socket.create_connection(("127.0.0.1", port), timeout=5))
        self.sock = stack.enter_context(context.wrap_socket(raw, server_hostname="localhost"))
        self.stream = stack.enter_context(self.sock.makefile("rb"))
        self.frames = []
        self.audio = []
        self.sharing = set()
        self.channels = {}
        self.channel_ids = {}
        self.muted = set()
        self.send(0, tcp.Version(version_v1=(1 << 16) | (minor << 8), version_v2=(1 << 48) | (minor << 32)))
        login = tcp.Authenticate(username=name, opus=True)
        if name == "SuperUser":
            login.password = "loopback-fixture"
        if receive is not None:
            login.receive_video = receive
        self.send(2, login)
        self.session = tcp.ServerSync.FromString(self.read_until(5)).session
        config = tcp.ServerConfig.FromString(self.read_until(24))
        assert config.video_relay_version >= 2, "Server does not advertise the video preference"

    def send(self, kind, message):
        body = message if isinstance(message, bytes) else message.SerializeToString()
        self.sock.sendall(struct.pack(">HI", kind, len(body)) + body)

    def read_until(self, expected):
        for _ in range(256):
            kind, length = struct.unpack(">HI", self.stream.read(6))
            assert length < 8388608
            body = self.stream.read(length)
            assert len(body) == length
            if kind == 1 and body[:1] == b"\x00":
                audio = self.udp.Audio.FromString(body[1:])
                self.audio.append((audio.sender_session, audio.opus_data))
            elif kind == 1:
                assert body[:1] == b"\x02", "Unexpected tunnel packet"
                video = self.udp.Video.FromString(body[1:])
                self.frames.append((video.sender_session, video.frame_number))
            elif kind == 7:
                info = self.tcp.ChannelState.FromString(body)
                if info.HasField("name"):
                    self.channel_ids[info.name] = info.channel_id
            elif kind == 9:
                update = self.tcp.UserState.FromString(body)
                assert not update.HasField("receive_video") and not update.HasField("video_source_session"), \
                    "A private video preference was broadcast"
                if update.HasField("channel_id"):
                    self.channels[update.session] = update.channel_id
                for key, sessions in (("screen_sharing", self.sharing), ("self_mute", self.muted)):
                    if update.HasField(key):
                        (sessions.add if getattr(update, key) else sessions.discard)(update.session)
            elif kind in (4, 12):
                raise AssertionError(f"Server rejected message with response {kind}")
            if kind == expected:
                return body
        raise AssertionError(f"No response of type {expected}")

    def barrier(self):
        # Both injection and observation use ordered TCP connections. Drain
        # the sender first, then the receiver, without relying on a sleep.
        ping = self.tcp.Ping(timestamp=time.monotonic_ns())
        self.send(3, ping)
        assert self.tcp.Ping.FromString(self.read_until(3)).timestamp == ping.timestamp

    def update(self, **values):
        values.setdefault("session", self.session)
        self.send(9, self.tcp.UserState(**values))
        self.barrier()

    def frame(self, number, payload=b"\x00\x00\x00\x01\x65\x88"):
        video = self.udp.Video(width=16, height=16, frame_number=number, fragment_count=1,
                               is_keyframe=True, video_data=payload)
        self.send(1, b"\x02" + video.SerializeToString())
        self.barrier()

    def expect(self, expected):
        self.barrier()
        assert self.frames == expected, (self.frames, expected)
        self.frames.clear()


def exercise(stack, context, port, tcp, udp):
    def peer(name, **kwargs):
        return Peer(stack, context, port, tcp, udp, name, **kwargs)

    first = peer("First", receive=False)
    second = peer("Second", receive=False)
    first.update(screen_sharing=True)
    second.update(screen_sharing=True)
    mobile = peer("Phone", receive=False)
    assert mobile.sharing == {first.session, second.session}, "Missing active shares at login"
    opus = b"\xf8\xff\xfe"  # 20 ms of silence
    first.send(1, b"\x00" + udp.Audio(target=0, frame_number=1, opus_data=opus).SerializeToString())
    first.barrier()
    mobile.barrier()
    assert mobile.audio == [(first.session, opus)], "Opting out of video interfered with voice"
    desktop = peer("Desktop")
    legacy = peer("Legacy", minor=4)

    def broadcast(number, selected):
        first.frame(number)
        second.frame(number)
        mobile.expect([(sender.session, number) for sender in selected])
        desktop.expect([(first.session, number), (second.session, number)])
        legacy.expect([])

    broadcast(1, [])
    assert mobile.sharing == {first.session, second.session}
    mobile.update(receive_video=True, video_source_session=first.session, self_mute=True)
    broadcast(2, [first])
    assert mobile.session in desktop.muted, "The public part of a mixed update was lost"
    second.update(session=mobile.session, receive_video=False, self_mute=False)
    broadcast(3, [first])
    assert mobile.session in desktop.muted
    mobile.update(video_source_session=second.session, self_mute=False)
    broadcast(4, [first])
    assert mobile.session in desktop.muted, "A source-only change was partially applied"
    first.update(screen_sharing=False)
    first.update(screen_sharing=True)
    broadcast(5, [])  # A restarted share requires fresh consent.
    mobile.update(receive_video=True, video_source_session=mobile.session)
    broadcast(6, [])
    mobile.update(receive_video=True, video_source_session=second.session)
    broadcast(7, [second])
    mobile.update(receive_video=False)
    broadcast(8, [])
    mobile.update(receive_video=True)
    broadcast(9, [first, second])
    assert mobile.sharing == {first.session, second.session}

    # Exercise self and moderator moves for both ends of a selection.
    anchor = peer("SuperUser", receive=False)
    anchor.send(7, tcp.ChannelState(parent=0, name="Side"))
    anchor.barrier()
    side = anchor.channel_ids["Side"]
    assert side != 0
    mobile.update(receive_video=True, video_source_session=first.session)
    broadcast(10, [first])
    anchor.update(session=mobile.session, channel_id=side)
    mobile.barrier()
    assert mobile.channels[mobile.session] == side
    mobile.update(channel_id=0)
    broadcast(11, [])
    mobile.update(receive_video=True, video_source_session=first.session)
    first.update(channel_id=side)
    first.update(channel_id=0)
    broadcast(12, [])

    mobile.update(channel_id=side, receive_video=True, video_source_session=first.session)
    first.update(channel_id=side)
    first.frame(13)
    mobile.expect([])  # Selecting a sharer left behind must fail closed.
    mobile.update(channel_id=0)
    mobile.update(channel_id=side, receive_video=True, video_source_session=first.session)
    first.frame(14)
    mobile.expect([(first.session, 14)])  # Select the destination in the same update.
    first.update(channel_id=0)
    mobile.update(channel_id=0, receive_video=True)
    broadcast(15, [first, second])

    # Saturate the ordinary state-update bucket. Stop must still take
    # effect, without applying any accompanying rate-limited fields.
    for _ in range(48):
        mobile.send(9, tcp.UserState(session=mobile.session))
    mobile.update(receive_video=False, self_mute=False)
    broadcast(16, [])
    assert mobile.session in desktop.muted, "A stop bypassed the ordinary state rate limit"


def exercise_budget(stack, context, port, tcp, udp, ready, bytes_per_second):
    # The aggregate record starts before readiness. By this point at
    # least the measured interval of budget is available, independent of
    # server boot time. Allow for the 32-byte charge on every fragment.
    sender = Peer(stack, context, port, tcp, udp, "Sender", receive=False)
    other = Peer(stack, context, port, tcp, udp, "Other", receive=False)
    sender.update(screen_sharing=True)
    other.update(screen_sharing=True)
    selected = Peer(stack, context, port, tcp, udp, "Selected", receive=False)
    selected.update(receive_video=True, video_source_session=sender.session)
    different = Peer(stack, context, port, tcp, udp, "Different", receive=False)
    different.update(receive_video=True, video_source_session=other.session)
    idle = Peer(stack, context, port, tcp, udp, "Idle", receive=False)
    payload = bytes(1000)
    # Accumulate enough credit for several full packets, then send a burst.
    time.sleep(max(0, ready + 1 - time.monotonic()))
    count = min(32, int((time.monotonic() - ready) * bytes_per_second / (len(payload) + 32)))
    for number in range(count):
        sender.frame(number, payload)
    selected.expect([(sender.session, n) for n in range(count)])
    # The limit must still constrain a burst for an eligible receiver.
    for number in range(100, 164):
        video = udp.Video(width=16, height=16, frame_number=number, fragment_count=1, video_data=payload)
        sender.send(1, b"\x02" + video.SerializeToString())
    sender.barrier()
    selected.barrier()
    assert len(selected.frames) < 64, "Aggregate limit was not enforced"
    different.expect([])
    idle.expect([])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("server", type=Path)
    args = parser.parse_args()
    source = Path(__file__).resolve().parents[2] / "src"
    with tempfile.TemporaryDirectory() as directory, ExitStack() as stack:
        path = Path(directory)
        subprocess.run(["protoc", f"--python_out={path}", f"--proto_path={source}",
                        "Mumble.proto", "MumbleUDP.proto"], check=True)
        sys.path.insert(0, directory)
        import Mumble_pb2 as tcp
        import MumbleUDP_pb2 as udp

        key, cert = path / "key.pem", path / "cert.pem"
        subprocess.run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "1",
                        "-subj", "/CN=localhost", "-addext", "subjectAltName=DNS:localhost",
                        "-keyout", key, "-out", cert], check=True, stderr=subprocess.DEVNULL)
        context = ssl.create_default_context(cafile=str(cert))
        context.minimum_version = ssl.TLSVersion.TLSv1_2

        def boot(name, aggregate):
            port = free_port()
            ini = path / f"{name}.ini"
            ini.write_text(f"host=127.0.0.1\nport={port}\ndatabase={path / (name + '.db')}\nbonjour=false\n"
                           f"sslKey={key}\nsslCert={cert}\nmessageburst=32\nvideobandwidthaggregate={aggregate}\n")
            log = stack.enter_context((path / f"{name}.log").open("w"))
            if name == "moves":
                # First boot creates the virtual server and SuperUser row.
                init = start_server(args.server.resolve(), ini, False, log)
                try:
                    wait_for_server(init, port)
                finally:
                    stop_process(init)
                subprocess.run(server_command(args.server.resolve(), ini, False, "--set-su-pw", "loopback-fixture"),
                               stdout=log, stderr=subprocess.STDOUT, check=True)
            server = start_server(args.server.resolve(), ini, False, log)
            stack.callback(stop_process, server)
            wait_for_server(server, port)
            return port

        exercise(stack, context, boot("moves", 0), tcp, udp)
        rate = 8192
        limited = boot("budget", rate * 8)
        exercise_budget(stack, context, limited, tcp, udp, time.monotonic(), rate)
        print("Passed: opt-out, private selection, channel moves, voice, egress, rate limits and legacy delivery")


if __name__ == "__main__":
    main()
