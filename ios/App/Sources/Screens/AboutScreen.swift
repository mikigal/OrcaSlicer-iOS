import SlicerEngine
import SwiftUI

/// Version, licence, source code and the people behind it. The licence asks for these to be easy to find in the app.
struct AboutScreen: View {
    let engineVersion: String

    private static let source = URL(string: "https://github.com/mikigal/OrcaSlicer-iOS")!

    /// Where the slicing engine comes from, oldest first. From upstream's README.
    private static let origins = [
        ("Slic3r", String(localized: "Alessandro Ranellucci and the RepRap community"), "https://github.com/slic3r/Slic3r"),
        ("PrusaSlicer", "Prusa Research", "https://github.com/prusa3d/PrusaSlicer"),
        ("Bambu Studio", "Bambu Lab", "https://github.com/bambulab/BambuStudio"),
        ("OrcaSlicer", String(localized: "SoftFever and the OrcaSlicer contributors"), "https://github.com/OrcaSlicer/OrcaSlicer"),
    ]

    var body: some View {
        List {
            Section {
                LabeledContent("Version", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")
                LabeledContent("Slicing engine", value: "OrcaSlicer \(engineVersion)")
            }
            Section {
                Text("This app is free software. You may use, study, share and change it under the GNU Affero General Public License, version 3. It comes without any warranty.")
                NavigationLink("License") { LicenseScreen(title: String(localized: "License"), file: Bundle.main.url(forResource: "LICENSE", withExtension: "txt")) }
                    .accessibilityIdentifier(AccessibilityID.About.license)
                NavigationLink("Third-Party Licenses") { ThirdPartyScreen() }.accessibilityIdentifier(AccessibilityID.About.thirdParty)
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
        }
        .tint(.actionText)
        .navigationTitle("About")
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier(AccessibilityID.About.screen)
    }
}

/// Code of others in the app. The texts are in ios/App/Licenses, where they come from is in ios/docs/THIRD_PARTY.md.
struct ThirdParty: Decodable, Identifiable {
    let name: String
    let version: String?
    let license: String
    let copyright: String
    /// A file in the folder "texts".
    let text: String
    var id: String { name }

    static let folder = Bundle.main.url(forResource: "Licenses", withExtension: nil)
    static let all: [ThirdParty] = folder.flatMap { try? Data(contentsOf: $0.appending(path: "licenses.json")) }
        .flatMap { try? JSONDecoder().decode([ThirdParty].self, from: $0) } ?? []

    var file: URL? { Self.folder?.appending(path: "texts").appending(path: text) }
}

private struct ThirdPartyScreen: View {
    var body: some View {
        List {
            // Four of the licences ask for these sentences.
            Section {
                Text("This software is based in part on the work of the Independent JPEG Group.")
                Text("It uses Open CASCADE Technology.")
                Text("It contains code by Ladislav Luksan. Used by permission.")
                Link("Qhull is available from www.qhull.org.", destination: URL(string: "http://www.qhull.org")!)
            }
            .font(.footnote)
            Section {
                ForEach(ThirdParty.all) { item in
                    NavigationLink {
                        LicenseScreen(title: item.name, file: item.file)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text([item.name, item.version].compactMap(\.self).joined(separator: " "))
                            Text(item.copyright).font(.footnote).foregroundStyle(Color.subdued).lineLimit(2)
                            Text(item.license).font(.footnote).foregroundStyle(Color.subdued)
                        }
                    }
                }
            }
        }
        .tint(.actionText)
        .navigationTitle("Third-Party Licenses")
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier(AccessibilityID.About.thirdPartyList)
    }
}

private struct LicenseScreen: View {
    let title: String
    let file: URL?
    /// Paragraphs, so that only the visible part of a long text is laid out.
    @State private var paragraphs: [String] = []

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                ForEach(Array(paragraphs.enumerated()), id: \.offset) { Text($0.element).font(.footnote) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier(AccessibilityID.About.licenseText)
        .onAppear {
            guard paragraphs.isEmpty, let file, let text = try? String(contentsOf: file, encoding: .utf8) else { return }
            // Single line breaks are from the original's fixed width and would look ragged here.
            paragraphs = text.replacing("\r\n", with: "\n").split(separator: "\n\n").map { paragraph in
                paragraph.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " ")
            }.filter { !$0.isEmpty }
        }
    }
}
