"""UltiMaker 3 and S5. From the description of their API that each printer has at /docs/api, in the copy at
https://gist.github.com/SimonIT/ea672554e9d642b517202125b10d3b37.
"""
from prusalink import DigestLogin
from server import Mock, Reply


class UltiMaker(DigestLogin, Mock):
    realm = "Jedi-API"

    def unauthorized(self):
        return '{"message": "Authorization required."}'

    def handle(self, request):
        where = request.method + " " + request.path
        if where == "GET /api/v1/system/variant":
            raise Reply(200, '"%s"' % self.options.get("variant", "Ultimaker S5"))
        if where == "GET /api/v1/printer/status":
            raise Reply(200, '"idle"')
        if where == "GET /api/v1/auth/check/" + self.options.get("user", ""):
            raise Reply(200, '{"message": "%s"}' % self.options.get("approval", "authorized"))
        if request.path.startswith("/api/v1/auth/check/"):
            raise Reply(200, '{"message": "unauthorized"}')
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
