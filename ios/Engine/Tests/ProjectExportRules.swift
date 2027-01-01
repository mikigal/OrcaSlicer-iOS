import Foundation
import Testing
@testable import SlicerEngine

/// What the contract promises about saving a project, for MockEngine and the real core. Needs an engine with the X1 Carbon
/// selected. What is in the file is tested in ios/Core/tests.
func checkProjectExportRules(_ engine: any SlicerEngine) async throws {
    let folder = URL.temporaryDirectory.appending(path: "ProjectExport-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let project = try await engine.createProject()
    try await engine.addFile(#require(MockFixtures.modelURL("cube-20mm.stl")), to: project)

    let url = folder.appending(path: "Zażółć & co.3mf")
    try Data("older file".utf8).write(to: url)
    try await engine.exportProject(project, to: url)
    #expect(try Data(contentsOf: url).count > 20)
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path()).count == 1)

    await #expect { try await engine.exportProject(project, to: folder.appending(path: "missing/cube.3mf")) } throws: {
        ($0 as? EngineError)?.kind == .fileError
    }
    await engine.destroyProject(project)
    await #expect { try await engine.exportProject(project, to: url) } throws: { ($0 as? EngineError)?.kind == .invalidArgument }
}
