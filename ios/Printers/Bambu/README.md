# Printers of Bambu Lab in the local network

`BambuPrinterService` connects to printers in LAN Only mode with Developer Mode on, without Bambu Lab's cloud and without its network plugin. The plugin's signatures are not used and not imitated: a printer that asks for them gives `.notAllowed`.

Bambu Lab has not published the protocol. This code follows upstream's sources where they show it, and community notes for the rest. **One real P1S has been connected so far** (2027-01-02, see `ios/docs/status/app.md`): it told its state, temperatures and trays, and refused the first print. No order by hand has reached a real printer yet. The mock printer in `../mock` was written from the same sources, so passing tests mean that the client is careful, not that a printer agrees.

Tests: `ios/scripts/core/test-printers.sh`

## How it works

- Messages: MQTT 3.1.1 over TLS, port 8883. One connection per printer, shared by everybody in the app. Orders are never sent twice.
- Files: FTP with TLS from the first byte, port 990. A file is sent as `name.gcode.3mf.part` and renamed when the printer has confirmed it and its size is right. After a cancelled or broken transfer a new connection deletes what is left. If the network is gone for good, the piece stays there under the temporary name. A server that cannot rename gets the file under its own name, and then a broken piece may keep that name; it has no table of contents, so it cannot be printed.
- `Tunnel`: the file server may demand that the connection for the file takes up the TLS session of the first one. Network.framework does that only for the same port, so both connections go through one port on this device.
- A print starts only when no other one is there and no filament is being changed (`ams_status`), as in upstream. Both are looked at before the file is sent and once more right before the order. A printer can confirm the order and refuse the print a moment later with an error in its state, so that is waited for.
- Errors: upstream's text with the number behind it, like "… not completed. [0502-400D]". Texts without a full stop, about 1 in 20, come without the number, because the app finds the translation of a text with something behind it only when it ends like a sentence.
- Camera: `BambuPrinterService.camera(of:secret:)`, described below.
- Certificates: a person confirms the fingerprint once. Every connection checks it before the access code is sent, also when the system takes up an earlier TLS session.

## The live picture

`BambuCamera` asks the printer over MQTT where its picture comes from and then connects to one of two ports, for as long as somebody watches. Both give the app the same thing: single decoded pictures, of which a slow listener gets only the newest.

- A1 and P1 (`JPEGStream`): TLS on port 6000, a login of 80 bytes with `bblp` and the access code, then JPEGs, each after 16 bytes with its length.
- X1 and newer (`RTSPStream`): RTSP over TLS on port 322, path `/streaming/live/1`, login with Digest (MD5 or SHA-256) or Basic, H.264 in the same connection. Only standards are used here: RFC 2326, 2617, 7616, 3550, 4566 and 6184. VideoToolbox decodes. After a lost packet the last good picture stays until one comes that needs no others.

Bambu Lab's network plugin, its cloud and its relay are not used and not imitated. Without LAN Only mode and Developer Mode, or with the live view switched off at the printer, there is no picture, only the reason. A printer that offers its video without encryption gets no connection, and no answer of a printer can lead the app to another address. Lengths, sizes of pictures and what waits in memory have limits.

`../mock/bambu_camera.py` is both cameras, with faults to switch on. `../mock/make_pictures.swift` draws and encodes what they show. ffmpeg, which shares no code with this client, logs in to the mock in all four ways it offers and shows the right pictures.

## By hand

`BambuConnection.perform` moves the printer and sets its heaters, fans, light and speed. `PrinterState.controls` says what of it is possible at the moment. Both ask the same rules in `BambuControls`, so what is not offered is not sent either.

**From the tap to the order.** The printer gets a `PINGREQ` first. When its answer is here, so is everything it has said before, and the order is made for that state; nothing is waited for in between. What the state does not allow fails with `.notAllowed` and the reason, and nothing is sent. What is left is the time in which the order is on its way, and there only the printer itself can refuse.

**After the order.** It counts as taken when the printer confirms it, or when the next state shows what was wanted and the one before did not; a move shows nothing, so for it only the answer counts. Without an answer the connection is cut with a reset, not closed, so that the order cannot arrive minutes later out of some buffer. It is never sent again. Only one order that moves something is on its way at a time.

**The rules.**

- A model that upstream does not know, a state that is not complete, an update of the firmware, a laser or cutter in place of the nozzle, no Developer Mode: nothing at all. After a break of the connection the old state is thrown away, so there are no controls until a new one came.
- Temperatures go up to the limits of upstream's `resources/printers`, and the printer can lower them but not raise them. The bed of an X1 goes to 110 °C where the mains have 220 V, and where the printer does not say what they have. Numbers that are negative, too large or no numbers are refused, not cut down.
- The chamber: 0 or 40 °C and more, because the printer turns the heater off below. Only the X1E, X2D and H2 can heat it, and all but the X1E only while their air is in the heating mode. Upstream asks the person whether it may change the mode; here the person does it at the printer.
- Homing, moving and filament only while the printer rests: not while it prints, prepares or is paused, in no stage such as homing or calibrating, not while the AMS or a change of the nozzle is at work. Upstream allows moving while a print is paused. Here it is refused, because the hot nozzle stands close above the part and the print goes on from where it was left.
- An axis moves only when the printer says that it is homed, and the person is told to home first. Nothing homes by itself. Upstream offers homing instead of moving X or Y, but moves Z first and asks afterwards, and it takes a printer that does not say anything for homed.
- One order moves X and Y by 50 mm at most, Z and filament by 10 mm. Newer models know only 1 and 10 mm.
- Filament needs 170 °C, as in upstream, and what counts is how warm the nozzle is, not how warm it shall get.
- Fans that the printer sets itself in the current mode of its air are left out. The second fan beside the plate of the P2S and X2D has no name in the app's protocol and cannot be set.
- The speed can be set during a print only.

**Up is more Z.** With more Z the nozzle is farther from the plate on every model: the plate of an X1 or P1 goes down, the head of an A1 goes up. Upstream's buttons say where the moving part goes, and its `command_axis_control` turns the sign of Y and Z around for models like the A1. The coordinates that reach the printer are the same as here; the tests compare them.

**Two nozzles.** The app counts from the left, the printer calls the right one 0 and the left one 1 (`physical_extruder_map`). The temperature can be set for both, because the order names the nozzle. The one for filament has a number too, but upstream only ever puts the nozzle in use there, so only that one is offered. While the printer does not say which one it is, neither is.

**Old and new commands.** Firmware with the fields `cfg`, `fun`, `aux` and `stat` takes commands of its own instead of G-code: for fans and filament always, for homing, moving and the bed when bits 32, 38 and 39 of `fun` say so. All others get G-code, letter by letter as upstream sends it.

`../mock/bambu_machine.py` is a machine with heaters, axes and filament for six models. It takes each order only in the form of its model and writes down what would have done damage: moving before homing or in a print, cold filament.

## What the sources say

Upstream: `src/slic3r/GUI/DeviceManager.cpp`, `src/slic3r/GUI/DeviceCore`, `src/slic3r/Utils/json_diff.cpp`. Notes: [OpenBambuAPI](https://github.com/Doridian/OpenBambuAPI), [ha-bambulab](https://github.com/greghesp/ha-bambulab), [bambulabs_api](https://github.com/BambuTools/bambulabs_api), [bambuddy](https://github.com/maziggy/bambuddy) and Bambu Lab's forum.

| Fact | Source |
| --- | --- |
| `pushall`, `get_version`, `pause`, `resume`, `stop` and their fields, quality 1 for orders | upstream |
| Complete states and changes (`msg` 0 and 1), how changes are merged | upstream |
| Names and packing of state, temperatures, stages, AMS and spool holders | upstream |
| Numbers of trays, `ams_mapping`, `ams_mapping2` | upstream |
| Error codes and their texts | upstream, `resources/hms` |
| `ams_status`: the upper half is 1 while filament is changed, and then no print starts | upstream, `_parse_ams_status` and `SelectMachine.cpp` |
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
| Orders by hand: names, fields and G-code; which ones instead of G-code; 1 and 10 mm | upstream, `DevAxisCtrl.cpp`, `DevFan.cpp`, `DevLampCtrl.cpp`, `DevChamberCtrl.cpp`, `DeviceManager.cpp`, `BBLPrinterAgent.cpp` |
| Limits of nozzle, bed and chamber, which fans there are | upstream, `resources/printers`; a test compares |
| 110 °C for the bed of an X1 at 220 V, and which bit says so | upstream, `get_bed_temperature_limit` |
| 170 °C for filament, in the nozzle in use | upstream, `StatusPanel.cpp` |
| The chamber: off below 40 °C, `errno` -2 with soft filament and -4 for too low, mode 1 heats | upstream, `DevChamberCtrl.cpp` and `DeviceManager.cpp` |
| `home_flag`: bits 0 to 2 for the homed axes | upstream, `is_axis_at_home` |
| Modes of the air and the fans that are free or off in each | upstream, `DevFan.cpp`; samples of ha-bambulab |
| Numbers of the nozzles, 0 right and 1 left, and the state of both | upstream, `DevExtruderSystem.cpp` and `physical_extruder_map` in the profiles |
| Which nozzle an AMS feeds, percent of humidity, names of filaments | upstream, `DevFilaSystem.cpp` and `bambu_filament_ids.json` |
| What is left on a spool: only with the chip of Bambu Lab, and when it is turned on | upstream, `AMSItem.cpp` |
| The stage of a stopped print stays there; stage 0 after turning on | ha-bambulab |
| Answers to orders by hand look like the others | OpenBambuAPI, for G-code, speed and light; nobody has it for the newer commands |
| HMS 0500-0500-0001-0007 when an order without a signature is dropped | bambuddy |
| How the RTSP server logs in, packs and describes its video | nobody has written it down; the standards |

## To check on a real printer

Seen so far, on one P1S on 2027-01-02: the connection, the state, the temperatures and the four trays of an AMS are right, and it takes a file and the order to print it. It then refused the print because "filament loading/unloading not completed". Why is not known, nor whether `ams_status` said so at that moment. No print has started yet.

1. `url`: `ftp:///name` is what most notes have. One says that the A1 and P1 want `file:///sdcard/name`.
2. Whether RNFR and RNTO work, and if not, that the file goes up under its own name.
3. TLS: that the data connection is accepted, at most TLS 1.2, and that both ports show the same certificate.
4. The confirmation after a file. The A1 and H2D are said to take long or to forget it. We wait two minutes and then call it a failure.
5. Whether a print that starts right after the file is accepted. One report says that a P1S needs some seconds.
6. Levelling, flow calibration and timelapse: each on and off. The notes spell `bed_leveling` in two ways, and newer models have `auto_bed_leveling` and `extrude_cali_flag` too, so all are sent. One note says that the H2 series wants numbers everywhere.
7. How a printer answers with Developer Mode off, and with a wrong code on the file server.
8. `ams_mapping` with slots that the print does not use, and with a spool holder next to an AMS.
9. What `gcode_file` says while one of our files is printed.
   - Whether `ams_status` goes back to 0 or 3 after every change of filament. If it stays at 1, no print can start until it changes, which is so in upstream too.
10. Printers with two nozzles: the filament has to be on the right side already. Nothing here assigns nozzles.
11. Camera: one printer with port 6000 and one with port 322. That a picture comes at all, its size, how many a second, and how long the first one takes.
12. Whether the ports of the camera show the same certificate as the port for messages. If not, the app says that it is another one, and a second fingerprint has to be kept for the camera.
13. What `ipcam` says: on an A1 or P1 with the live view off, on an X1 and H2 with it on and off, and whether turning it on at the printer is noticed at once.
14. What happens with a second viewer, for example Bambu Studio, and after leaving and coming back quickly.
15. Whether the RTSP server closes the video after a minute although it gets `OPTIONS` twice in this time, and whether the P2S breaks off after some seconds, as bambuddy reports for other programs.
16. How often the video has a picture that needs no others. Until one comes there is nothing to show, and after 20 seconds the app connects again.

### Orders by hand

For the first time with a person beside the printer who can switch it off, and with nothing on the plate. In this order nothing can break; stop at the first step that does something else than expected.

1. Only look. Nozzles, fans, light and speed in the app are those on the printer's screen, each after a change at the printer. On an H2 or X2D the left nozzle is the left one. Spools, what is left on them and the humidity too.
2. Light off and on. On an H2 both parts. This shows that orders arrive and are confirmed.
3. With Developer Mode off: the light says that the mode has to be turned on.
4. Each fan to 50 % and off again. That the right one turns. On a P2S, X2D or H2, which ones are offered in each mode of the air.
5. Bed to 35 °C and off, then the nozzle to 50 °C and off. On printers with two nozzles the left one first, and that only this one gets warm.
6. Homing. During it, moving is not offered, and afterwards it is. That `home_flag` gets its three bits, and what they say after turning the printer on, after a print and after the motors were switched off.
7. Before homing, after turning the printer on: moving is refused with the sentence about homing.
8. Z by +1 mm, with the head in the middle: the gap between nozzle and plate has to grow. Then +10, then −1. Only after that X and Y by 10 mm, and 50 mm last.
9. With the nozzle at 220 °C and filament loaded: push 10 mm, pull 10 mm. While it is still cold, it is refused. With two nozzles only the one in use, and after a change at the printer the other one.
10. A small print: moving, homing and filament are refused while it heats, prints and is paused. Speed during the print, and back to standard.
11. The chamber of an X1E, X2D or H2 to 45 °C and off, without PLA or PETG in the printer. Then with PLA: the sentence about soft filament.
12. Turn off the Wi-Fi of the phone in the moment after a tap on a fan. The app says that the printer did not confirm, and the order does not arrive later.
13. How each of the newer commands is answered (`set_nozzle_temp`, `set_bed_temp`, `set_fan`, `back_to_center`, `xyz_ctrl`, `set_extrusion_length`). If not at all, moves end with "The printer did not confirm" although they were carried out.
