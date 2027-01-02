"""UltiMaker 3 and S5. From the description of their API that each printer has at /docs/api, in the copy at
https://gist.github.com/SimonIT/ea672554e9d642b517202125b10d3b37.

An app asks for an ID and a key, and a person decides at the printer. Options for that:

    "person": "allows" or "refuses"   what the person does. Without it nobody comes, and the app waits.
    "after": 3                        they decide after the app has asked that often whether they have
    "forget": true                    the printer forgets all IDs, once
    "forgotten": "unknown"            what it says about an ID it does not know; "unauthorized" without this. The description does not
                                      tell what real printers say.
    "breaks": 2                       closes the connection instead of the next two answers to that question; true is always
    "restarts": 2                     the same with an answer 502
    "answer": "..."                   says this when an app asks for an ID
    "says": "..."                     says this when an app asks whether a person has decided

"user" and "password" are an ID and a key that the printer knows from before, and "approval" is what it says about them.
"""
import secrets

from prusalink import DigestLogin
from server import Cut, Mock, Reply


class UltiMaker(DigestLogin, Mock):
    realm = "Jedi-API"

    def __init__(self, options):
        self.access = {}  # by ID: key, how often the app has asked, and what the person has decided
        super().__init__(options)

    def unauthorized(self):
        return '{"message": "Authorization required."}'

    def password_of(self, user):
        access = self.access.get(user)
        if access:
            return access["key"] if access["decision"] == "authorized" else None
        return super().password_of(user)

    def takes(self, option):
        """Whether an option that counts down is still on."""
        with self.lock:
            left = self.options.get(option)
            if left and left is not True:
                self.options[option] = left - 1
            return bool(left)

    def check(self, user):
        if self.takes("breaks"):
            raise Cut("as asked")
        if self.takes("restarts"):
            raise Reply(502, "<html><body>Bad Gateway</body></html>", kind="text/html")
        if "says" in self.options:
            return self.options["says"]
        with self.lock:
            access = self.access.get(user)
            if access is None:
                known = user == self.options.get("user", "")
                return '{"message": "%s"}' % (self.options.get("approval", "authorized") if known else self.options.get("forgotten", "unauthorized"))
            access["asked"] += 1
            if access["decision"] == "unknown" and access["asked"] > self.options.get("after", 0):
                access["decision"] = {"allows": "authorized", "refuses": "unauthorized"}.get(self.options.get("person"), "unknown")
            return '{"message": "%s"}' % access["decision"]

    def handle(self, request):
        where = request.method + " " + request.path
        if self.options.pop("forget", False):
            self.access.clear()
        if where == "GET /api/v1/system/variant":
            raise Reply(200, '"%s"' % self.options.get("variant", "Ultimaker S5"))
        if where == "GET /api/v1/printer/status":
            raise Reply(200, '"idle"')
        if where == "POST /api/v1/auth/request":
            request.form({"application", "user"}, {"host_name", "exclusion_key"})
            if "answer" in self.options:
                raise Reply(200, self.options["answer"])
            user, key = secrets.token_hex(16), secrets.token_hex(32)
            self.access[user] = {"key": key, "asked": 0, "decision": "unknown"}
            raise Reply(200, {"id": user, "key": key})
        if request.method == "GET" and request.path.startswith("/api/v1/auth/check/"):
            raise Reply(200, self.check(request.path[len("/api/v1/auth/check/"):]))
        if where == "GET /api/v1/auth/verify":
            self.check_digest(request)
            raise Reply(200, '{"message": "ok"}')
        if where == "POST /api/v1/print_job":
            self.check_digest(request)
            file = request.multipart({"jobname"}, "file")
            if self.fault("busy"):
                raise Reply(405, '{"message": "Printer is busy"}')
            if request.fields["jobname"] != file["name"]:
                self.problem("two names")
            self.store(file["name"], file)
            self.started = file["name"]  # there is no way to send without printing
            raise Reply(201, '{"message": "Print job accepted", "uuid": "00000000-0000-0000-0000-000000000000"}')
