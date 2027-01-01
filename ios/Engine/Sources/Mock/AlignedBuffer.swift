import Foundation

/// Page-aligned memory for preview buffers, padded to whole pages, so a renderer can wrap it in a Metal buffer
/// without a copy (`makeBuffer(bytesNoCopy:)`). Written once when created, read-only afterwards.
final class AlignedBuffer<Element>: @unchecked Sendable {
    let pointer: UnsafeMutablePointer<Element>
    let count: Int
    /// Allocated size, a multiple of the page size.
    let byteCount: Int

    init(_ elements: [Element]) {
        let page = Int(getpagesize())
        let needed = max(1, elements.count * MemoryLayout<Element>.stride)
        byteCount = (needed + page - 1) / page * page
        let raw = UnsafeMutableRawPointer.allocate(byteCount: byteCount, alignment: page)
        pointer = raw.bindMemory(to: Element.self, capacity: max(1, elements.count))
        count = elements.count
        elements.withUnsafeBufferPointer { source in
            if let base = source.baseAddress {
                pointer.initialize(from: base, count: source.count)
            }
        }
    }

    var buffer: UnsafeBufferPointer<Element> { UnsafeBufferPointer(start: pointer, count: count) }

    deinit {
        pointer.deinitialize(count: count)
        UnsafeMutableRawPointer(pointer).deallocate()
    }
}
