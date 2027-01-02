import Testing
@testable import SlicerEngine

/// What the contract promises about the values of the preview, for MockEngine and the real core. Needs an engine with the X1
/// Carbon selected. The numbers themselves are tested in ios/Core/tests.
func checkPreviewValueRules(_ engine: any SlicerEngine) async throws {
    let project = try await engine.createProject()
    try await engine.addFile(#require(MockFixtures.modelURL("cube-20mm.stl")), to: project)
    let result = try await engine.slice(project) { _ in }
    let moves = try result.preview().moves
    let values = try Dictionary(uniqueKeysWithValues: PreviewValue.allCases.map { ($0, try result.previewValues($0)) })
    for (value, numbers) in values {
        #expect(numbers.count == moves.count, "\(value)")
        #expect(numbers.allSatisfy { $0.isFinite && $0 >= 0 }, "\(value)")
        #expect(numbers.contains { $0 > 0 }, "\(value)")
    }
    let extruded = moves.indices.filter { moves[$0].move == PreviewMoveType.extrude.rawValue && moves[$0].role != PreviewRole.custom.rawValue }
    #expect(extruded.allSatisfy { values[.actualSpeed]![$0] <= moves[$0].feedrate + 0.01 })
    #expect(extruded.allSatisfy { values[.actualFlow]![$0] <= values[.flow]![$0] + 0.01 && values[.flow]![$0] > 0 })
    #expect(moves.indices.allSatisfy { moves[$0].width > 0 || values[.flow]![$0] == 0 })

    var one: [Float] = [0]
    one.withUnsafeMutableBufferPointer { buffer in
        #expect { try result.writePreviewValues(.flow, to: buffer) } throws: { ($0 as? EngineError)?.kind == .invalidArgument }
    }
}
