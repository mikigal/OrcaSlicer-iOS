import CoreText
import Foundation
import simd
import Testing
@testable import SlicerEngine

private func isNear(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ tolerance: Double = 1e-3) -> Bool { simd_reduce_max(simd_abs(a - b)) < tolerance }

private func extent(_ mesh: ObjectMesh) -> TestBox {
    stride(from: 0, to: mesh.positions.count, by: 3).map { SIMD3<Double>(SIMD3(mesh.positions[$0..<$0 + 3])) }
        .reduce((SIMD3(repeating: .infinity), SIMD3(repeating: -.infinity))) { (pointwiseMin($0.0, $1), pointwiseMax($0.1, $1)) }
}

/// Finds a font of the system as the app does: its file, and its number there.
private func systemFont(_ name: String, _ engine: any SlicerEngine) async throws -> (file: URL, number: Int) {
    let font = CTFontDescriptorCreateWithAttributes([kCTFontNameAttribute: name] as CFDictionary)
    func attribute<T>(_ key: CFString) throws -> T { try #require(CTFontDescriptorCopyAttribute(font, key) as? T) }
    let file: URL = try attribute(kCTFontURLAttribute), family: String = try attribute(kCTFontFamilyNameAttribute), style: String = try attribute(kCTFontStyleNameAttribute)
    let first = try await engine.openFont(file, number: 0), all = try await engine.info(of: first, for: "").fonts
    await engine.closeFont(first)
    return (file, try #require(all.firstIndex(of: FontInfo.Name(family: family, style: style))))
}

/// What the contract promises about texts and drawings, for MockEngine and the real core. Needs an engine with the X1 Carbon selected, and
/// leaves it that way. The shapes are tested in ios/Core/tests, because MockEngine only makes boxes.
func checkEmbossRules(_ engine: any SlicerEngine) async throws {
    let project = try await engine.createProject()
    try await engine.addFile(#require(MockFixtures.modelURL("cube-20mm.stl")), to: project) // from 118 to 138
    let start = try await engine.objects(in: project)[0], id = start.id
    func object() async throws -> ModelObject { try #require(try await engine.objects(in: project).first { $0.id == id }) }
    func part(_ part: PartID) async throws -> ModelPart { try #require(try await object().parts.first { $0.id == part }) }
    func box(_ part: PartID) async throws -> TestBox { extent(try await engine.mesh(of: id, part: part, in: project)) }
    func refuses(_ kind: EngineError.Kind, at location: SourceLocation = #_sourceLocation, _ call: () async throws -> Void) async {
        await #expect(sourceLocation: location) { try await call() } throws: { ($0 as? EngineError)?.kind == kind }
    }
    let folder = FileManager.default.temporaryDirectory.appending(path: "emboss-\(UUID())", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    func file(_ name: String, _ content: some DataProtocol) throws -> URL {
        let url = folder.appending(path: name)
        try Data(content).write(to: url)
        return url
    }

    // Fonts.
    let (bold, number) = try await systemFont("Helvetica-Bold", engine)
    let font = try await engine.openFont(bold, number: number)
    let info = try await engine.info(of: font, for: "Żółć A\n→\u{10FFFD}\u{10FFFD}")
    #expect(info.family == "Helvetica" && info.style == "Bold" && info.weight == 700 && !info.italic && !info.variable && info.unitsPerEm == 2048)
    #expect(info.fonts.count > number && info.fonts[number] == FontInfo.Name(family: "Helvetica", style: "Bold") && info.missing.last == "\u{10FFFD}")
    #expect(!info.missing.contains("Ż") && info.missing.count <= 2)
    await refuses(.fileError) { _ = try await engine.openFont(folder.appending(path: "none.ttf"), number: 0) }
    await refuses(.unsupported) { _ = try await engine.openFont(file("text.ttf", Data("This is not a font.".utf8)), number: 0) }
    await refuses(.fileError) { _ = try await engine.openFont(file("short.ttc", Data(contentsOf: bold).prefix(200)), number: 0) }
    for number in [-1, 1000, .max] { await refuses(.invalidArgument) { _ = try await engine.openFont(bold, number: number) } }

    // A text on the top.
    let top = SurfacePlace(point: [128, 128, 20], normal: [0, 0, 1])
    var text = EmbossText("Hello\nyou")
    text.size = 6
    text.letterGap = 100
    text.alignment = .left
    text.anchor = .bottom
    func wanted(depth: Double = 2, follows: Bool = false) -> Emboss { Emboss(.text(text, font), depth: depth, followsSurface: follows) }
    let preview = try await engine.previewEmboss(wanted(), on: .newPart(of: id, as: .part, at: top), in: project)
    #expect(try await engine.objects(in: project) == [start])
    let added = try await engine.emboss(wanted(), on: .newPart(of: id, as: .part, at: top), in: project), hello = added.part
    #expect(added.object == id && !start.parts.contains { $0.id == hello })
    let made = try await part(hello)
    #expect(made.type == .part && made.emboss == .text && made.name == "Hello you" && made.filament == nil && made.changed.isEmpty)
    #expect(try await object().parts.map(\.emboss) == [nil, .text])
    #expect(try await engine.mesh(of: id, part: hello, in: project) == preview)
    var (lowest, highest) = try await box(hello)
    #expect(abs(lowest.z - 20) < 0.02 && abs(highest.z - 22) < 0.02)
    #expect(isNear(SIMD3(lowest.x, lowest.y, 0), [128, 126.7, 0], 0.2) && isNear(SIMD3(highest.x, highest.y, 0), [143.6, 138.3, 0], 0.5))
    var found = try #require(try await engine.embossed(hello, of: id, in: project))
    guard case .text(let words, let described) = found.shape else { Issue.record("Not a text"); return }
    #expect(words == text && found.depth == 2 && !found.followsSurface)
    #expect(described == EmbossedPart.Font(family: "Helvetica", weight: 700, italic: false, file: bold.lastPathComponent, number: number))
    #expect(isNear(found.place.point, top.point) && isNear(found.place.normal, top.normal) && abs(found.place.angle) < 1e-3 && found.place.distance == 0)
    #expect(try await engine.embossed(start.parts[0].id, of: id, in: project) == nil)

    // Changing it keeps what belongs to the part. A name that came from the words changes with them.
    try await engine.changeSetting("wall_loops", to: .text("5"), of: id, part: hello, in: project)
    text.text = "Bye"
    try await engine.emboss(wanted(depth: 3), on: .part(hello, of: id, as: .part, at: nil), in: project)
    let changed = try await part(hello)
    #expect(changed.name == "Bye" && changed.changed == ["wall_loops"])
    (lowest, highest) = try await box(hello)
    #expect(abs(lowest.z - 20) < 0.02 && abs(highest.z - 23) < 0.02)
    try await engine.rename(id, part: hello, to: "Mine", in: project)
    text.text = "Hello"
    try await engine.emboss(wanted(), on: .part(hello, of: id, as: .part, at: nil), in: project)
    #expect(try await part(hello).name == "Mine")

    // Moving, without the font. The front side looks to -y.
    let front = SurfacePlace(point: [128, 118, 10], normal: [0, -3, 0], angle: 30, distance: 1)
    try await engine.emboss(nil, on: .part(hello, of: id, as: .part, at: front), in: project)
    (lowest, highest) = try await box(hello)
    #expect(abs(lowest.y - 115) < 0.02 && abs(highest.y - 117) < 0.02)
    found = try #require(try await engine.embossed(hello, of: id, in: project))
    #expect(isNear(found.place.point, [128, 118, 10]) && isNear(found.place.normal, [0, -1, 0]) && abs(found.place.angle - 30) < 1e-3)
    #expect(abs(found.place.distance - 1) < 1e-3 && found.shape == .text(text, described))
    // Into the surface.
    try await engine.emboss(nil, on: .part(hello, of: id, as: .negative, at: SurfacePlace(point: [128, 118, 10], normal: [0, -1, 0])), in: project)
    (lowest, highest) = try await box(hello)
    #expect(try await part(hello).type == .negative)
    #expect(abs(lowest.y - 118) < 0.02 && abs(highest.y - 120) < 0.02)
    // Sizes are those on the plate, also when the object is scaled.
    try await engine.placeObject(id, at: ObjectPlacement(position: [128, 128, 0], scale: [2, 2, 2]), in: project)
    found = try #require(try await engine.embossed(hello, of: id, in: project))
    guard case .text(let larger, _) = found.shape else { Issue.record("Not a text"); return }
    #expect(abs(larger.size - 12) < 1e-3 && abs(found.depth - 4) < 1e-3)
    try await engine.emboss(wanted(), on: .part(hello, of: id, as: .negative, at: nil), in: project)
    found = try #require(try await engine.embossed(hello, of: id, in: project))
    #expect(found.shape == .text(text, described) && abs(found.depth - 2) < 1e-3)
    try await engine.placeObject(id, at: start.placement, in: project)
    try await engine.emboss(wanted(), on: .part(hello, of: id, as: .negative, at: front), in: project)

    // One that follows the surface needs its font to move, and something to follow.
    text.perLetter = true
    let bent = try await engine.emboss(wanted(follows: true), on: .newPart(of: id, as: .modifier, at: top), in: project).part
    found = try #require(try await engine.embossed(bent, of: id, in: project))
    #expect(found.followsSurface && found.shape == .text(text, described))
    await refuses(.unsupported) { try await engine.emboss(nil, on: .part(bent, of: id, as: .modifier, at: front), in: project) }
    await refuses(.validationError) { try await engine.emboss(wanted(follows: true), on: .newObject, in: project) }
    try await engine.removePart(bent, of: id, in: project)
    text.perLetter = false

    // A drawing of 30 x 20 mm.
    let picture = Data("""
        <svg xmlns="http://www.w3.org/2000/svg" width="40mm" height="40mm" viewBox="0 0 40 40">
        <rect x="5" y="10" width="30" height="5"/><rect x="5" y="20" width="10" height="10"/><text x="1" y="1">no</text><text x="2" y="2">no</text></svg>
        """.utf8)
    let logo = try file("my logo.svg", picture), opened = try await engine.openDrawing(logo)
    let drawing = try await engine.info(of: opened)
    #expect(drawing.name == "my logo" && abs(drawing.width - 30) < 1e-3 && abs(drawing.height - 20) < 1e-3)
    #expect(drawing.warnings.map(\.kind) == ["text"] && drawing.warnings[0].count == 2 && !drawing.warnings[0].text.isEmpty)
    await refuses(.fileError) { _ = try await engine.openDrawing(folder.appending(path: "none.svg")) }
    await refuses(.fileError) { _ = try await engine.openDrawing(file("page.svg", Data("<html></html>".utf8))) }
    await refuses(.fileError) { _ = try await engine.openDrawing(file("text.svg", Data("This is not a drawing.".utf8))) }
    await refuses(.unsupported) { _ = try await engine.openDrawing(file("empty.svg", Data("<svg xmlns=\"http://www.w3.org/2000/svg\"/>".utf8))) }
    let cut = try await engine.emboss(Emboss(.drawing(opened, width: 15, height: 10), depth: 1), on: .newPart(of: id, as: .negative, at: top), in: project).part
    (lowest, highest) = try await box(cut)
    #expect(isNear(lowest, [120.5, 123, 19], 0.02) && isNear(highest, [135.5, 133, 20], 0.02))
    let negative = try await part(cut)
    #expect(negative.name == "my logo" && negative.emboss == .drawing && negative.type == .negative)
    found = try #require(try await engine.embossed(cut, of: id, in: project))
    #expect(found.shape == .drawing(name: "my logo", width: 15, height: 10) && found.depth == 1)
    // The project has it, without its file.
    try FileManager.default.removeItem(at: logo)
    await engine.closeDrawing(opened)
    await refuses(.invalidArgument) { _ = try await engine.info(of: opened) }
    let stored = try await engine.openDrawing(of: cut, of: id, in: project)
    #expect(try await engine.info(of: stored) == drawing)
    try await engine.emboss(Emboss(.drawing(stored, width: 30, height: 10), depth: 1), on: .part(cut, of: id, as: .modifier, at: nil), in: project)
    (lowest, highest) = try await box(cut)
    #expect(try await part(cut).type == .modifier)
    #expect(abs(highest.x - lowest.x - 30) < 0.02 && abs(highest.y - lowest.y - 10) < 0.02)
    await refuses(.invalidArgument) { _ = try await engine.openDrawing(of: hello, of: id, in: project) }

    // An object of its own stands in the middle of the plate.
    let alone = try await engine.emboss(wanted(depth: 4), on: .newObject, in: project)
    let object2 = try #require(try await engine.objects(in: project).first { $0.id == alone.object })
    #expect(object2.name == "Hello" && object2.parts.map(\.id) == [alone.part] && object2.parts[0].emboss == .text)
    #expect(isNear(object2.placement.position, [128, 128, 0], 0.01) && abs(object2.size[2] - 4) < 1e-3)

    // Undo brings back the words, and a failure changes nothing.
    let now = try await engine.objects(in: project), snapshot = try await engine.snapshot(of: project), before = text
    text.text = "Other"
    try await engine.emboss(wanted(), on: .part(hello, of: id, as: .part, at: nil), in: project)
    #expect(try await engine.objects(in: project) != now)
    try await engine.restore(snapshot, in: project)
    #expect(try await engine.objects(in: project) == now)
    #expect(try await engine.embossed(hello, of: id, in: project)?.shape == .text(before, described))

    let both = EmbossTarget.part(hello, of: id, as: .negative, at: nil)
    func refusesAll(_ kind: EngineError.Kind, at location: SourceLocation = #_sourceLocation, _ emboss: Emboss?, _ target: EmbossTarget) async {
        await refuses(kind, at: location) { _ = try await engine.previewEmboss(emboss, on: target, in: project) }
        await refuses(kind, at: location) { try await engine.emboss(emboss, on: target, in: project) }
    }
    func with(_ change: (inout EmbossText) -> Void) -> Emboss {
        var other = text
        change(&other)
        return Emboss(.text(other, font), depth: 2)
    }
    for words in ["", " \n ", "\u{10FFFD}", "a\u{7}b", "a\0b", String(repeating: "a", count: 1001)] { await refusesAll(.validationError, with { $0.text = words }, both) }
    for depth in [0, -1, 10001, .nan, .infinity] { await refusesAll(.invalidArgument, wanted(depth: depth), both) }
    for size in [0, 1001, -Double.infinity, .nan] {
        await refusesAll(.invalidArgument, with { $0.size = size }, both)
        await refusesAll(.invalidArgument, Emboss(.drawing(stored, width: size * 10, height: 5), depth: 1), .newObject)
    }
    for gap in [20001, -20001, .max, .min] {
        await refusesAll(.invalidArgument, with { $0.letterGap = gap }, both)
        await refusesAll(.invalidArgument, with { $0.lineGap = gap }, both)
    }
    await refusesAll(.invalidArgument, with { $0.slant = 101 }, both)
    await refusesAll(.invalidArgument, with { $0.boldness = .nan }, both)
    await refusesAll(.invalidArgument, nil, .newObject)
    await refusesAll(.invalidArgument, nil, .newPart(of: id, as: .part, at: top))
    await refusesAll(.invalidArgument, wanted(), .newPart(of: 987654, as: .part, at: top))
    await refusesAll(.invalidArgument, wanted(), .part(987654, of: id, as: .part, at: nil))
    await refusesAll(.invalidArgument, wanted(), .part(start.parts[0].id, of: id, as: .part, at: nil)) // is neither
    await refusesAll(.invalidArgument, wanted(), .part(cut, of: id, as: .part, at: nil))               // is a drawing
    await refusesAll(.invalidArgument, wanted(), .part(alone.part, of: alone.object, as: .negative, at: nil)) // the last printed part
    await refusesAll(.invalidArgument, wanted(), .newPart(of: id, as: .seam, at: top))
    await refusesAll(.unsupported, wanted(), .newPart(of: id, as: .supportBlocker, at: top))
    await refuses(.unsupported) { try await engine.changeType(of: hello, to: .supportEnforcer, of: id, in: project) }
    await refusesAll(.invalidArgument, wanted(), .newPart(of: id, as: .part, at: SurfacePlace(point: [128, 128, 20], normal: .zero)))
    await refusesAll(.invalidArgument, wanted(), .newPart(of: id, as: .part, at: SurfacePlace(point: [.nan, 128, 20], normal: [0, 0, 1])))
    await refusesAll(.invalidArgument, wanted(), .newPart(of: id, as: .part, at: SurfacePlace(point: [128, 128, 20], normal: [0, 0, 1], angle: .infinity)))
    await refusesAll(.invalidArgument, Emboss(.text(text, FontID(rawValue: 987654)), depth: 1), both)
    await refusesAll(.invalidArgument, Emboss(.drawing(opened, width: 1, height: 1), depth: 1), .newObject)
    #expect(try await engine.objects(in: project) == now)

    // The app stops a preview that is out of date.
    let canceled = Task { [text] in
        withUnsafeCurrentTask { $0?.cancel() }
        return try await engine.emboss(Emboss(.text(text, font), depth: 2), on: both, in: project).part
    }
    await refuses(.canceled) { _ = try await canceled.value }
    #expect(try await engine.objects(in: project) == now)

    // Saving keeps everything but the font.
    await engine.closeFont(font)
    await engine.closeFont(font)
    await refuses(.invalidArgument) { _ = try await engine.info(of: font, for: "") }
    let saved = folder.appending(path: "project.3mf")
    try await engine.exportProject(project, to: saved)
    let second = try await engine.createProject()
    try await engine.addFile(saved, to: second)
    let again = try await engine.objects(in: second)[0]
    #expect(again.parts.map(\.emboss) == now[0].parts.map(\.emboss) && again.parts.map(\.name) == now[0].parts.map(\.name))
    for (old, new) in zip(now[0].parts, again.parts) where old.emboss != nil {
        let a = try #require(try await engine.embossed(old.id, of: id, in: project)), b = try #require(try await engine.embossed(new.id, of: again.id, in: second))
        #expect(a.shape == b.shape && a.depth == b.depth && a.followsSurface == b.followsSurface)
        #expect(isNear(a.place.normal, b.place.normal) && abs(a.place.angle - b.place.angle) < 0.01 && abs(a.place.distance - b.place.distance) < 0.01)
    }
    await engine.destroyProject(second)
    await engine.destroyProject(project)
}
