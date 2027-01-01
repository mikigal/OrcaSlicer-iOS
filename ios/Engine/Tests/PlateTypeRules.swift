import Foundation
import Testing
@testable import SlicerEngine

/// What the contract promises about plate types, for MockEngine and the real core. Needs an engine with the X1 Carbon
/// and its usual presets selected, and leaves it that way.
func checkPlateTypeRules(_ engine: any SlicerEngine) async throws {
    let x1c = "Bambu Lab X1 Carbon 0.4 nozzle", pla = "Bambu PLA Basic @BBL X1C"
    let plate = try await engine.plate()
    #expect(plate.type == "Cool Plate")
    #expect(plate.types.count == 6)
    #expect(plate.types.first == PlateType(id: "Cool Plate", label: "Smooth Cool Plate"))

    let project = try await engine.createProject()
    try await engine.addFile(#require(MockFixtures.modelURL("cube-20mm.stl")), to: project)
    try await engine.selectPreset(.filament, slot: 0, name: "Bambu PETG HF @BBL X1C")
    await #expect { _ = try await engine.slice(project) { _ in } } throws: { error in
        guard let error = error as? EngineError else { return false }
        return error.kind == .validationError && error.message.contains("Cool Plate does not support filament 1")
    }
    try await engine.selectPlateType("Textured PEI Plate")
    #expect(try await engine.plate().type == "Textured PEI Plate")
    _ = try await engine.slice(project) { _ in }
    await engine.destroyProject(project)

    for wrong in ["", "Default Plate", "Smooth Cool Plate"] {
        await #expect { try await engine.selectPlateType(wrong) } throws: { ($0 as? EngineError)?.kind == .invalidArgument }
    }
    #expect(try await engine.plate().type == "Textured PEI Plate")

    // Each printer keeps its own.
    try await engine.selectPreset(.printer, slot: 0, name: "Bambu Lab A1 mini 0.4 nozzle")
    #expect(try await engine.plate().type == "High Temp Plate")
    try await engine.selectPreset(.printer, slot: 0, name: x1c)
    #expect(try await engine.plate().type == "Textured PEI Plate")

    try await engine.selectPlateType(plate.type)
    try await engine.selectPreset(.process, slot: 0, name: "0.20mm Standard @BBL X1C")
    try await engine.selectPreset(.filament, slot: 0, name: pla)
    #expect(try await engine.plate() == plate)
}
