import Foundation
import os
import Testing
@testable import SlicerEngine

/// What the contract promises about pictures of the plate, for MockEngine and the real core, when the app only draws the view
/// from the front. Needs an engine with the X1 Carbon selected. What the pictures look like in the files is tested in
/// ios/Core/tests, and the other views in SlicedExportRules.swift.
func checkPictureRules(_ engine: any SlicerEngine) async throws {
    let folder = URL.temporaryDirectory.appending(path: "Pictures-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let project = try await engine.createProject()
    try await engine.addFile(#require(MockFixtures.modelURL("cube-20mm.stl")), to: project)

    let asked = OSAllocatedUnfairLock(initialState: [[Int]]())
    /// The sizes the engine asked for since the last call.
    func sizes() -> [[Int]] { asked.withLock { sizes in defer { sizes = [] }; return sizes } }
    let source: PictureSource = { width, height in
        asked.withLock { $0.append([width, height]) }
        switch width {
        case 313: return nil
        case 440: return [1, 2, 3] // a mistake of the app, which must not crash
        default: return [UInt8](repeating: 200, count: width * height * 4)
        }
    }

    // A project has one picture, or none.
    let file = folder.appending(path: "cube.3mf")
    func hasPicture() throws -> Bool { try Data(contentsOf: file).range(of: Data("Metadata/plate_1.png".utf8)) != nil }
    try await engine.exportProject(project, to: file, pictures: source)
    #expect(sizes() == [[512, 512]])
    #expect(try hasPicture())
    try await engine.exportProject(project, to: file, pictures: { (_: Int, _: Int) in nil })
    #expect(try !hasPicture())
    try await engine.exportProject(project, to: file)
    #expect(try !hasPicture())

    /// The pictures in the G-code, for example "300x300".
    func sliced(_ pictures: PictureSource?) async throws -> [String] {
        let result = try await engine.slice(project, pictures: pictures) { _ in }
        let url = folder.appending(path: "cube.gcode")
        try result.exportGCode(to: url)
        return try String(contentsOf: url, encoding: .utf8).matches(of: #/; thumbnail\w* begin (\d+x\d+) /#).map { String($0.1) }
    }
    // Bambu Lab's printers want none in the G-code, only in the 3MF with the sliced plate.
    #expect(try await sliced(source).isEmpty)
    #expect(sizes() == [[512, 512]])

    let before = try await engine.selection()
    try await engine.installVendor(id: "Prusa")
    try await engine.selectPreset(.printer, slot: 0, name: "Prusa MK4 0.4 nozzle")
    let setting = try await engine.settings(.printer, slot: 0).values["thumbnails"]
    try #require(setting?.texts == ["16x16/QOI, 313x173/QOI, 440x240/QOI, 480x240/QOI, 640x480/PNG"])
    #expect(try await sliced(source) == ["16x16", "480x240", "640x480"])
    #expect(sizes() == [[16, 16], [313, 173], [440, 240], [480, 240], [640, 480], [512, 512]])
    #expect(try await sliced(nil).isEmpty)

    await engine.destroyProject(project)
    // The next tests use the same engine.
    try await engine.selectPreset(.printer, slot: 0, name: before.printer)
    try await engine.selectPreset(.process, slot: 0, name: before.process)
    for (slot, name) in before.filaments.enumerated() { try await engine.selectPreset(.filament, slot: slot, name: name) }
    #expect(try await engine.selection() == before)
}
