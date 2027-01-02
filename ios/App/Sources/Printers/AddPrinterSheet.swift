import SlicerEngine
import SwiftUI

/// Asks how a printer is reached and for its access data, tries the connection, and saves it.
struct AddPrinterSheet: View {
    let store: PrinterStore
    var editing: Printer?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if let editing {
                    PrinterForm(store: store, link: editing.link, editing: editing) { dismiss() }
                } else if store.links.count == 1 {
                    PrinterForm(store: store, link: store.links[0], editing: nil) { dismiss() }
                } else {
                    List {
                        Section { row(.bambuLAN) }
                        Section {
                            ForEach(store.links.filter { $0 != .bambuLAN }, id: \.self, content: row)
                        } header: {
                            Text("Other Printers").foregroundStyle(Color.subdued)
                        }
                    }
                    .navigationTitle("Add Printer")
                    .navigationBarTitleDisplayMode(.inline)
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.accessibilityIdentifier(AccessibilityID.Printers.cancel) }
            }
        }
        .blocksMenuBar()
    }

    private func row(_ link: PrinterLink) -> some View {
        NavigationLink(link.title) { PrinterForm(store: store, link: link, editing: nil) { dismiss() } }
            .accessibilityIdentifier(AccessibilityID.Printers.link(link.rawValue))
    }
}

private struct PrinterForm: View {
    let store: PrinterStore
    let link: PrinterLink
    let editing: Printer?
    let done: () -> Void

    @State private var id: UUID
    @State private var name: String
    @State private var address: String
    @State private var serial: String
    @State private var user: String
    /// Empty while editing: then the saved one stays.
    @State private var secret = ""
    /// The saved one is not needed any more.
    @State private var removesSecret = false
    @State private var certificate: String?
    @State private var isConnecting = false
    @State private var problem: PrinterError?
    @State private var fingerprint: String?

    init(store: PrinterStore, link: PrinterLink, editing: Printer?, done: @escaping () -> Void) {
        self.store = store
        self.link = link
        self.editing = editing
        self.done = done
        _id = State(initialValue: editing?.id ?? UUID())
        _name = State(initialValue: editing?.name ?? "")
        _address = State(initialValue: editing?.address ?? "")
        _serial = State(initialValue: editing?.serialNumber ?? "")
        _user = State(initialValue: editing?.user ?? "")
        _certificate = State(initialValue: editing?.certificate)
    }

    var body: some View {
        Form {
            if link == .bambuLAN {
                Section {
                    Text("The app talks to the printer directly, in your home network. For that the printer has to be in **LAN Only mode** with **Developer Mode** turned on. Both are in its network settings.")
                    Note(symbol: "exclamationmark.triangle", text: "In LAN Only mode the printer leaves Bambu Lab's cloud. The Bambu Handy app and printing from outside your network stop working until you turn it off again.")
                }
                .font(.footnote)
            }
            Section {
                field("Name", text: $name, prompt: link.title, AccessibilityID.Printers.name)
                ForEach(Array(link.fields.enumerated()), id: \.offset) { _, field in input(field) }
            } footer: {
                if link != .bambuLAN { Text("The connection is not encrypted unless the address begins with https://.").foregroundStyle(Color.subdued) }
            }
            if let problem {
                Section {
                    Label(problem.message.fromPrinter, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
                        .accessibilityIdentifier(AccessibilityID.Printers.problem)
                    // It may just be switched off.
                    if problem.kind == .unreachable { Button("Save Anyway") { save(draft) }.accessibilityIdentifier(AccessibilityID.Printers.saveAnyway) }
                }
            }
            Section {
                Button { connect() } label: {
                    HStack {
                        Text(isConnecting ? "Connecting" : editing == nil ? "Connect and Add" : "Connect and Save")
                        Spacer()
                        if isConnecting { ProgressView() }
                    }
                }
                .disabled(!isComplete || isConnecting)
                .accessibilityIdentifier(AccessibilityID.Printers.connect)
            }
        }
        .tint(.actionText)
        .navigationTitle(link.title)
        .navigationBarTitleDisplayMode(.inline)
        .alert("Is This Your Printer?", isPresented: Binding(get: { fingerprint != nil }, set: { if !$0 { fingerprint = nil } }), presenting: fingerprint) { value in
            Button("Trust This Printer") {
                certificate = value
                connect()
            }
            Button("Cancel", role: .cancel) {}
        } message: { value in
            Text(editing?.certificate == nil
                 ? "The app has not connected to it before. Trust it only if you are in your own network. It will then be recognised by this certificate:\n\(value)"
                 : "The printer at this address has another certificate than before. That happens after a reset or a repair, but it can also be another device:\n\(value)")
        }
    }

    @ViewBuilder private func input(_ field: PrinterLink.Field) -> some View {
        switch field {
        case .address: self.field("Address", text: $address, prompt: "192.168.1.20", AccessibilityID.Printers.address)
        case .serialNumber: self.field("Serial Number", text: $serial, prompt: String(localized: "On the printer"), AccessibilityID.Printers.serial)
        case .user: self.field("User", text: $user, prompt: "", AccessibilityID.Printers.user)
        case .accessCode: secretField("Access Code")
        case .apiKey: secretField("API Key")
        case .password: secretField("Password")
        }
    }

    private func field(_ title: LocalizedStringKey, text: Binding<String>, prompt: String, _ identifier: String) -> some View {
        // Not LabeledContent: its field would fill the whole row for XCUITest and VoiceOver, and a tap in the middle would miss it.
        HStack {
            Text(title)
            TextField(title, text: text, prompt: Text(prompt))
                .multilineTextAlignment(.trailing)
                .autocorrectionDisabled()
                .textInputAutocapitalization(identifier == AccessibilityID.Printers.name ? .words : .never)
                .keyboardType(identifier == AccessibilityID.Printers.address ? .URL : .default)
                .accessibilityIdentifier(identifier)
        }
    }

    @ViewBuilder private func secretField(_ title: LocalizedStringKey) -> some View {
        let isSaved = editing != nil && !removesSecret && !store.savedSecret(id).value.isEmpty
        HStack {
            Text(title)
            SecureField(title, text: $secret, prompt: Text(isSaved ? "Unchanged" : link.optionalFields.contains(.apiKey) ? "If it needs one" : "Required"))
                .multilineTextAlignment(.trailing)
                // Otherwise iOS offers saved passwords of web sites.
                .textContentType(.oneTimeCode)
                .accessibilityIdentifier(AccessibilityID.Printers.secret)
        }
        if isSaved, secret.isEmpty, !link.optionalFields.isEmpty {
            Button("Remove the Saved Key", role: .destructive) { removesSecret = true }.accessibilityIdentifier(AccessibilityID.Printers.removeSecret)
        }
    }

    private var draft: Printer {
        let trimmed = { (text: String) in text.trimmingCharacters(in: .whitespacesAndNewlines) }
        return Printer(id: id, name: trimmed(name).isEmpty ? link.title : trimmed(name), link: link, address: trimmed(address),
                       serialNumber: trimmed(serial).isEmpty ? nil : trimmed(serial), user: trimmed(user).isEmpty ? nil : trimmed(user),
                       model: editing?.model, certificate: certificate)
    }

    private var currentSecret: PrinterSecret { secret.isEmpty && editing != nil && !removesSecret ? store.savedSecret(id) : PrinterSecret(secret) }

    private var isComplete: Bool {
        link.fields.allSatisfy { field in
            guard !link.optionalFields.contains(field) else { return true }
            return switch field {
            case .address: draft.address.isEmpty == false
            case .serialNumber: draft.serialNumber != nil
            case .user: draft.user != nil
            case .accessCode, .apiKey, .password: editing != nil || !secret.isEmpty
            }
        }
    }

    private func connect() {
        problem = nil
        isConnecting = true
        Task {
            do throws(PrinterError) {
                save(try await store.check(draft, currentSecret))
            } catch {
                if case .untrustedCertificate(let value) = error.kind { fingerprint = value } else { problem = error }
            }
            isConnecting = false
        }
    }

    private func save(_ printer: Printer) {
        do throws(PrinterError) {
            try store.add(printer, currentSecret)
            // Otherwise iOS asks whether to save it as a password when the field goes away.
            secret = ""
            done()
        } catch {
            problem = error
        }
    }
}
