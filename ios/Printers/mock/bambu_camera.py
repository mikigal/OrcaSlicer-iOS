"""The camera of the pretended printer: JPEG pictures on one port as the A1 and P1 have it, H.264 over RTSP on another one as
the X1 and newer models have it. Part of bambu_mock.py, which has the options and the faults.

The pictures are in pictures.mjpeg and pictures.h264, drawn by make_pictures.swift. Each shows its number.

JPEG: https://github.com/Doridian/OpenBambuAPI/blob/main/video.md. RTSP: RFC 2326, RFC 2617 and 7616 for the login, RFC 3550 and
6184 for the packets. Nobody has written down which server the printers use and what it sends, so this one does what the
standards allow and clients easily get wrong: it joins in the middle of the video, chooses other channels than asked for,
lets numbers run over, and mixes padding, extensions and reports in.
"""
import base64
import hashlib
import os
import random
import re
import select
import socket
import struct
import time

FAULTS = {
    "camera-off": "the live view is switched off at the printer",
    "camera-missing": "the printer finds no camera",
    "camera-unencrypted": "offers its video without encryption",
    "camera-refuses": "the camera refuses the access code that is right elsewhere",
    "camera-silent": "the camera stops sending, see --camera-after",
    "camera-cut": "the connection to the camera breaks in the middle of a picture, see --camera-after",
    "camera-garbage": "the camera sends random bytes, see --camera-after",
    "camera-oversized": "the camera announces far too much, see --camera-after",
    "camera-not-jpeg": "the camera sends pictures that are none",
    "camera-loses-packets": "one packet of every 5th of 10 pictures is missing",
    "camera-splits": "everything from the camera comes in tiny pieces",
    "camera-resizes": "the video changes its size",
    "camera-new-nonce": "each answer of the login is good for one request only",
    "camera-no-options": "the camera refuses requests while it sends the video",
    "camera-other-codec": "the video is not H.264",
}

folder = os.path.dirname(os.path.abspath(__file__))


def load_jpeg():
    with open(os.path.join(folder, "pictures.mjpeg"), "rb") as file:
        # Inside of a picture FF is never followed by D9.
        return [part + b"\xff\xd9" for part in file.read().split(b"\xff\xd9") if part]


def load_h264(name):
    """Pictures as lists of units. Those that need no others begin with their parameter sets."""
    with open(os.path.join(folder, name), "rb") as file:
        units = file.read().split(b"\0\0\0\1")[1:]
    pictures, waiting = [], []
    for unit in units:
        waiting.append(unit)
        if unit[0] & 31 in (1, 5):
            pictures.append(waiting)
            waiting = []
    return pictures


def state(model, faults):
    """What the printer says about its camera. The address in it leads nowhere, as it may behind a router."""
    camera = {"ipcam_dev": "0" if "camera-missing" in faults else "1", "ipcam_record": "enable", "timelapse": "disable", "tutk_server": "disable", "mode_bits": 3}
    if model == "P1S":
        return {**camera, "resolution": ""}
    scheme = "rtsp" if "camera-unencrypted" in faults else "rtsps"
    return {**camera, "resolution": "1080p", "rtsp_url": "disable" if "camera-off" in faults else f"{scheme}://192.0.2.1/streaming/live/1"}


class Viewer:
    """One connection. Everything happens in one thread, because Python's TLS cannot read and write at the same time."""

    def __init__(self, printer, connection):
        self.printer, self.connection, self.options = printer, connection, printer.options
        self.sent = 0

    def serve(self):
        try:
            self.run()
        except (EOFError, OSError):
            pass
        finally:
            with self.printer.lock:
                if self in self.printer.viewers:
                    self.printer.viewers.remove(self)
            self.connection.close()

    def arrive(self, user, code):
        """Whether this viewer may see something. There is room for one."""
        printer = self.printer
        printer.count("camera_logins")
        if (user, code) != ("bblp", self.options.code) or printer.has("camera-refuses"):
            printer.count("camera_refused")
            return False
        for _ in range(50):
            with printer.lock:
                if not printer.viewers:
                    printer.viewers.append(self)
                    return True
            time.sleep(0.02)
        printer.problem("camera: two viewers at the same time")
        return False

    def wait(self, seconds):
        """The bytes that arrive in this time. EOFError when the client is gone."""
        if not self.connection.pending() and not select.select([self.connection], [], [], max(0, seconds))[0]:
            return b""
        data = self.connection.recv(65536)
        if not data:
            raise EOFError
        return data

    def send(self, data):
        if self.printer.has("camera-splits"):
            at = 0
            while at < len(data):
                count = random.randint(1, 40)
                self.connection.sendall(data[at:at + count])
                at += count
        else:
            self.connection.sendall(data)

    def is_due(self, fault):
        return self.printer.has(fault) and self.sent >= self.options.camera_after

    def stall(self):
        while True:
            self.wait(1)

    def break_off(self):
        """As a broken network does, without the end of TLS and of TCP."""
        self.connection.setsockopt(socket.SOL_SOCKET, socket.SO_LINGER, struct.pack("ii", 1, 0))
        socket.socket.close(self.connection)
        raise EOFError


class PictureServer(Viewer):
    """A login and then a header and a JPEG, again and again."""

    pictures = load_jpeg()

    def run(self):
        login = b""
        self.connection.settimeout(5)
        while len(login) < 80:
            login += self.wait(5) or self.fail("no login")
        if len(login) != 80 or struct.unpack_from("<IIII", login) != (64, 0x3000, 0, 0):
            self.fail("unexpected login")
        fields = [login[16:48], login[48:80]]
        for field in fields:
            if b"\0" in field.rstrip(b"\0"):
                self.fail("the login has to be filled up with zeros")
        # Who has the wrong code is hung up on without a word.
        if not self.arrive(*(field.rstrip(b"\0").decode() for field in fields)):
            return
        while True:
            self.send_picture(self.pictures[self.sent % len(self.pictures)])
            self.sent += 1
            if self.wait(1 / self.options.camera_rate):
                self.printer.problem("camera: more than a login")

    def fail(self, text):
        self.printer.problem("camera: " + text)
        raise EOFError

    def send_picture(self, picture):
        # The third number is 1 in every header that somebody has written down. Nobody knows what it means.
        header = struct.pack("<IIII", len(picture), 0, 1, 0)
        if self.is_due("camera-silent") or self.printer.has("silent"):
            self.stall()
        if self.is_due("camera-cut"):
            self.send(header + picture[:len(picture) // 2])
            self.break_off()
        if self.is_due("camera-garbage"):
            self.send(os.urandom(20000))
            self.stall()
        if self.is_due("camera-oversized"):
            self.send(struct.pack("<IIII", 0xF0000000, 0, 1, 0))
            while True:
                self.send(picture)
        if self.is_due("camera-not-jpeg"):
            # Something else that programs for pictures could open.
            picture = b"GIF89a" + picture[6:]
        self.send(header + picture)


class VideoServer(Viewer):
    """RTSP with everything in one connection."""

    video = load_h264("pictures.h264")
    small = load_h264("pictures-small.h264")
    path = "/streaming/live/1"
    # With what separates the values of a header.
    realm = "Mock, qop=none"
    largest = 500

    def __init__(self, printer, connection):
        super().__init__(printer, connection)
        self.received = b""
        self.nonces, self.is_known = {}, False
        self.session = None
        self.channel = None
        self.is_playing = False
        self.last_request = time.monotonic()
        # Both run over after a few pictures.
        self.sequence = 65500
        self.clock = 2 ** 32 - 20000
        self.source = random.getrandbits(32)
        # In the middle, so the first ones cannot be decoded.
        self.next = 7

    def run(self):
        due = time.monotonic()
        while True:
            self.received += self.wait(max(0, due - time.monotonic()) if self.is_playing else 1)
            while self.received:
                end = self.received.find(b"\r\n\r\n")
                if end < 0:
                    break
                request, self.received = self.received[:end].decode(), self.received[end + 4:]
                self.answer(request)
                due = time.monotonic()
            if time.monotonic() - self.last_request > self.options.camera_timeout:
                raise EOFError
            if self.is_playing and time.monotonic() >= due:
                self.send_picture()
                due = time.monotonic() + 1 / self.options.camera_rate

    def problem(self, text):
        self.printer.problem("camera: " + text)

    # --- Requests

    def answer(self, request):
        self.last_request = time.monotonic()
        first, *lines = request.split("\r\n")
        match = re.fullmatch(r"([A-Z_]+) (rtsps://\S+) RTSP/1\.0", first)
        if not match or not all(re.fullmatch(r"[A-Za-z-]+: [^\r\n]+", line) for line in lines):
            self.problem(f"unexpected request {request!r}")
            raise EOFError
        method, url = match.groups()
        headers = {line.partition(": ")[0].lower(): line.partition(": ")[2] for line in lines}
        number = headers.get("cseq", "")
        if not number.isdigit():
            self.problem(f"{method} without a number")
        if "@" in url or self.options.code in request.replace(number, "") and "Basic" not in request:
            self.problem(f"{method} tells the access code")
        reply = lambda status, *more, body="": self.send(("\r\n".join([f"RTSP/1.0 {status}", f"CSeq: {number}", *more]) + "\r\n\r\n" + body).encode())

        if method == "OPTIONS" and not self.is_playing:
            return reply("200 OK", "Public: OPTIONS, DESCRIBE, SETUP, TEARDOWN, PLAY, PAUSE, GET_PARAMETER")
        if not self.is_allowed(method, url, headers.get("authorization")):
            return reply("401 Unauthorized", *self.challenges(is_stale="authorization" in headers and self.printer.has("camera-new-nonce") and not self.session))
        if self.printer.has("silent") or not self.sent and self.is_due("camera-silent"):
            self.stall()
        if method != "DESCRIBE" and method != "SETUP" and headers.get("session") != self.session:
            self.problem(f"{method} without the session")
            return reply("454 Session Not Found")
        base = f"rtsps://127.0.0.1:{self.connection.getsockname()[1]}{self.path}"
        if url not in (base, base + "/", base + "/track1"):
            self.problem(f"{method} {url}")
            return reply("404 Not Found")

        if method == "DESCRIBE":
            if not self.sent and self.is_due("camera-oversized"):
                self.send(f"RTSP/1.0 200 OK\r\nCSeq: {number}\r\nContent-Length: 99999999999\r\n\r\n".encode())
                while True:
                    self.send(b"a=" + b"x" * 1000 + b"\r\n")
            if not self.sent and self.is_due("camera-garbage"):
                self.send(self.garbage())
                self.stall()
            if headers.get("accept") != "application/sdp":
                self.problem("DESCRIBE has to ask for application/sdp")
            body = self.description()
            return reply("200 OK", f"Content-Base: {base}/", "Content-Type: application/sdp", f"Content-Length: {len(body)}", body=body)
        if method == "SETUP":
            transport = headers.get("transport", "")
            if url != base + "/track1" or not re.fullmatch(r"RTP/AVP/TCP;unicast;interleaved=\d+-\d+", transport):
                self.problem(f"SETUP {url} with {transport!r}")
                return reply("461 Unsupported Transport")
            self.session, self.channel = "%08X" % random.getrandbits(32), 4
            return reply("200 OK", "Transport: RTP/AVP/TCP;unicast;interleaved=4-5;ssrc=%08X" % self.source, f"Session: {self.session};timeout={self.options.camera_timeout}")
        if method == "PLAY":
            # The first pictures may be faster than the answer.
            self.is_playing = True
            self.send_picture()
            return reply("200 OK", f"Session: {self.session}", f"RTP-Info: url={base}/track1;seq={self.sequence}")
        if method == "OPTIONS":
            self.printer.count("camera_pings")
            if self.printer.has("camera-no-options"):
                return reply("501 Not Implemented")
            return reply("200 OK", f"Session: {self.session}")
        if method == "TEARDOWN":
            self.printer.count("camera_goodbyes")
            reply("200 OK")
            raise EOFError
        self.problem(f"unknown request {method}")
        return reply("501 Not Implemented")

    def description(self):
        sets = [base64.b64encode(unit).decode() for unit in self.video[0] if unit[0] & 31 in (7, 8)]
        parameters = "packetization-mode=1;profile-level-id=" + self.video[0][0][1:4].hex()
        if self.options.camera_sets != "stream":
            parameters += "; sprop-parameter-sets=" + ",".join(sets)
        return "\r\n".join([
            "v=0", "o=- 1 1 IN IP4 192.0.2.1", "s=Mock", "t=0 0", "a=control:*", "a=range:npt=0-",
            # Something else, which a client has to pass over.
            "m=application 0 RTP/AVP 107", "a=rtpmap:107 vnd.onvif.metadata/90000", "a=control:track2",
            "m=video 0 RTP/AVP 96", "c=IN IP4 0.0.0.0", "b=AS:500",
            "a=rtpmap:96 " + ("H265" if self.printer.has("camera-other-codec") else "H264") + "/90000",
            "a=fmtp:96 " + parameters, "a=control:track1", ""])

    # --- Login

    def challenges(self, is_stale):
        kind, nonce = self.options.camera_login, "%032x" % random.getrandbits(128)
        # With this fault the first one is too old at once.
        if self.is_known or not self.printer.has("camera-new-nonce"):
            self.nonces[nonce] = 0
        self.is_known = True
        digest = f'WWW-Authenticate: Digest realm="{self.realm}", nonce="{nonce}"' + (", stale=TRUE" if is_stale else "")
        basic = f'WWW-Authenticate: Basic realm="{self.realm}"'
        if kind == "digest-new":
            return [digest + ', opaque="5ccc", qop="auth,auth-int", algorithm=SHA-256', digest + ', opaque="5ccc", qop="auth", algorithm=MD5']
        return {"digest": [digest], "basic": [basic], "both": [basic, digest]}[kind]

    def is_allowed(self, method, url, header):
        """False also counts as a refused login, but for the first request, which nobody can get right."""
        if not header:
            return False
        kind, _, rest = header.partition(" ")
        if kind == "Basic":
            if self.options.camera_login == "both":
                self.problem("Basic although Digest is possible")
            user, _, code = base64.b64decode(rest).decode().partition(":")
            right = code == self.options.code
        else:
            fields = {name: quoted or plain for name, quoted, plain in re.findall(r'(\w+)=(?:"([^"]*)"|([^\s,"]+))', rest)}
            user, code = fields.get("username"), None
            right = self.is_digest_right(fields, method, url)
            if right is None:
                return False
        if self.session or right and self.viewing():
            return right
        return self.arrive(user, self.options.code if right else "wrong")

    def viewing(self):
        return self in self.printer.viewers

    def is_digest_right(self, fields, method, url):
        """None when its nonce is used up."""
        algorithm = fields.get("algorithm", "MD5")
        digest = lambda text: hashlib.new({"MD5": "md5", "SHA-256": "sha256"}[algorithm], text.encode()).hexdigest()
        if fields.get("realm") != self.realm or fields.get("uri") != url:
            self.problem(f"Digest for something else: {fields}")
            return False
        nonce = fields.get("nonce")
        if nonce not in self.nonces:
            return None
        secret = digest(f"{fields['username']}:{fields['realm']}:{self.options.code}")
        request = digest(f"{method}:{url}")
        if self.options.camera_login == "digest-new":
            # Every request counts, so that nobody can repeat one.
            count = int(fields["nc"], 16)
            if fields.get("qop") != "auth" or fields.get("opaque") != "5ccc" or len(fields["nc"]) != 8 or count <= self.nonces[nonce]:
                self.problem(f"Digest without what was asked for: {fields}")
                return False
            self.nonces[nonce] = count
            expected = digest(f"{secret}:{nonce}:{fields['nc']}:{fields['cnonce']}:auth:{request}")
        else:
            if "qop" in fields:
                self.problem("Digest with qop, which was not offered")
            expected = digest(f"{secret}:{nonce}:{request}")
        if self.printer.has("camera-new-nonce"):
            del self.nonces[nonce]
        return fields.get("response") == expected

    # --- Video

    @staticmethod
    def garbage():
        """Nothing that can begin an answer or a packet. By chance it would sometimes, and then only the silence after it is noticed."""
        return b"\0" + os.urandom(20000)

    def packet(self, payload, is_last, drop=False):
        """RTP in the frame of RTSP, sometimes with an extension and padding."""
        first, number = 0x80, self.sequence
        self.sequence = (self.sequence + 1) & 0xFFFF
        if drop:
            return b""
        extension = b""
        if number % 7 == 0:
            first |= 0x10
            extension = struct.pack(">HHI", 0xABAC, 1, number)
        if number % 5 == 0:
            first |= 0x20
            payload += b"\0\0\0\4"
        data = struct.pack(">BBHII", first, 96 | (0x80 if is_last else 0), number, self.clock, self.source) + extension + payload
        return self.frame(self.channel, data)

    @staticmethod
    def frame(channel, data):
        return struct.pack(">cBH", b"$", channel, len(data)) + data

    def packets(self, units, has_loss):
        """Small units alone, large ones in pieces, and the parameter sets together in one packet."""
        sets = [unit for unit in units if unit[0] & 31 not in (1, 5)]
        if self.options.camera_sets == "sdp":
            sets = []
        slices = [unit for unit in units if unit[0] & 31 in (1, 5)]
        if sets:
            yield self.packet(b"\x78" + b"".join(struct.pack(">H", len(unit)) + unit for unit in sets), False)
        for unit in slices:
            is_last = unit is slices[-1]
            if len(unit) <= self.largest:
                yield self.packet(unit, is_last, has_loss)
                continue
            parts = [unit[at:at + self.largest] for at in range(1, len(unit), self.largest)]
            for index, part in enumerate(parts):
                position = (0x80 if index == 0 else 0) | (0x40 if index == len(parts) - 1 else 0)
                yield self.packet(bytes([unit[0] & 0xE0 | 28, position | unit[0] & 31]) + part, is_last and index == len(parts) - 1, has_loss and index == len(parts) // 2)

    def send_picture(self):
        if self.is_due("camera-silent") or self.printer.has("silent"):
            self.stall()
        video = self.small if self.printer.has("camera-resizes") and self.next // 10 % 4 == 3 else self.video
        index = self.next % len(video)
        packets = b"".join(self.packets(video[index], self.printer.has("camera-loses-packets") and index % 10 == 4))
        self.clock = (self.clock + 90000 // 15) & 0xFFFFFFFF
        if self.is_due("camera-cut"):
            self.send(packets[:len(packets) // 2])
            self.break_off()
        if self.is_due("camera-garbage"):
            self.send(self.garbage())
            self.stall()
        self.send(packets)
        self.next += 1
        self.sent += 1
        if self.sent % 5 == 0:
            # A report about the stream, and something on a channel that nobody has asked for.
            self.send(self.frame(self.channel + 1, struct.pack(">BBHIIIIII", 0x80, 200, 6, self.source, 0, 0, self.clock, 0, 0)) + self.frame(9, b"noise for nobody"))
