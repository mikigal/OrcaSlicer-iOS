# Printers of Bambu Lab in the local network

`BambuPrinterService` connects to printers in LAN Only mode with Developer Mode on, without Bambu Lab's cloud and without its network plugin. The plugin's signatures are not used and not imitated: a printer that asks for them gives `.notAllowed`.

Bambu Lab has not published the protocol. This code follows upstream's sources where they show it, and community notes for the rest. **Nothing here has met a real printer yet.** The mock printer in `../mock` was written from the same sources, so passing tests mean that the client is careful, not that a printer agrees.

Tests: `ios/scripts/core/test-printers.sh`

## How it works

- Messages: MQTT 3.1.1 over TLS, port 8883. One connection per printer, shared by everybody in the app. Orders are never sent twice.
- Files: FTP with TLS from the first byte, port 990. A file is sent as `name.gcode.3mf.part` and renamed when the printer has confirmed it and its size is right. After a cancelled or broken transfer a new connection deletes what is left. If the network is gone for good, the piece stays there under the temporary name. A server that cannot rename gets the file under its own name, and then a broken piece may keep that name; it has no table of contents, so it cannot be printed.
- `Tunnel`: the file server may demand that the connection for the file takes up the TLS session of the first one. Network.framework does that only for the same port, so both connections go through one port on this device.
- Certificates: a person confirms the fingerprint once. Both connections check it before the access code is sent, also when the system takes up an earlier TLS session.

## What the sources say

Upstream: `src/slic3r/GUI/DeviceManager.cpp`, `src/slic3r/GUI/DeviceCore`, `src/slic3r/Utils/json_diff.cpp`. Notes: [OpenBambuAPI](https://github.com/Doridian/OpenBambuAPI), [ha-bambulab](https://github.com/greghesp/ha-bambulab), [bambulabs_api](https://github.com/BambuTools/bambulabs_api), [bambuddy](https://github.com/maziggy/bambuddy) and Bambu Lab's forum.

| Fact | Source |
| --- | --- |
| `pushall`, `get_version`, `pause`, `resume`, `stop` and their fields, quality 1 for orders | upstream |
| Complete states and changes (`msg` 0 and 1), how changes are merged | upstream |
| Names and packing of state, temperatures, stages, AMS and spool holders | upstream |
| Numbers of trays, `ams_mapping`, `ams_mapping2` | upstream |
| Error codes and their texts | upstream, `resources/hms` |
| Developer Mode opens MQTT and FTP to other programs, and needs LAN Only mode | Bambu Lab's blog |
| Ports, user `bblp`, access code as the password, topics, answers with `result` and `reason` | notes, several agree |
| The certificate is made out to the serial number | notes |
| Fields of `project_file` other than the mapping | notes, several agree; see below |
| File server of the X1 and P1: encrypted data connection, same TLS session | notes |
| Bit 29 of `fun` and "mqtt message verify failed" when Developer Mode is off | ha-bambulab and one log in the forum |
| Model from board and project number on older firmware | ha-bambulab |
| A chamber temperature of 5 means that there is no sensor | notes |

## To check on a real printer

1. `url`: `ftp:///name` is what most notes have. One says that the A1 and P1 want `file:///sdcard/name`.
2. Whether RNFR and RNTO work, and if not, that the file goes up under its own name.
3. TLS: that the data connection is accepted, at most TLS 1.2, and that both ports show the same certificate.
4. The confirmation after a file. The A1 and H2D are said to take long or to forget it. We wait two minutes and then call it a failure.
5. Whether a print that starts right after the file is accepted. One report says that a P1S needs some seconds.
6. Levelling, flow calibration and timelapse: each on and off. The notes spell `bed_leveling` in two ways, and newer models have `auto_bed_leveling` and `extrude_cali_flag` too, so all are sent. One note says that the H2 series wants numbers everywhere.
7. How a printer answers with Developer Mode off, and with a wrong code on the file server.
8. `ams_mapping` with slots that the print does not use, and with a spool holder next to an AMS.
9. What `gcode_file` says while one of our files is printed.
10. Printers with two nozzles: the filament has to be on the right side already. Nothing here assigns nozzles.
