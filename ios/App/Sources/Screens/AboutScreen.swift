import SlicerEngine
import SwiftUI

/// Version, licence, source code and the people behind it. The licence asks for these to be easy to find in the app.
struct AboutScreen: View {
    let engineVersion: String

    private static let source = URL(string: "https://github.com/mikigal/OrcaSlicer-iOS")!

    /// Where the slicing engine comes from, oldest first. From upstream's README.
    private static let origins = [
        ("Slic3r", "Alessandro Ranellucci and the RepRap community", "https://github.com/slic3r/Slic3r"),
        ("PrusaSlicer", "Prusa Research", "https://github.com/prusa3d/PrusaSlicer"),
        ("Bambu Studio", "Bambu Lab", "https://github.com/bambulab/BambuStudio"),
        ("OrcaSlicer", "SoftFever and the OrcaSlicer contributors", "https://github.com/OrcaSlicer/OrcaSlicer"),
    ]

    /// What is linked into the engine.
    private static let libraries = ["AGG", "Assimp", "Boost", "cereal", "CGAL", "Clipper", "Draco", "earcut", "Eigen", "Expat", "GMP", "libigl",
                                    "libjpeg-turbo", "libnest2d", "libnoise", "libpng", "mcut", "miniz", "MPFR", "NanoSVG", "NLopt", "nlohmann/json",
                                    "oneTBB", "Open CASCADE", "OpenCV", "Qhull", "zlib"]

    var body: some View {
        List {
            Section {
                LabeledContent("Version", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")
                LabeledContent("Slicing engine", value: "OrcaSlicer \(engineVersion)")
            }
            Section {
                Text("This app is free software. You may use, study, share and change it under the GNU Affero General Public License, version 3. It comes without any warranty.")
                NavigationLink("License") { LicenseScreen() }.accessibilityIdentifier(AccessibilityID.About.license)
                Link("Source Code", destination: Self.source).accessibilityIdentifier(AccessibilityID.About.source)
            }
            Section {
                ForEach(Self.origins, id: \.0) { name, people, link in
                    Link(destination: URL(string: link)!) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(name)
                            Text(people).font(.footnote).foregroundStyle(Color.subdued)
                        }
                    }
                }
            } header: {
                Text("Built On").foregroundStyle(Color.subdued)
            } footer: {
                Text("The engine is OrcaSlicer's, without changes. The app around it is new. It is not made or endorsed by any of these projects or companies, or by makers of printers.")
                    .foregroundStyle(Color.subdued)
            }
            Section {
                Text(Self.libraries.joined(separator: ", ")).font(.footnote)
            } header: {
                Text("Libraries").foregroundStyle(Color.subdued)
            }
        }
        .tint(.actionText)
        .navigationTitle("About")
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier(AccessibilityID.About.screen)
    }
}

private struct LicenseScreen: View {
    /// Paragraphs, so that only the visible part of the long text is laid out. Single line breaks are from the original's
    /// fixed width and would look ragged here.
    private static let paragraphs: [String] = {
        guard let url = Bundle.main.url(forResource: "LICENSE", withExtension: "txt"), let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return text.replacing("\r\n", with: "\n").split(separator: "\n\n").map { paragraph in
            paragraph.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " ")
        }.filter { !$0.isEmpty }
    }()

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                ForEach(Array(Self.paragraphs.enumerated()), id: \.offset) { Text($0.element).font(.footnote) }
            }
            .padding()
        }
        .navigationTitle("License")
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier(AccessibilityID.About.licenseText)
    }
}
