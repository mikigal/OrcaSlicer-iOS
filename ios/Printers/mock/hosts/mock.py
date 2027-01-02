#!/usr/bin/env python3
"""A mock print host on this computer, for tests. Needs only Python 3.9 and, for a safe connection, the openssl command.

    python3 -B mock.py octoprint '{"key": "abc", "tls": true}'

Prints one line of JSON with its address, and ends when its input closes. Commands, one on each line, get one line as answer:

    record              what has arrived: requests, files with their SHA-256, started, and problems a strict host would have
    set {"full": true}  changes options
    renew               a new certificate

Options for all hosts are faults: "silent": "/path" never answers there, "cut": 100000 closes the connection after so many bytes
of an upload, "slow": 0.01 waits that long before each piece, "redirect": "http://other{target}", "holds": true keeps the
connection open after a refusal in the middle of an upload. The others are in the files of
the hosts.

    python3 -B mock.py octoprint '{"announce": "Workshop"}'

also announces the host with Bonjour under this name, as the real ones do, but on this Mac only. The app in the simulator finds
it then, and the first line has its address. Only octoprint, prusalink, moonraker, ultimaker and duet announce themselves.
"""
import json
import sys

from announce import Announcement
from boards import ESP3D, MKS, FlashAir
from creality import Creality
from duet import Duet
from elegoo import Elegoo
from flashforge import Flashforge
from moonraker import Moonraker
from octoprint import AstroBox, OctoPrint
from prusalink import PrusaLink
from repetier import Repetier
from ultimaker import UltiMaker

HOSTS = {"octoprint": OctoPrint, "astrobox": AstroBox, "prusalink": PrusaLink, "moonraker": Moonraker, "duet": Duet, "crealityprint": Creality,
         "elegoolink": Elegoo, "flashforge": Flashforge, "ultimaker": UltiMaker, "repetier": Repetier, "mks": MKS, "esp3d": ESP3D,
         "flashair": FlashAir}


def main():
    if len(sys.argv) not in (2, 3) or sys.argv[1] not in HOSTS:
        sys.exit(__doc__ + "\nHosts: " + " ".join(HOSTS))
    mock = HOSTS[sys.argv[1]](json.loads(sys.argv[2]) if len(sys.argv) == 3 else {})

    announcement = Announcement(sys.argv[1], mock.options["announce"], mock.port) if mock.options.get("announce") else None
    if announcement:
        mock.names.append(announcement.host)

    def answer(data):
        print(json.dumps(data), flush=True)

    def describe():
        answer({"port": mock.port, "ports": mock.ports, "fingerprint": mock.fingerprint,
                **({"address": "%s:%d" % (announcement.host, mock.port)} if announcement else {})})

    describe()
    try:
        for line in sys.stdin:
            command, _, data = line.strip().partition(" ")
            if command == "record":
                answer(mock.record())
            elif command == "set":
                mock.options.update(json.loads(data))
                answer({})
            elif command == "renew":
                mock.renew_certificate()
                describe()
            else:
                answer({"error": "unknown command"})
    except KeyboardInterrupt:
        pass
    finally:
        mock.close()


if __name__ == "__main__":
    main()
