import Foundation

/// Page-aligned memory for preview buffers, padded to whole pages, so a renderer can wrap it in a Metal buffer
/// without a copy (`makeBuffer(bytesNoCopy:)`). It comes from mmap, not malloc: the simulator shares it with the Mac's
/// GPU and crashes on memory from the heap. Written once when created, read-only afterwards.
final class AlignedBuffer<Element>: @unchecked Sendable {
    let pointer: UnsafeMutablePointer<Element>
    let count: Int
    /// Allocated size, a multiple of the page size.
    let byteCount: Int

    /// `fill` must initialize all `count` elements.
    init(count: Int, fill: (UnsafeMutablePointer<Element>) -> Void) {
        let page = Int(getpagesize())
        let needed = max(1, count * MemoryLayout<Element>.stride)
        byteCount = (needed + page - 1) / page * page
        guard let raw = mmap(nil, byteCount, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0), raw != MAP_FAILED else {
            fatalError("Out of memory for \(byteCount) bytes")
        }
        pointer = raw.bindMemory(to: Element.self, capacity: max(1, count))
        self.count = count
        fill(pointer)
    }

    convenience init(_ elements: [Element]) {
        self.init(count: elements.count) { pointer in
            elements.withUnsafeBufferPointer { source in
                if let base = source.baseAddress { pointer.initialize(from: base, count: source.count) }
            }
        }
    }

    var buffer: UnsafeBufferPointer<Element> { UnsafeBufferPointer(start: pointer, count: count) }

    deinit {
        pointer.deinitialize(count: count)
        munmap(pointer, byteCount)
    }
}
