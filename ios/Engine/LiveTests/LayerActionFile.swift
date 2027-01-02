import Foundation

/// A 3MF project for `checkLayerActionRules` with what the desktop app writes about two plates, and nothing else.
enum LayerActionFile {
    static func write(to url: URL) throws {
        let layers = """
            <?xml version="1.0" encoding="utf-8"?>
            <custom_gcodes_per_layer>
            <plate>
            <plate_info id="1"/>
            <layer top_z="6" type="1" extruder="1" color="" extra="Put in the &quot;magnet&quot; &amp; wait" gcode="M400 U1"/>
            <layer top_z="10" type="2" extruder="2" color="#FF0000" extra="" gcode="tool_change"/>
            <layer top_z="12.4" type="4" extruder="1" color="" extra="M117 half &lt;way&gt;&#10;M300" gcode="M117"/>
            <layer top_z="25" type="1" extruder="1" color="" extra="" gcode="M400 U1"/>
            <mode value="MultiAsSingle"/>
            </plate>
            </custom_gcodes_per_layer>
            """
        let plates = (1...2).map { "<plate><metadata key=\"plater_id\" value=\"\($0)\"/><metadata key=\"plater_name\" value=\"\"/></plate>" }.joined()
        try zip([
            ("[Content_Types].xml", "<?xml version=\"1.0\" encoding=\"UTF-8\"?><Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\"/>"),
            ("Metadata/model_settings.config", "<?xml version=\"1.0\" encoding=\"UTF-8\"?><config>\(plates)</config>"),
            ("Metadata/custom_gcode_per_layer.xml", layers),
        ]).write(to: url)
    }

    /// Without compression.
    private static func zip(_ files: [(name: String, text: String)]) -> Data {
        var data = Data(), directory = Data()
        func append(_ values: [(UInt32, bytes: Int)], to data: inout Data) {
            for (value, bytes) in values { for byte in 0..<bytes { data.append(UInt8(truncatingIfNeeded: value >> (8 * UInt32(byte)))) } }
        }
        for (name, text) in files {
            let content = Data(text.utf8), size = UInt32(content.count), start = UInt32(data.count)
            // The version, flags, method, time and date, checksum, both sizes, and the lengths of the name and of more fields.
            let common: [(UInt32, bytes: Int)] = [(20, 2), (0, 2), (0, 2), (0, 2), (0x21, 2), (checksum(content), 4), (size, 4), (size, 4), (UInt32(name.utf8.count), 2), (0, 2)]
            append([(0x0403_4B50, 4)] + common, to: &data)
            data.append(contentsOf: name.utf8)
            data.append(content)
            append([(0x0201_4B50, 4), (20, 2)] + common + [(0, 2), (0, 2), (0, 2), (0, 4), (start, 4)], to: &directory)
            directory.append(contentsOf: name.utf8)
        }
        let count = UInt32(files.count), start = UInt32(data.count), size = UInt32(directory.count)
        data.append(directory)
        append([(0x0605_4B50, 4), (0, 2), (0, 2), (count, 2), (count, 2), (size, 4), (start, 4), (0, 2)], to: &data)
        return data
    }

    private static func checksum(_ data: Data) -> UInt32 {
        ~data.reduce(~0) { sum, byte in
            (0..<8).reduce(sum ^ UInt32(byte)) { rest, _ in rest & 1 == 1 ? 0xEDB8_8320 ^ (rest >> 1) : rest >> 1 }
        }
    }
}
