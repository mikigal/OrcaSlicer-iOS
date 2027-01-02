"""What all mock hosts have in common: a strict HTTP/1.1 server, WebSocket, a text console, records and faults.

Strict means that a request which a small printer's server could misread is a "problem" in the record, even when this server
understands it: no or two lengths, chunks, a wrong Host header, letters in the path that are not escaped, a bad multipart body.
"""
import base64
import hashlib
import json
import os
import re
import shutil
import socket
import ssl
import struct
import subprocess
import tempfile
import threading
import time
import urllib.parse


class Cut(Exception):
    """The connection is over."""


class Reply(Exception):
    """An answer that ends the handling of a request."""

    def __init__(self, status, body=b"", headers=None, kind="application/json"):
        super().__init__(status)
        if not isinstance(body, (bytes, str)):
            body = json.dumps(body)
        self.status = status
        self.body = body.encode() if isinstance(body, str) else body
        self.headers = dict(headers or {})
        self.kind = kind


class Request:
    def __init__(self, method, target, headers, stream, mock):
        self.method, self.target, self.headers, self.stream, self.mock = method, target, headers, stream, mock
        self.path, _, self.raw_query = target.partition("?")
        self.query = dict(urllib.parse.parse_qsl(self.raw_query, keep_blank_values=True))
        self.length = int(headers.get("content-length", "0"))
        self.left = self.length
        self.fields, self.file = {}, None

    def header(self, name):
        return self.headers.get(name.lower())

    def read(self, count):
        """Up to `count` bytes of the body, and nothing at the end."""
        mock, count = self.mock, min(count, self.left)
        if count == 0:
            return b""
        received = self.length - self.left
        if self.length > 4096:  # an upload
            if mock.fault("cut") is not None and received >= mock.fault("cut"):
                raise Cut("as asked")
            if mock.fault("slow"):
                time.sleep(mock.fault("slow"))
        data = self.stream.recv(count)
        if not data:
            raise Cut("in the body")
        self.left -= len(data)
        return data

    def body(self):
        data = b""
        while self.left:
            data += self.read(65536)
        return data

    def hash_body(self):
        digest = hashlib.sha256()
        while self.left:
            digest.update(self.read(65536))
        self.file = {"name": None, "size": self.length, "sha256": digest.hexdigest()}
        return self.file

    def form(self, required, optional=()):
        """Reads a form without files, as web pages send it."""
        if self.header("Content-Type") != "application/x-www-form-urlencoded":
            self.mock.problem("no simple form: %s" % self.header("Content-Type"))
            raise Reply(400, {"message": "No form"})
        entries = urllib.parse.parse_qsl(self.body().decode("ascii"), keep_blank_values=True, strict_parsing=True, errors="strict")
        self.fields = dict(entries)
        if len(entries) != len(self.fields) or not set(required) <= set(self.fields) <= {*required, *optional}:
            self.mock.problem("the form has other fields than expected: %s" % [name for name, _ in entries])
            raise Reply(400, {"message": "Bad form"})
        return self.fields

    def multipart(self, allowed, file_field):
        """Reads a form with one file. Every field has to be in `allowed`."""
        match = re.fullmatch(r"multipart/form-data; boundary=([^\s;\"]{1,70})", self.header("Content-Type") or "")
        if not match:
            self.mock.problem("no multipart form: %s" % self.header("Content-Type"))
            raise Reply(400, {"error": "No multipart form"})
        mark = b"\r\n--" + match.group(1).encode()
        buffer = b"\r\n"  # so that the first boundary looks like the others

        def until(end, sink):
            """Gives everything before `end` to the sink."""
            nonlocal buffer
            while end not in buffer:
                keep = len(end) - 1
                if len(buffer) > keep:
                    sink(buffer[:len(buffer) - keep])
                    buffer = buffer[len(buffer) - keep:]
                more = self.read(65536)
                if not more:
                    self.mock.problem("the form has no end")
                    raise Reply(400, {"error": "Incomplete form"})
                buffer += more
            at = buffer.index(end)
            sink(buffer[:at])
            buffer = buffer[at + len(end):]

        def expect_nothing(data):
            if data:
                self.mock.problem("bytes outside of the parts of the form")

        until(mark, expect_nothing)
        while True:
            while len(buffer) < 2:
                more = self.read(65536)
                if not more:
                    self.mock.problem("the form has no end")
                    raise Reply(400, {"error": "Incomplete form"})
                buffer += more
            if buffer.startswith(b"--"):
                if buffer[2:] + self.body() != b"\r\n":
                    self.mock.problem("something follows after the form")
                break
            head = []
            until(b"\r\n\r\n", head.append)
            lines = b"".join(head).decode("utf-8").split("\r\n")[1:]
            headers = {line.partition(":")[0].lower(): line.partition(":")[2].strip() for line in lines}
            match = re.fullmatch(r'form-data; name="([^"]*)"(?:; filename="([^"]*)")?', headers.get("content-disposition", ""))
            if not match:
                self.mock.problem("a part without a name: %r" % lines)
                raise Reply(400, {"error": "Bad form"})
            name, filename = match.groups()
            if name not in allowed and name != file_field:
                self.mock.problem("the form has an unknown field %s" % name)
            if name in self.fields or (name == file_field and self.file):
                self.mock.problem("the form has the field %s twice" % name)
            if (filename is not None) != (name == file_field):
                self.mock.problem("the field %s should%s be a file" % (name, "" if name == file_field else " not"))
            if filename is not None:
                digest, size = hashlib.sha256(), [0]

                def add(data):
                    digest.update(data)
                    size[0] += len(data)

                until(mark, add)
                self.file = {"name": filename, "size": size[0], "sha256": digest.hexdigest()}
            else:
                value = []
                until(mark, value.append)
                self.fields[name] = b"".join(value).decode("utf-8")
        if self.file is None:
            self.mock.problem("the form has no file")
            raise Reply(400, {"error": "No file"})
        return self.file


class Mock:
    """One host. Subclasses answer in handle()."""

    usual_ports = {}  # name of a console or WebSocket handler: the port a real printer has for it

    def __init__(self, options):
        self.lock = threading.RLock()
        self.options = options
        self.requests, self.problems, self.messages = [], [], []
        self.files, self.started, self.sessions = {}, None, 0
        self.folder = None
        self.names = ["127.0.0.1", "localhost"]  # of this host, in requests
        self.context = None
        self.ports, self.fingerprint = {}, None
        if options.get("tls"):
            self.renew_certificate()
        self.port = self.listen(self.serve_http)
        for name, usual in self.usual_ports.items():
            self.ports[str(usual)] = self.listen(getattr(self, name))

    # --- For the tests

    def fault(self, name):
        return self.options.get(name)

    def problem(self, text):
        with self.lock:
            self.problems.append(text)

    def store(self, name, file):
        """Only complete files get here."""
        with self.lock:
            self.files[name] = {"size": file["size"], "sha256": file["sha256"]}

    def record(self):
        with self.lock:
            return {"requests": self.requests, "problems": self.problems, "files": self.files, "started": self.started,
                    "messages": self.messages}

    def renew_certificate(self):
        self.folder = self.folder or tempfile.mkdtemp(prefix="mock-host-")
        key, certificate = os.path.join(self.folder, "key.pem"), os.path.join(self.folder, "certificate.pem")
        subprocess.run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "30", "-subj", "/CN=mock printer",
                        "-addext", "subjectAltName=IP:127.0.0.1,DNS:localhost", "-keyout", key, "-out", certificate],
                       check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.load_cert_chain(certificate, key)
        self.context = context
        with open(certificate) as file:
            der = ssl.PEM_cert_to_DER_cert(file.read())
        digest = hashlib.sha256(der).hexdigest().upper()
        self.fingerprint = ":".join(digest[i:i + 2] for i in range(0, 64, 2))

    def close(self):
        if self.folder:
            shutil.rmtree(self.folder, ignore_errors=True)

    # --- Connections

    def listen(self, serve):
        listener = socket.socket()
        listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        listener.bind(("127.0.0.1", 0))
        listener.listen(16)

        def accept():
            while True:
                connection, _ = listener.accept()
                threading.Thread(target=self.guard, args=(serve, connection), daemon=True).start()

        threading.Thread(target=accept, daemon=True).start()
        return listener.getsockname()[1]

    def guard(self, serve, connection):
        try:
            connection.settimeout(60)
            if serve == self.serve_http and self.context:
                connection = self.context.wrap_socket(connection, server_side=True)
            serve(connection)
        except (Cut, OSError):
            pass
        finally:
            try:
                connection.close()
            except OSError:
                pass

    @staticmethod
    def read_head(connection, buffer):
        while b"\r\n\r\n" not in buffer:
            data = connection.recv(65536)
            if not data:
                raise Cut("before a request")
            buffer += data
            if buffer[0] == 0x16:  # somebody wants a safe connection, and this is none
                connection.sendall(b"HTTP/1.1 400 Bad Request\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
                raise Cut("TLS")
            if len(buffer) > 64 * 1024 + 65536:
                raise Cut("the head is too long")
        head, _, rest = buffer.partition(b"\r\n\r\n")
        return head.decode("latin-1").split("\r\n"), rest

    def serve_http(self, connection):
        rest = b""
        while True:
            lines, rest = self.read_head(connection, rest)
            stream = Buffered(connection, rest)
            request = self.parse(lines, stream)
            entry = {"method": request.method, "path": request.path, "query": request.query, "headers": request.headers}
            with self.lock:
                self.requests.append(entry)
            if self.fault("silent") and self.fault("silent") in request.path:
                time.sleep(3600)
            try:
                if self.fault("redirect"):
                    raise Reply(self.fault("redirect_status") or 307, "", {"Location": self.fault("redirect").replace("{target}", request.target)})
                self.handle(request)
                raise Reply(404, self.not_found(request))
            except Reply as answer:
                reply = answer
            except Cut:
                entry["cut"] = request.length - request.left
                raise
            entry.update(status=reply.status, fields=request.fields, file=request.file)
            early = request.left > 0
            head = ["HTTP/1.1 %d %s" % (reply.status, "Status"), "Content-Type: " + reply.kind, "Content-Length: %d" % len(reply.body)]
            head += ["%s: %s" % header for header in reply.headers.items()]
            if early and not self.fault("holds"):
                head.append("Connection: close")
            connection.sendall("\r\n".join(head).encode("latin-1") + b"\r\n\r\n" + (b"" if request.method == "HEAD" else reply.body))
            if early:
                if self.fault("holds"):
                    time.sleep(3600)
                self.linger(connection)
                return
            rest = stream.rest

    @staticmethod
    def linger(connection):
        """As nginx does it: read a little longer, so that the answer is not lost when the connection closes."""
        try:
            connection.shutdown(socket.SHUT_WR)
            connection.settimeout(0.5)
            end = time.time() + 2
            while time.time() < end and connection.recv(65536):
                pass
        except OSError:
            pass

    def parse(self, lines, stream):
        match = re.fullmatch(r"([A-Z]+) (/[!-~]*) HTTP/1\.1", lines[0])
        if not match:
            self.problem("bad request line %r" % lines[0])
            raise Cut("bad request")
        headers = {}
        for line in lines[1:]:
            name, _, value = line.partition(":")
            if name.lower() in headers:
                self.problem("the header %s twice" % name)
            headers[name.lower()] = value.strip()
        if "expect" in headers or "transfer-encoding" in headers:
            self.problem("chunks or Expect: many printers cannot read this")
            raise Cut("bad request")
        if match.group(1) in ("POST", "PUT") and "content-length" not in headers:
            self.problem("no length")
            raise Cut("bad request")
        allowed = ["%s:%d" % (name, self.port) for name in self.names]
        if headers.get("host") not in allowed:
            self.problem("wrong Host header %s" % headers.get("host"))
        return Request(match.group(1), match.group(2), headers, stream, self)

    def handle(self, request):
        raise NotImplementedError

    def not_found(self, request):
        return {"error": "Not found"}


class Buffered:
    def __init__(self, connection, rest):
        self.connection, self.rest = connection, rest

    def recv(self, count):
        if self.rest:
            data, self.rest = self.rest[:count], self.rest[count:]
            return data
        return self.connection.recv(count)


class WebSocket:
    """The server's side of RFC 6455, for short text messages."""

    def __init__(self, mock, connection, path):
        self.mock, self.connection = mock, connection
        lines, self.rest = mock.read_head(connection, b"")
        headers = {line.partition(":")[0].lower(): line.partition(":")[2].strip() for line in lines[1:]}
        if lines[0] != "GET %s HTTP/1.1" % path or headers.get("upgrade", "").lower() != "websocket":
            mock.problem("bad WebSocket request %r" % lines[0])
            raise Cut("bad request")
        accept = hashlib.sha1((headers["sec-websocket-key"] + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").encode()).digest()
        connection.sendall(("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: %s\r\n\r\n"
                            % base64.b64encode(accept).decode()).encode())

    def take(self, count):
        while len(self.rest) < count:
            data = self.connection.recv(65536)
            if not data:
                raise Cut("WebSocket")
            self.rest += data
        data, self.rest = self.rest[:count], self.rest[count:]
        return data

    def receive(self):
        """The next text message. Answers a close and ends."""
        first, second = self.take(2)
        length = second & 0x7F
        if length == 126:
            length = struct.unpack(">H", self.take(2))[0]
        if not second & 0x80 or not first & 0x80 or length > 65535:
            self.mock.problem("a WebSocket message without a mask or in pieces")
            raise Cut("WebSocket")
        mask = self.take(4)
        data = bytes(byte ^ mask[i % 4] for i, byte in enumerate(self.take(length)))
        if first & 0x0F == 8:
            self.send(data, 8)
            raise Cut("closed")
        if first & 0x0F != 1:
            self.mock.problem("a WebSocket message that is not text")
        return data.decode()

    def send(self, data, kind=1):
        data = data.encode() if isinstance(data, str) else data if isinstance(data, bytes) else json.dumps(data).encode()
        size = bytes([len(data)]) if len(data) < 126 else b"\x7e" + struct.pack(">H", len(data))
        self.connection.sendall(bytes([0x80 | kind]) + size + data)
