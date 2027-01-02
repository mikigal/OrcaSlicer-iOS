@testable import BambuPrinters
import Foundation
import SlicerEngine
import Testing

/// What the messages of a printer mean, without a connection.
struct ReportTests {
    private func report(_ messages: String...) -> BambuReport {
        var report = BambuReport()
        for message in messages { _ = report.take(JSON(Data(message.utf8))!) }
        return report
    }

    private func state(_ messages: String...) -> PrinterState {
        var report = BambuReport()
        for message in messages { _ = report.take(JSON(Data(message.utf8))!) }
        return report.state(BambuErrorTexts(), serialNumber: nil)
    }

    private func activity(_ fields: String) -> PrinterState.Activity { state(#"{"print":{"command":"push_status","msg":0,\#(fields)}}"#).activity }

    /// Objects are merged, lists are replaced, and what is missing stays. As in upstream's `json_diff::restore_objects`.
    @Test func changesAreMergedIntoTheLastState() {
        let all = #"{"print":{"command":"push_status","msg":0,"gcode_state":"RUNNING","mc_percent":10,"layer_num":3,"total_layer_num":30,"nozzle_temper":219.5,"nozzle_target_temper":220,"ams":{"tray_exist_bits":"1","ams":[{"id":"0","tray":[{"id":"0","tray_type":"PLA","tray_color":"FF0000FF"}]}]}}}"#
        let change = #"{"print":{"command":"push_status","msg":1,"mc_percent":11,"ams":{"tray_now":"0"}}}"#
        let merged = report(all, change)
        #expect(merged.isComplete)
        let state = merged.state(BambuErrorTexts(), serialNumber: nil)
        #expect(state.activity == .printing && state.progress == 0.11 && state.layer == 3 && state.layerCount == 30)
        #expect(state.nozzle == .init(current: 219.5, target: 220))
        #expect(state.trays == [.init(id: 0, label: "A1", material: "PLA", color: "FF0000")])

        let list = #"{"print":{"command":"push_status","msg":1,"ams":{"ams":[{"id":"0","tray":[{"id":"0"}]}],"tray_exist_bits":"0"}}}"#
        #expect(report(all, change, list).state(BambuErrorTexts(), serialNumber: nil).trays == [.init(id: 0, label: "A1", material: nil, color: nil)])
        // A complete state forgets what it does not have.
        #expect(report(all, #"{"print":{"command":"push_status","msg":0,"gcode_state":"IDLE"}}"#).state(BambuErrorTexts(), serialNumber: nil).trays.isEmpty)
    }

    @Test func changesAloneAreNotAState() {
        #expect(!report(#"{"print":{"command":"push_status","msg":1,"gcode_state":"RUNNING"}}"#).isComplete)
        // Neither are answers and what belongs to other parts of the printer.
        #expect(report(#"{"print":{"command":"pause","result":"success"}}"#, #"{"system":{"command":"ledctrl"}}"#) == BambuReport())
    }

    @Test func activities() {
        #expect(activity(#""gcode_state":"IDLE""#) == .idle)
        #expect(activity(#""gcode_state":"PREPARE""#) == .preparing("Reading the file"))
        #expect(activity(#""gcode_state":"RUNNING","stg_cur":2,"layer_num":0"#) == .preparing("Heating the bed"))
        #expect(activity(#""gcode_state":"RUNNING","stg_cur":"13","layer_num":0"#) == .preparing("Homing"))
        // A change of filament in the middle of a print.
        #expect(activity(#""gcode_state":"RUNNING","stg_cur":4,"layer_num":5,"mc_percent":7"#) == .printing)
        #expect(activity(#""gcode_state":"RUNNING","stg_cur":255"#) == .printing)
        #expect(activity(#""gcode_state":"PAUSE","stg_cur":16"#) == .paused(nil))
        #expect(activity(#""gcode_state":"PAUSE","stg_cur":17"#) == .paused("The front cover of the toolhead has come off."))
        #expect(activity(#""gcode_state":"FINISH""#) == .finished)
        #expect(activity(#""gcode_state":"FAILED""#) == .failed("The print did not finish."))
        #expect(activity(#""gcode_state":"FAILED","print_error":50348044"#) == .failed("The print was stopped. [0300-400C]"))
        #expect(activity(#""gcode_state":"IDLE","print_error":83902467"#) == .failed("The printer cannot read the file. Send it again. [0500-4003]"))
        // Something that a later firmware may bring.
        #expect(activity(#""gcode_state":"DREAMING""#) == .idle)
    }

    /// The upper half of `ams_status`: 0 nothing, 1 a change of filament, 2 reading a spool, 3 the usual help.
    @Test func aChangeOfFilamentWithoutAPrint() {
        for before in [#""gcode_state":"IDLE""#, #""gcode_state":"FINISH""#, #""gcode_state":"FAILED""#, #""gcode_state":"IDLE","print_error":84033549"#] {
            let state = state(#"{"print":{"command":"push_status","msg":0,\#(before),"ams_status":259,"subtask_name":"cube","mc_percent":100,"total_layer_num":5,"layer_num":5}}"#)
            #expect(state.activity == .preparing("Changing filament") && !state.isFree)
            // The last print is over, so nothing of it is shown as if it went on.
            #expect(state.job == nil && state.progress == nil && state.layer == nil)
            #expect(state.controls.canMove == false && state.controls.extruding.isEmpty)
        }
        for other in [0, 3, 0x0204, 768, 0x0400] { #expect(activity(#""gcode_state":"IDLE","ams_status":\#(other)"#) == .idle) }
        // A print changes its filament by itself.
        #expect(activity(#""gcode_state":"RUNNING","ams_status":259,"layer_num":5,"mc_percent":7"#) == .printing)
        #expect(activity(#""gcode_state":"PAUSE","ams_status":259,"stg_cur":6"#) == .paused("The filament has run out."))
    }

    /// Field names and numbers as in a log of a real H2D in an issue of ha-bambulab.
    @Test func aPrinterWithTwoNozzles() {
        let state = state(#"{"print":{"command":"push_status","gcode_state":"RUNNING","stg_cur":0,"layer_num":1,"mc_remaining_time":"12","device":{"bed_temp":3604535,"ctc":{"info":{"temp":2621478}},"extruder":{"state":274,"info":[{"id":0,"temp":30},{"id":1,"temp":14418140}]}},"ams":{"tray_exist_bits":"10001","ams":[{"id":"0","info":"1003","tray":[{"id":"0","tray_type":"PLA","tray_info_idx":"GFS00","tray_color":"00000000"}]},{"id":"128","info":"1104","tray":[{"id":"0","tray_type":""}]}]},"vir_slot":[{"id":"254","tray_type":"PETG","tray_color":"112233FF"},{"id":"255","tray_type":""}]}}"#)
        #expect(state.nozzle == .init(current: 220, target: 220))
        #expect(state.bed == .init(current: 55, target: 55))
        #expect(state.chamber == .init(current: 38, target: 40))
        #expect(state.remaining == 720)
        #expect(state.trays == [
            .init(id: 0, label: "A1", material: "PLA-S", color: nil),
            .init(id: 128, label: "HT-A", material: "?", color: nil),
            .init(id: 254, label: "External left", material: "PETG", color: "112233"),
            .init(id: 255, label: "External right", material: nil, color: nil),
        ])
    }

    /// The left nozzle is the first for people and number 1 for the printer. An AMS says in the third digit from the right which
    /// one it feeds, and holder 255 belongs to the right one, number 0. The numbers of the units are from a real H2D.
    @Test func whichSpoolsFeedWhichNozzle() {
        func units(_ model: String, _ infos: String...) -> [PrinterState.FilamentUnit] {
            let units = infos.enumerated().map { #"{"id":"\#($0 == 2 ? 128 : $0)","info":"\#($1)","humidity":"5","humidity_raw":"\#(($0 + 1) * 10)","tray":[{"id":"0"},{"id":"1"}]}"# }
            return state(#"{"info":{"command":"get_version","module":[{"name":"ota","product_name":"\#(model)"}]}}"#,
                         #"{"print":{"command":"push_status","msg":0,"ams":{"ams":[\#(units.joined(separator: ","))]},"vir_slot":[{"id":"254"},{"id":"255"}]}}"#).units
        }
        #expect(units("Bambu Lab H2D", "2103", "2003", "2E04") == [
            .init(id: 0, label: "AMS-A", trays: [0, 1], humidity: 0.1, nozzle: 0),
            .init(id: 1, label: "AMS-B", trays: [4, 5], humidity: 0.2, nozzle: 1),
            // 14: any of them.
            .init(id: 128, label: "AMS HT-A", trays: [128, 128], humidity: 0.3, nozzle: nil),
            .init(id: 254, label: "External left", trays: [254], nozzle: 0),
            .init(id: 255, label: "External right", trays: [255], nozzle: 1),
        ])
        // With one nozzle there is nothing to say, and nothing that is not known.
        #expect(units("Bambu Lab P2S", "1003").map(\.nozzle) == [nil, nil, nil] && units("Bambu Lab Z9", "2103").map(\.nozzle) == [nil, nil, nil])
        // An AMS lite cannot measure its air, and older ones have only a level.
        #expect(units("Bambu Lab A1", "1002").first?.humidity == nil)
        let old = #"{"print":{"command":"push_status","msg":0,"ams":{"ams":[{"id":"1","humidity":"4","tray":[{"id":"3"}]}]},"vt_tray":{"id":"255","tray_type":"ABS"}}}"#
        #expect(state(old).units == [.init(id: 1, label: "AMS-B", trays: [7]), .init(id: 255, label: "External", trays: [255])])
        for wrong in ["-1", "0", "101"] { #expect(state(old.replacing(#""humidity":"4""#, with: #""humidity_raw":"\#(wrong)""#)).units.first?.humidity == nil) }
    }

    @Test func whatIsOnASpool() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).json")
        try Data(#"{"texts":{},"models":{},"filaments":{"GFA00":"Bambu PLA Basic"}}"#.utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let texts = BambuErrorTexts(contentsOf: file)
        func tray(_ fields: String, _ more: String = #""home_flag":128"#) -> PrinterState.Tray? {
            report(#"{"print":{"command":"push_status","msg":0,\#(more),"ams":{"ams":[{"id":"0","tray":[{"id":"0","tray_type":"PLA","tray_color":"FF0000FF",\#(fields)}]}]}}}"#)
                .state(texts, serialNumber: nil).trays.first
        }
        let chip = #""tray_info_idx":"GFA00","tag_uid":"A1B2C3D400000100","remain":62"#
        #expect(tray(chip) == .init(id: 0, label: "A1", material: "PLA", product: "Bambu PLA Basic", color: "FF0000", remaining: 0.62))
        // Somebody's own, and the name for any PLA.
        for other in ["P8d19ba6", "GFL99"] { #expect(tray(#""tray_info_idx":"\#(other)""#)?.product == nil) }
        // Without a chip the printer does not count, whatever it says.
        #expect(tray(#""tray_info_idx":"GFA00","tag_uid":"0000000000000000","remain":62"#)?.remaining == nil)
        #expect(tray(chip.replacing("62", with: "-1"))?.remaining == nil && tray(chip.replacing("62", with: "0"))?.remaining == 0)
        // A person has to allow it: bit 7 here, bit 17 in the newer field, and some have a field of its own.
        #expect(tray(chip, #""home_flag":0"#)?.remaining == nil)
        #expect(tray(chip, #""cfg":"20000","fun":"0","aux":"0","stat":"0""#)?.remaining == 0.62 && tray(chip, #""cfg":"0","fun":"0","aux":"0","stat":"0","home_flag":128"#)?.remaining == nil)
    }

    @Test func aChamberWithoutASensorHasNoTemperature() {
        #expect(state(#"{"print":{"command":"push_status","msg":0,"chamber_temper":5}}"#).chamber == nil)
        #expect(state(#"{"print":{"command":"push_status","msg":0,"chamber_temper":38.5}}"#).chamber == .init(current: 38.5, target: 0))
    }

    @Test func signedOrders() {
        #expect(report(#"{"print":{"command":"push_status","msg":0,"fun":"3EC1AFFF9CFF"}}"#).needsSignedOrders)
        #expect(!report(#"{"print":{"command":"push_status","msg":0,"fun":"3EC18FFF9CFF"}}"#).needsSignedOrders)
        #expect(!report(#"{"print":{"command":"push_status","msg":0}}"#).needsSignedOrders)
    }

    @Test(arguments: [("AP05", "", "Bambu Lab X1 Carbon"), ("AP02", "", "Bambu Lab X1E"), ("AP04", "C11", "Bambu Lab P1P"), ("AP05", "N1", "Bambu Lab A1 mini"), ("AP05", "N2S", "Bambu Lab A1")])
    func olderFirmwareDoesNotSayTheModel(board: String, project: String, model: String) {
        let message = #"{"info":{"command":"get_version","module":[{"name":"ota","sw_ver":"01.04.00.00","sn":"X"},{"name":"mc","hw_ver":"MC07"},{"name":"ap","hw_ver":"\#(board)","project_name":"\#(project)"}]}}"#
        #expect(report(message).identity == PrinterIdentity(model: model, serialNumber: "X", firmware: "01.04.00.00"))
    }

    /// The pairs of upstream's `get_ams_mapping_result`.
    @Test func traysInOrders() {
        var options = PrintOptions()
        options.trays = [0, 7, nil, 255, 254, 129, 25]
        let order = BambuOrder.print(BambuFileName("x"), options)
        #expect(order["ams_mapping"] == [0, 7, -1, -1, -1, 129, 25])
        #expect(order["ams_mapping2"] == [
            ["ams_id": 0, "slot_id": 0], ["ams_id": 1, "slot_id": 3], ["ams_id": 255, "slot_id": 255], ["ams_id": 255, "slot_id": 0],
            ["ams_id": 254, "slot_id": 0], ["ams_id": 129, "slot_id": 0], ["ams_id": 16, "slot_id": 1],
        ])
        #expect(order["use_ams"] == true)
        options.trays = [255]
        #expect(BambuOrder.print(BambuFileName("x"), options)["use_ams"] == false)
        options.trays = []
        #expect(BambuOrder.print(BambuFileName("x"), options)["ams_mapping"] == [-1])
    }

    @Test(arguments: [
        ("Benchy", "Benchy", "Benchy.gcode.3mf"), ("Benchy.gcode.3mf", "Benchy", "Benchy.gcode.3mf"), ("Łódź 1:2", "Łódź 1:2", "Lodz_1_2.gcode.3mf"),
        ("../../etc", "../../etc", "_.._etc.gcode.3mf"), ("🦊", "🦊", "print.gcode.3mf"), ("", "Print", "print.gcode.3mf"), ("a\r\nDELE b", "aDELE b", "aDELE_b.gcode.3mf"),
    ])
    func fileNames(name: String, title: String, file: String) {
        #expect(BambuFileName(name).title == title)
        #expect(BambuFileName(name).file == file)
    }

    @Test func addresses() {
        func target(_ address: String) -> BambuTarget {
            BambuTarget(Printer(name: "", link: .bambuLAN, address: address, serialNumber: " 01p00a ", certificate: nil), PrinterSecret(""), BambuPorts(), BambuLimits())
        }
        #expect("\(target("192.168.1.5").endpoint(990))" == "192.168.1.5:990")
        #expect(target("printer.local:1234").ports == BambuPorts(messages: 1234))
        #expect("\(target("[fe80::1]:1234").host)" == "fe80::1" && target("[fe80::1]:1234").ports.messages == 1234)
        #expect("\(target("fe80::1").host)" == "fe80::1" && target("fe80::1").ports.messages == 8883)
        #expect(target("x").serialNumber == "01P00A")
    }

    @Test func errorTexts() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).json")
        try Data(#"{"texts":{"03008003":"Spaghetti.","0300400C":"Canceled.","0300400D":"Too hot"},"models":{"094":{"03008003":"Spaghetti on the H2D."}}}"#.utf8).write(to: url)
        let texts = BambuErrorTexts(contentsOf: url)
        #expect(texts.text(for: 0x03008003, serialNumber: "00M1") == "Spaghetti. [0300-8003]")
        #expect(texts.text(for: 0x03008003, serialNumber: "0941") == "Spaghetti on the H2D. [0300-8003]")
        #expect(texts.text(for: 0x0300400C, serialNumber: nil) == "Canceled. [0300-400C]")
        // The app would not find its translation with the number.
        #expect(texts.text(for: 0x0300400D, serialNumber: nil) == "Too hot")
        #expect(texts.text(for: 0x0C008001, serialNumber: nil).contains("0C00-8001"))
    }

    /// What printer_errors.py makes of upstream's files. test-printers.sh runs it first.
    @Test func upstreamsErrorTexts() throws {
        let file = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../build/Generated/Printers/bambu-errors.json").standardized
        try #require(FileManager.default.fileExists(atPath: file.path), "Run ios/scripts/core/printer_errors.py first.")
        let texts = BambuErrorTexts(contentsOf: file)
        #expect(texts.text(for: 0x0300400C, serialNumber: "00M") == "The task was canceled. [0300-400C]")
        #expect(texts.text(for: 0x0502400D, serialNumber: "01P") == "Failed to start a new task: filament loading/unloading not completed. [0502-400D]")
        #expect(texts.text(for: 0x03008003, serialNumber: nil).hasPrefix("Spaghetti defects were detected"))
        // A right and a left spool holder exist only on printers with two nozzles.
        #expect(texts.text(for: 0x07FF8011, serialNumber: "094") != texts.text(for: 0x07FF8011, serialNumber: "22E"))
    }

    // MARK: JSON and packets

    @Test func damagedLettersDoNotLoseAMessage() {
        let data = Data(#"{"print":{"subtask_name":"Zab"#.utf8) + [0xC5] + Data(#""}}"#.utf8)
        #expect(JSON(data)?["print"]?["subtask_name"]?.text?.hasPrefix("Zab") == true)
        #expect(JSON(Data("nonsense".utf8)) == nil)
    }

    @Test func numbersAndTruthStayWhatTheyAre() {
        #expect(String(decoding: JSON(Data(#"{"a":1,"b":true,"c":1.5,"d":"1","e":null,"f":[0,false]}"#.utf8))!.data, as: UTF8.self) == #"{"a":1,"b":true,"c":1.5,"d":"1","e":null,"f":[0,false]}"#)
    }

    /// The bytes are from the examples in the standard.
    @Test func packets() throws {
        #expect(MQTTPacket.subscribe(to: "a/b") == Data([0x82, 8, 0, 1, 0, 3, 0x61, 0x2F, 0x62, 0]))
        #expect(MQTTPacket.publish(Data([9]), to: "a/b", number: 10) == Data([0x32, 8, 0, 3, 0x61, 0x2F, 0x62, 0, 10, 9]))
        #expect(MQTTPacket.publish(Data(count: 321 - 5), to: "a/b", number: nil).prefix(3) == Data([0x30, 193, 2]))

        // In single bytes, and with more than one packet in a piece.
        let bytes = MQTTPacket.publish(Data("hello".utf8), to: "a/b", number: 7) + [0x40, 2, 0, 7, 0xD0, 0, 0x20, 2, 0, 5, 0x90, 3, 0, 1, 0x80]
        let expected: [MQTTPacket] = [.message(topic: "a/b", payload: Data("hello".utf8), confirm: 7), .messageConfirmed(7), .pong, .connectAnswer(5), .subscribed(false)]
        for size in [1, 3, bytes.count] {
            var reader = MQTTReader(), packets: [MQTTPacket] = [], rest = bytes
            while !rest.isEmpty {
                reader.add(rest.prefix(size))
                rest = Data(rest.dropFirst(size))
                while let packet = try reader.next() { packets.append(packet) }
            }
            #expect(packets == expected)
        }
    }

    @Test(arguments: [[0x30, 0xFF, 0xFF, 0xFF, 0xFF, 1], [0x30, 0xFF, 0xFF, 0xFF, 0x7F], [0x30, 1, 0], [0x30, 2, 0, 5], [0x20, 1, 0], [0x10, 0], [0x36, 4, 0, 0, 0, 1]] as [[UInt8]])
    func damagedPacketsAreRefused(bytes: [UInt8]) {
        var reader = MQTTReader()
        reader.add(Data(bytes))
        #expect(throws: MQTTReader.Malformed.self) { try reader.next() }
    }
}
