# Printers of Bambu Lab in the local network

`BambuPrinterService` connects to printers in LAN Only mode with Developer Mode on, without Bambu Lab's cloud and without its network plugin. The plugin's signatures are not used and not imitated: a printer that asks for them gives `.notAllowed`.

Bambu Lab has not published the protocol. This code follows upstream's sources where they show it, and community notes for the rest. **Nothing here has met a real printer yet.** The mock printer in `../mock` was written from the same sources, so passing tests mean that the client is careful, not that a printer agrees.

Tests: `ios/scripts/core/test-printers.sh`

## How it works

- Messages: MQTT 3.1.1 over TLS, port 8883. One connection per printer, shared by everybody in the app. Orders are never sent twice.
- Files: FTP with TLS from the first byte, port 990. A file is sent as `name.gcode.3mf.part` and renamed when the printer has confirmed it and its size is right. After a cancelled or broken transfer a new connection deletes what is left. If the network is gone for good, the piece stays there under the temporary name. A server that cannot rename gets the file under its own name, and then a broken piece may keep that name; it has no table of contents, so it cannot be printed.
- `Tunnel`: the file server may demand that the connection for the file takes up the TLS session of the first one. Network.framework does that only for the same port, so both connections go through one port on this device.
- Camera: `BambuPrinterService.camera(of:secret:)`, described below.
- Certificates: a person confirms the fingerprint once. Every connection checks it before the access code is sent, also when the system takes up an earlier TLS session.

## The live picture

`BambuCamera` asks the printer over MQTT where its picture comes from and then connects to one of two ports, for as long as somebody watches. Both give the app the same thing: single decoded pictures, of which a slow listener gets only the newest.

- A1 and P1 (`JPEGStream`): TLS on port 6000, a login of 80 bytes with `bblp` and the access code, then JPEGs, each after 16 bytes with its length.
- X1 and newer (`RTSPStream`): RTSP over TLS on port 322, path `/streaming/live/1`, login with Digest (MD5 or SHA-256) or Basic, H.264 in the same connection. Only standards are used here: RFC 2326, 2617, 7616, 3550, 4566 and 6184. VideoToolbox decodes. After a lost packet the last good picture stays until one comes that needs no others.

Bambu Lab's network plugin, its cloud and its relay are not used and not imitated. Without LAN Only mode and Developer Mode, or with the live view switched off at the printer, there is no picture, only the reason. A printer that offers its video without encryption gets no connection, and no answer of a printer can lead the app to another address. Lengths, sizes of pictures and what waits in memory have limits.

`../mock/bambu_camera.py` is both cameras, with faults to switch on. `../mock/make_pictures.swift` draws and encodes what they show. ffmpeg, which shares no code with this client, logs in to the mock in all four ways it offers and shows the right pictures.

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
| `ipcam.rtsp_url` ("disable" when it is off), `ipcam.liveview.local`, `ipcam.ipcam_dev`, and that the address wins | upstream, `DeviceManager.cpp` |
| Ports 6000 and the path `/streaming/live/1`, user `bblp` | upstream, `MediaPlayCtrl.cpp` |
| A1, A1 mini, A2L, P1P and P1S have the JPEG camera | upstream, `liveview` in `resources/printers`; ha-bambulab agrees |
| Login and header of the JPEG camera, port 322 | OpenBambuAPI `video.md`; ha-bambulab and bambuddy agree |
| A wrong code on port 6000 only ends the connection | ha-bambulab |
| The P2S does not answer to TLS 1.3, so every connection offers 1.2 only | ha-bambulab |
| Room for one viewer at a time | bambuddy and Bambu Lab's forum |
| How the RTSP server logs in, packs and describes its video | nobody has written it down; the standards |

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
11. Camera: one printer with port 6000 and one with port 322. That a picture comes at all, its size, how many a second, and how long the first one takes.
12. Whether the ports of the camera show the same certificate as the port for messages. If not, the app says that it is another one, and a second fingerprint has to be kept for the camera.
13. What `ipcam` says: on an A1 or P1 with the live view off, on an X1 and H2 with it on and off, and whether turning it on at the printer is noticed at once.
14. What happens with a second viewer, for example Bambu Studio, and after leaving and coming back quickly.
15. Whether the RTSP server closes the video after a minute although it gets `OPTIONS` twice in this time, and whether the P2S breaks off after some seconds, as bambuddy reports for other programs.
16. How often the video has a picture that needs no others. Until one comes there is nothing to show, and after 20 seconds the app connects again.
