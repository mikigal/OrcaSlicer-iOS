import Foundation
import os
import simd
import Testing
@testable import SlicerEngine

/// What the contract promises about the sliced plate as a 3MF, for MockEngine and the real core. Needs an engine with the X1
/// Carbon selected. What is in the file is tested in ios/Core/tests.
func checkSlicedExportRules(_ engine: any SlicerEngine) async throws {
    let folder = URL.temporaryDirectory.appending(path: "SlicedExport-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let project = try await engine.createProject()
    let model = try #require(MockFixtures.modelURL("cube-20mm.stl"))
    for x in [60.0, 180, -100] { // the last one is beside the plate
        try await engine.addFile(model, to: project)
        let cube = try #require(try await engine.objects(in: project).last)
        try await engine.placeObject(cube.id, at: ObjectPlacement(position: [x, 100, 0]), in: project)
    }
    let cubes = try await engine.objects(in: project)

    let asked = OSAllocatedUnfairLock(initialState: [PlatePicture]())
    let pictures: PlatePictureSource = { picture in
        asked.withLock { $0.append(picture) }
        // No picture, and a mistake of the app, which must not crash.
        return picture.view == .top ? nil : picture.view == .frontFlat ? [1, 2, 3] : [UInt8](repeating: 200, count: picture.width * picture.height * 4)
    }
    let result = try await engine.slice(project, pictures: pictures) { _ in }

    // Each view once, with the objects that are printed.
    let views = asked.withLock { $0 }
    #expect(views.map(\.view) == PlatePicture.View.allCases)
    for picture in views {
        #expect(picture.width == 512 && picture.height == 512)
        #expect(picture.area.min == PlatePoint(x: 0, y: 0) && picture.area.max == PlatePoint(x: 256, y: 256))
        #expect(picture.objects.map(\.id) == cubes.prefix(2).map(\.id))
        for (drawn, cube) in zip(picture.objects, cubes) { #expect(simd_almost_equal_elements(drawn.matrix, cube.matrix, 1e-9)) }
    }
    let colors = Dictionary(uniqueKeysWithValues: views.map { ($0.view, $0.objects.map(\.color)) })
    #expect(colors[.front]!.allSatisfy { $0.w == 255 })
    #expect(colors[.frontFlat] == colors[.front]) // 255 less the slot, which is 0
    #expect(Set(colors[.topFlat]!).count == 2 && colors[.topFlat]!.allSatisfy { $0.w == 255 })

    // The file belongs to the slice, and the project can be gone.
    await engine.destroyProject(project)
    let url = folder.appending(path: "Zażółć & co.gcode.3mf")
    try Data("older file".utf8).write(to: url)
    try result.export3MF(to: url)
    let file = try Data(contentsOf: url)
    func has(_ entry: String) -> Bool { file.range(of: Data(entry.utf8)) != nil }
    #expect(has("Metadata/plate_1.gcode") && has("Metadata/slice_info.config"))
    #expect(has("Metadata/plate_1.png") && has("Metadata/pick_1.png"))
    #expect(!has("Metadata/top_1.png") && !has("Metadata/plate_no_light_1.png"))
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path()).count == 1)

    #expect { try result.export3MF(to: folder.appending(path: "missing/cube.gcode.3mf")) } throws: { ($0 as? EngineError)?.kind == .fileError }
    #expect(try Data(contentsOf: url) == file)
}
