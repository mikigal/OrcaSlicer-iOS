import CoreTransferable
import Foundation
import UniformTypeIdentifiers

/// A model file dragged here from another app. It can only be read while it arrives, so this is a copy.
nonisolated struct DroppedModel: Transferable {
    let file: URL

    static let folder = URL.temporaryDirectory.appending(path: "Dropped")

    static var transferRepresentation: some TransferRepresentation {
        representation("stl")
        representation("obj")
        representation("3mf")
        representation("step")
    }

    private static func representation(_ fileExtension: String) -> FileRepresentation<DroppedModel> {
        FileRepresentation(importedContentType: UTType(filenameExtension: fileExtension) ?? .data) { received in
            let folder = folder.appending(path: UUID().uuidString)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appending(path: received.file.lastPathComponent)
            try FileManager.default.copyItem(at: received.file, to: file)
            return DroppedModel(file: file)
        }
    }
}
