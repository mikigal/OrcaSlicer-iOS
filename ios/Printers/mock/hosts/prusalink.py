"""PrusaLink. From its OpenAPI description, https://github.com/prusa3d/Prusa-Link-Web/blob/master/spec/openapi.yaml.

With "put": false it is an old version that only takes uploads as OctoPrint does. With "open" only uploads need a login.
"""
import hashlib
import re
import urllib.parse

from server import Mock, Reply


def digest(text, algorithm="md5"):
    return hashlib.new(algorithm, text.encode()).hexdigest()


class DigestLogin:
    """RFC 2617 and 7616, as strict as a server can be: each number only once, and the right path."""

    realm = "Printer API"

    def password_of(self, user):
        """None when nobody has this name."""
        return self.options.get("password") if user == self.options.get("user") else None

    def check_digest(self, request):
        algorithm = self.options.get("algorithm", "MD5")
        with self.lock:
            if not hasattr(self, "nonces"):
                self.nonces = {}
        header = request.header("Authorization") or ""
        if header.startswith("Digest "):
            values = {name: quoted or plain for name, quoted, plain in re.findall(r'(\w+)=(?:"((?:[^"\\]|\\.)*)"|([^\s,]+))', header)}
            used, password = self.nonces.get(values.get("nonce")), self.password_of(values.get("username"))
            if values.get("uri") != request.target:
                self.problem("the login is for %s and not for %s" % (values.get("uri"), request.target))
            if used is not None and self.fault("stale") and len(used) >= self.fault("stale"):
                used = None  # too old
            if used is not None and password is not None:
                hashing = algorithm.replace("-", "").lower()
                first = digest("%s:%s:%s" % (values["username"], self.realm, password), hashing)
                second = digest("%s:%s" % (request.method, request.target), hashing)
                expected = digest(":".join((first, values["nonce"], values["nc"], values["cnonce"], "auth", second)), hashing)
                if values["nc"] in used:
                    self.problem("a login used twice")
                elif expected == values["response"]:
                    used.add(values["nc"])
                    return
        with self.lock:
            nonce = digest("nonce %d" % len(self.nonces))
            self.nonces[nonce] = set()
        challenge = 'Digest realm="%s", qop="auth", nonce="%s", opaque="a,b=c", algorithm=%s' % (self.realm, nonce, algorithm)
        raise Reply(401, self.unauthorized(), {"WWW-Authenticate": challenge})


class PrusaLink(DigestLogin, Mock):
    def unauthorized(self):
        return {"code": "", "title": "401: Unauthorized", "text": "Invalid or no authentication provided.", "url": ""}

    def not_found(self, request):
        return {"code": "", "title": "404: Not Found", "text": "The requested page does not exist.", "url": ""}

    def handle(self, request):
        if self.options.get("open") and request.method == "GET":
            pass
        elif "key" in self.options:
            if request.header("X-Api-Key") != self.options["key"]:
                raise Reply(401, self.unauthorized())
        else:
            self.check_digest(request)
        put = self.options.get("put", True)
        if request.method == "GET" and request.path == "/api/version":
            raise Reply(200, {"api": "2.0.0", "server": "0.8.1", "nozzle_diameter": 0.4, "text": "PrusaLink 0.8.1", "hostname": "mk4",
                              "capabilities": {"upload-by-put": put}})
        if request.method == "GET" and request.path == "/api/v1/info" and put:
            raise Reply(200, {"nozzle_diameter": 0.4, "mmu": False, "serial": "CZPX0123X004XC00000", "hostname": "mk4"})
        if request.method == "GET" and request.path == "/api/v1/storage" and put:
            default = [{"name": "read only", "type": "SDCARD", "path": "/sdcard", "free_space": 10 ** 9, "available": True, "read_only": True},
                       {"name": "usb", "type": "USB", "path": "/usb", "free_space": 10 ** 9, "available": True, "read_only": False}]
            raise Reply(200, {"storage_list": self.options.get("storages", default)})
        if request.method == "PUT" and request.path.startswith("/api/v1/files/usb/") and put:
            if "content-length" not in request.headers or request.length == 0:
                self.problem("an upload without content")
            # Without these headers nothing is replaced or printed. Old versions took any value for a yes.
            if {request.header("Overwrite"), request.header("Print-After-Upload")} - {"?1", None}:
                self.problem("bad headers for the upload")
            if self.fault("full") == "early":
                raise Reply(507, {"code": "", "title": "507: Insufficient Storage", "text": "There is not enough free space.", "url": ""})
            if self.fault("busy"):
                raise Reply(409, {"code": "", "title": "409: Conflict", "text": "The printer is not ready to print.", "url": ""})
            file = request.hash_body()
            if self.fault("error"):
                raise Reply(500, {"code": "", "title": "500: Internal Server Error", "text": "Something is broken.", "url": ""})
            self.finish(urllib.parse.unquote(request.path[len("/api/v1/files/usb/"):]), file, request.header("Print-After-Upload") == "?1")
            raise Reply(201, "")
        if request.method == "POST" and request.path == "/api/files/local" and not put:
            file = request.multipart({"path", "print"}, "file")
            self.finish(file["name"], file, request.fields.get("print") == "true")
            raise Reply(201, {"done": True})

    def finish(self, name, file, prints):
        self.store(name, file)
        if prints:
            self.started = name
