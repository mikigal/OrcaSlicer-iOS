import CSlicerCore
import Foundation
import simd

// Owners of the core's handles, and the two ways to call it.

final class EngineHandle: @unchecked Sendable {
    let pointer: OpaquePointer

    init(resources: URL, data: URL, temporary: URL) throws(EngineError) {
        var pointer: OpaquePointer?
        try check { error in
            resources.path(percentEncoded: false).withCString { resources in
                data.path(percentEncoded: false).withCString { data in
                    temporary.path(percentEncoded: false).withCString { temporary in
                        var options = sc_engine_options(resources_dir: resources, data_dir: data, temp_dir: temporary)
                        return sc_engine_create(&options, &pointer, error)
                    }
                }
            }
        }
        self.pointer = pointer!
    }

    deinit { sc_engine_destroy(pointer) }
}

final class ProjectHandle {
    let pointer: OpaquePointer
    let engine: EngineHandle // released after the project
    init(_ pointer: OpaquePointer, engine: EngineHandle) {
        self.pointer = pointer
        self.engine = engine
    }
    deinit { sc_project_destroy(pointer) }
}

final class PaintingHandle {
    let pointer: OpaquePointer
    private let project: ProjectHandle // released after the painting
    init(_ pointer: OpaquePointer, project: ProjectHandle) {
        self.pointer = pointer
        self.project = project
    }
    deinit { sc_painting_destroy(pointer) }
}

final class MeasuringHandle {
    let pointer: OpaquePointer
    private let project: ProjectHandle // released after the measuring
    init(_ pointer: OpaquePointer, project: ProjectHandle) {
        self.pointer = pointer
        self.project = project
    }
    deinit { sc_measuring_destroy(pointer) }
}

final class SnapshotHandle: ProjectSnapshot, @unchecked Sendable {
    let pointer: OpaquePointer
    init(_ pointer: OpaquePointer) { self.pointer = pointer }
    deinit { sc_snapshot_destroy(pointer) }
}

/// A job that another thread can cancel while the engine destroys it.
final class JobHandle: @unchecked Sendable {
    private let lock = NSLock()
    private var pointer: OpaquePointer?
    init(_ pointer: OpaquePointer) { self.pointer = pointer }

    func cancel() {
        lock.withLock { sc_job_cancel(pointer) }
    }

    func destroy() {
        let pointer = lock.withLock {
            defer { self.pointer = nil }
            return self.pointer
        }
        sc_job_destroy(pointer)
    }
}

/// Calls the core and turns a failure into an `EngineError`.
func check(_ call: (UnsafeMutablePointer<sc_error>) -> sc_status) throws(EngineError) {
    var error = sc_error()
    defer { sc_error_clear(&error) }
    guard let kind = EngineError.Kind(status: call(&error)) else { return }
    throw EngineError(kind, error.message.map { String(cString: $0) } ?? "The engine failed without a message.",
                      settingKey: error.setting_key.map { String(cString: $0) })
}

/// Calls a function that returns a JSON document and decodes it.
func decode<T: Decodable>(
    _ type: T.Type, _ function: String,
    _ call: (UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>, UnsafeMutablePointer<sc_error>) -> sc_status
) throws(EngineError) -> T {
    var json: UnsafeMutablePointer<CChar>?
    defer { sc_string_free(json) }
    try check { call(&json, $0) }
    return try ContractJSON.decode(type, from: String(cString: json!), function: function)
}

/// Lends the source to the core for one call. The core does not keep it.
func withPictures(_ source: PlatePictureSource?, _ call: (UnsafePointer<sc_picture_source>?) -> sc_status) -> sc_status {
    withPictures(source.map { [$0] }, call)
}

/// The same with a source for each plate.
func withPictures(_ sources: [PlatePictureSource]?, _ call: (UnsafePointer<sc_picture_source>?) -> sc_status) -> sc_status {
    guard let sources else { return call(nil) }
    return sources.withUnsafeBufferPointer { sources in
        call(sources.indices.map { index in
            sc_picture_source(context: UnsafeMutableRawPointer(mutating: sources.baseAddress! + index)) { context, wanted, rgba in
                let source = context!.assumingMemoryBound(to: PlatePictureSource.self).pointee
                guard let picture = PlatePicture(wanted!.pointee), let drawn = source(picture),
                      drawn.count == picture.width * picture.height * 4 else { return false }
                rgba!.update(from: drawn, count: drawn.count)
                return true
            }
        })
    }
}

extension ObjectCut {
    /// Lends the cut to the core for one call.
    func withCore(_ call: (UnsafePointer<sc_cut>) -> sc_status) -> sc_status {
        connectors.map { connector in
            sc_connector(position: (connector.position.x, connector.position.y, connector.position.z),
                         type: sc_connector_type(UInt32(connector.kind.rawValue)), shape: sc_connector_shape(UInt32(connector.shape.rawValue)),
                         tapered: connector.isTapered, diameter: connector.diameter, depth: connector.depth,
                         diameter_tolerance: connector.diameterTolerance, depth_tolerance: connector.depthTolerance, angle: connector.angle)
        }.withUnsafeBufferPointer { connectors in
            var cut = sc_cut(point: (plane.point.x, plane.point.y, plane.point.z), normal: (plane.normal.x, plane.normal.y, plane.normal.z),
                             upper: sc_cut_half(UInt32(upper.rawValue)), lower: sc_cut_half(UInt32(lower.rawValue)), as_parts: asParts,
                             connectors: connectors.baseAddress, connector_count: connectors.count, groove: nil)
            guard let groove else { return call(&cut) }
            let values = sc_groove(depth: groove.depth, width: groove.width, flap_angle: groove.flapAngle, taper_angle: groove.taperAngle,
                                   direction: groove.direction, depth_tolerance: groove.depthTolerance, width_tolerance: groove.widthTolerance,
                                   count: Int32(clamping: groove.count), gap: groove.gap)
            return withUnsafePointer(to: values) {
                cut.groove = $0
                return call(&cut)
            }
        }
    }
}

extension PlatePicture {
    /// Nil for a view this app does not know.
    init?(_ picture: sc_picture) {
        guard let view = View(rawValue: Int32(picture.view.rawValue)) else { return nil }
        self.init(view: view, width: Int(picture.width), height: Int(picture.height),
                  area: (PlatePoint(x: picture.min_x, y: picture.min_y), PlatePoint(x: picture.max_x, y: picture.max_y)),
                  objects: UnsafeBufferPointer(start: picture.objects, count: picture.object_count).map { object in
                      let matrix = withUnsafeBytes(of: object.matrix) { $0.loadUnaligned(as: simd_double4x4.self) }
                      let (red, green, blue, alpha) = object.color
                      return Object(id: object.object_id, matrix: matrix, color: SIMD4(red, green, blue, alpha))
                  })
    }
}

extension ObjectMesh {
    /// Copies it.
    init(_ mesh: sc_mesh) {
        self.init(positions: Array(UnsafeBufferPointer(start: mesh.positions, count: mesh.vertex_count * 3)),
                  indices: Array(UnsafeBufferPointer(start: mesh.indices, count: mesh.index_count)))
    }
}

extension sc_placement {
    init(_ placement: ObjectPlacement) {
        func numbers(_ v: SIMD3<Double>) -> (Double, Double, Double) { (v.x, v.y, v.z) }
        self.init(position: numbers(placement.position), rotation: numbers(placement.rotation), scale: numbers(placement.scale))
    }
}

extension PaintKind {
    var cValue: sc_paint_kind { sc_paint_kind(rawValue: UInt32(rawValue)) }
}

extension sc_surface_hit {
    /// A number that does not fit is not one the core can know.
    init(_ hit: SurfaceHit) {
        self.init(triangle: UInt32(exactly: hit.triangle) ?? .max, point: (hit.point.x, hit.point.y, hit.point.z))
    }
}

extension sc_brush {
    init(_ brush: PaintBrush, value: Int32) {
        self.init()
        switch brush.shape {
        case .sphere(let radius): (shape, self.radius) = (SC_BRUSH_SPHERE, radius)
        case .circle(let radius, let from): (shape, self.radius, camera) = (SC_BRUSH_CIRCLE, radius, (from.x, from.y, from.z))
        case .triangle: shape = SC_BRUSH_TRIANGLE
        case .fill(let angle): (shape, self.angle) = (SC_BRUSH_FILL, angle)
        case .band(let height): (shape, self.height) = (SC_BRUSH_HEIGHT, height)
        }
        self.value = value
        overhangs = brush.overhangs
    }
}

extension PresetKind {
    var cValue: sc_preset_kind {
        switch self {
        case .printer: SC_PRESET_PRINTER
        case .filament: SC_PRESET_FILAMENT
        case .process: SC_PRESET_PROCESS
        }
    }
}
