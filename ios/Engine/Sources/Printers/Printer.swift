import Foundation

/// How a printer is reached. The raw values of print hosts are upstream's names (`host_type`).
public enum PrinterLink: String, Codable, Sendable, CaseIterable {
    /// A Bambu Lab printer in Developer Mode, in the local network.
    case bambuLAN = "bambu-lan"
    case moonraker, octoprint, prusalink, duet, crealityprint, elegoolink, flashforge, ultimaker, repetier, mks, esp3d, flashair, astrobox

    /// What a person has to type in.
    public enum Field: Sendable {
        case address, accessCode, serialNumber, apiKey, user, password
    }

    public var fields: [Field] {
        switch self {
        case .bambuLAN: [.address, .accessCode, .serialNumber]
        case .prusalink, .ultimaker: [.address, .user, .password]
        case .flashforge: [.address, .serialNumber, .apiKey]
        case .moonraker, .octoprint, .duet, .crealityprint, .elegoolink, .repetier, .mks, .esp3d, .flashair, .astrobox: [.address, .apiKey]
        }
    }

    /// Everything else has to be filled in. Many hosts need no key in a home network.
    public var optionalFields: Set<Field> {
        switch self {
        case .bambuLAN, .prusalink, .flashforge, .ultimaker: []
        default: [.apiKey]
        }
    }

    public var abilities: PrinterAbilities {
        switch self {
        case .bambuLAN: [.status, .control, .startAfterSending, .filamentMapping, .preparation]
        case .moonraker: [.status, .control, .startAfterSending, .webPage]
        case .elegoolink, .flashforge: [.startAfterSending, .preparation, .webPage]
        case .flashair: []
        default: [.startAfterSending, .webPage]
        }
    }
}

public struct PrinterAbilities: OptionSet, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    /// Tells what it is doing.
    public static let status = PrinterAbilities(rawValue: 1)
    /// Can be paused and stopped from here.
    public static let control = PrinterAbilities(rawValue: 2)
    public static let startAfterSending = PrinterAbilities(rawValue: 4)
    /// Has trays of filament that the slots of the plate are assigned to.
    public static let filamentMapping = PrinterAbilities(rawValue: 8)
    /// Levels the bed, calibrates the flow or records a timelapse on request.
    public static let preparation = PrinterAbilities(rawValue: 16)
    public static let webPage = PrinterAbilities(rawValue: 32)
}

/// A printer a person has added. Holds no secrets, so it can be saved anywhere.
public struct Printer: Codable, Sendable, Identifiable, Equatable {
    public let id: UUID
    public var name: String
    public var link: PrinterLink
    /// A name or an IP address, with a port when it is not the usual one.
    public var address: String
    public var serialNumber: String?
    public var user: String?
    /// As the printer reports it, for example "Bambu Lab X1 Carbon".
    public var model: String?
    /// The certificate a person has confirmed. Another one is refused.
    public var certificate: String?
    /// Which printer of a server with several, by the name the server uses in addresses. nil when it has one.
    public var unit: String?

    /// What this one can do. A few models can do less than others that are reached in the same way.
    public var abilities: PrinterAbilities {
        model == "Elegoo Centauri Carbon 2" ? link.abilities.subtracting(.startAfterSending) : link.abilities
    }

    public init(id: UUID = UUID(), name: String, link: PrinterLink, address: String, serialNumber: String? = nil, user: String? = nil, model: String? = nil, certificate: String? = nil, unit: String? = nil) {
        self.id = id
        self.name = name
        self.link = link
        self.address = address
        self.serialNumber = serialNumber
        self.user = user
        self.model = model
        self.certificate = certificate
        self.unit = unit
    }
}

/// An access code, API key or password. Belongs in the Keychain and never in logs, which is why it does not print itself.
public struct PrinterSecret: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public let value: String
    public init(_ value: String) { self.value = value }

    public var description: String { value.isEmpty ? "(none)" : "(secret)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}

/// What a printer says about itself.
public struct PrinterIdentity: Sendable, Equatable {
    public let model: String?
    public let serialNumber: String?
    public let firmware: String?

    public init(model: String?, serialNumber: String?, firmware: String?) {
        self.model = model
        self.serialNumber = serialNumber
        self.firmware = firmware
    }
}

public struct PrinterState: Sendable, Equatable {
    public enum Activity: Sendable, Equatable {
        case connecting
        /// With the reason, for people.
        case offline(String)
        case idle
        /// Heating, levelling and so on.
        case preparing(String)
        case printing
        case paused(String?)
        case finished
        case failed(String)
    }

    public struct Temperature: Sendable, Equatable {
        public let current: Double
        /// 0 when it is off.
        public let target: Double

        public init(current: Double, target: Double) {
            self.current = current
            self.target = target
        }
    }

    /// Filament in the printer.
    public struct Tray: Sendable, Equatable, Identifiable {
        public let id: Int
        /// As on the printer, for example "A1".
        public let label: String
        /// For example "PLA"; nil when it is empty.
        public let material: String?
        /// What the spool says it is, for example "Bambu PLA Basic". nil when the printer does not know more than the material.
        public let product: String?
        /// "RRGGBB".
        public let color: String?
        /// What is left on the spool, 0 to 1. nil when the printer does not know.
        public let remaining: Double?

        public init(id: Int, label: String, material: String?, product: String? = nil, color: String?, remaining: Double? = nil) {
            self.product = product
            self.remaining = remaining
            self.id = id
            self.label = label
            self.material = material
            self.color = color
        }
    }

    /// A box that holds several spools, or the holder outside of the printer.
    public struct FilamentUnit: Sendable, Equatable, Identifiable {
        public let id: Int
        /// As on the printer, for example "AMS-B".
        public let label: String
        /// IDs of `trays`, in their order.
        public let trays: [Int]
        /// How damp it is inside, 0 to 1. nil when the printer does not know.
        public let humidity: Double?
        /// An index of `nozzles`: where the filament goes. nil when there is only one, or when it can go to any.
        public let nozzle: Int?
        /// Set while it dries its filament.
        public let drying: Drying?

        public init(id: Int, label: String, trays: [Int], humidity: Double? = nil, nozzle: Int? = nil, drying: Drying? = nil) {
            (self.id, self.label, self.trays, self.humidity, self.nozzle, self.drying) = (id, label, trays, humidity, nozzle, drying)
        }
    }

    public struct Drying: Sendable, Equatable {
        /// What it heats to, in degrees. nil when the printer does not say.
        public let temperature: Double?
        /// Seconds.
        public let remaining: Double?

        public init(temperature: Double?, remaining: Double?) { (self.temperature, self.remaining) = (temperature, remaining) }
    }

    public struct Nozzle: Sendable, Equatable {
        public var temperature: Temperature
        /// Its size and kind, for people, for example "0.4 mm, hardened steel".
        public var kind: String?

        public init(_ temperature: Temperature, kind: String? = nil) { (self.temperature, self.kind) = (temperature, kind) }
    }

    public var activity: Activity
    public var job: String?
    /// 0 to 1.
    public var progress: Double?
    /// Seconds.
    public var remaining: Double?
    public var layer: Int?
    public var layerCount: Int?
    public var nozzle: Temperature?
    public var bed: Temperature?
    public var chamber: Temperature?
    public var trays: [Tray] = []
    /// How `trays` are grouped. Empty when the printer does not say.
    public var units: [FilamentUnit] = []
    /// IDs of the trays whose filament is in a nozzle now.
    public var loaded: Set<Int> = []
    /// All nozzles, from the left to the right as a person sees them. `nozzle` is the one in use. Empty when nobody knows more than that.
    public var nozzles: [Nozzle] = []
    /// 0 to 1, for each fan the printer tells about.
    public var fans: [PrinterFan: Double] = [:]
    public var isLightOn: Bool?
    public var speed: PrintSpeed?
    /// What can be set by hand now. Empty while nobody knows, and then the app shows no controls.
    public var controls = PrinterControls()

    public init(_ activity: Activity) { self.activity = activity }

    /// A new print can start.
    public var isFree: Bool {
        switch activity {
        case .idle, .finished, .failed: true
        case .connecting, .offline, .preparing, .printing, .paused: false
        }
    }
}

public enum PrinterFan: String, Sendable, CaseIterable {
    /// On the toolhead, for the print itself.
    case part
    /// Beside the plate.
    case auxiliary
    /// Blows the air out of the chamber.
    case chamber
}

/// How fast a print goes on, as the printers of Bambu Lab name it. The raw values are theirs.
public enum PrintSpeed: Int, Sendable, CaseIterable {
    case silent = 1, standard, sport, ludicrous
}

public enum PrinterAxis: Sendable, CaseIterable { case x, y, z }

/// What a person can do with a printer by hand, and the limits. The client knows the model, so the app asks nobody else.
public struct PrinterControls: Sendable, Equatable {
    /// The highest temperature in degrees. nil when it cannot be set.
    public var nozzle: Double?
    public var bed: Double?
    public var chamber: Double?
    public var fans: Set<PrinterFan> = []
    public var hasLight = false
    /// Only while it prints.
    public var hasSpeed = false
    /// Moving and homing. False while it prints, because that would ruin the print.
    public var canMove = false
    /// Nozzles whose filament can be pushed and pulled: none while it prints, and none that is too cold for that.
    public var extruding: Set<Int> = []
    /// Trays whose filament can be brought into the nozzle now, and out of it. None while it prints or changes filament.
    public var loading: Set<Int> = []
    public var unloading: Set<Int> = []
    /// By the ID of the unit: those that can begin to dry now.
    public var drying: [Int: PrinterDryingLimits] = [:]
    /// Units with a heater that cannot dry now, and why, in English.
    public var dryingObstacles: [Int: String] = [:]
    public var stopsDrying: Set<Int> = []

    public init() {}
    public var isEmpty: Bool { self == PrinterControls() }
}

/// What a unit can be told to do with damp filament.
public struct PrinterDryingLimits: Sendable, Equatable {
    public var temperature: ClosedRange<Double>
    public var hours: ClosedRange<Int>
    /// For what is in the unit: the filament that softens first decides.
    public var usualTemperature: Double
    public var usualHours: Int
    /// The unit can turn the spools meanwhile.
    public var canRotate: Bool

    public init(temperature: ClosedRange<Double>, hours: ClosedRange<Int>, usualTemperature: Double, usualHours: Int, canRotate: Bool) {
        (self.temperature, self.hours, self.usualTemperature, self.usualHours, self.canRotate) = (temperature, hours, usualTemperature, usualHours, canRotate)
    }
}

/// An order about the spools. What `PrinterState.controls` does not allow fails with `.notAllowed`, and nothing is sent.
public enum FilamentCommand: Sendable, Equatable {
    /// From this tray into its nozzle. What is in there goes out first. The printer heats the nozzle by itself.
    case load(tray: Int)
    case unload(tray: Int)
    case dry(unit: Int, temperature: Double, hours: Int, rotates: Bool)
    case stopDrying(unit: Int)
}

/// An order for the hands-on controls. Each is checked by the client once more: what `PrinterState.controls` does not allow fails with
/// `.notAllowed`, and nothing is sent.
public enum PrinterCommand: Sendable, Equatable {
    /// Degrees; 0 turns the heater off. The nozzle is an index of `PrinterState.nozzles`.
    case nozzleTemperature(Double, nozzle: Int)
    case bedTemperature(Double)
    case chamberTemperature(Double)
    /// 0 to 1.
    case fan(PrinterFan, Double)
    case light(Bool)
    case speed(PrintSpeed)
    /// All axes.
    case home
    /// Millimetres from where it is now. Up is more Z: the distance between nozzle and plate grows.
    case move(PrinterAxis, Double)
    /// Millimetres of filament; less than 0 pulls it back.
    case extrude(Double, nozzle: Int)
}

public struct PrinterError: Error, Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        /// Nobody answers at the address.
        case unreachable
        case wrongCredentials
        /// The printer answers but refuses, for example because Developer Mode is off.
        case notAllowed
        /// The certificate is unknown or has changed. A person has to compare and confirm it.
        case untrustedCertificate(fingerprint: String)
        case busy
        case storageFull
        /// The connection broke off. What was sent is not usable.
        case interrupted
        case rejected
        case canceled
    }

    public let kind: Kind
    /// For the user, in English.
    public let message: String

    public init(_ kind: Kind, _ message: String) {
        self.kind = kind
        self.message = message
    }
}

/// How a file is printed.
public struct PrintOptions: Sendable, Equatable {
    public var startsPrinting = false
    public var levelsBed = true
    public var calibratesFlow = false
    public var recordsTimelapse = false
    /// The tray for each filament slot of the plate; nil for slots the print does not use.
    public var trays: [Int?] = []

    public init() {}
}

/// An open connection to one printer.
public protocol PrinterConnection: Actor {
    /// Connects and asks who it is. Checks address, credentials and certificate.
    func identify() async throws(PrinterError) -> PrinterIdentity
    /// The state now and every change, until the caller stops listening. Reconnects by itself. Only for printers with the
    /// ability `.status`.
    func states() -> AsyncStream<PrinterState>
    /// Sends a file under this name, and starts it if the options say so. `progress` goes from 0 to 1, on any thread.
    /// Cancelling the task stops sending; the printer then has no usable file.
    func send(_ file: URL, as name: String, options: PrintOptions, progress: @escaping @Sendable (Double) -> Void) async throws(PrinterError)
    func pause() async throws(PrinterError)
    func resume() async throws(PrinterError)
    func stop() async throws(PrinterError)
    /// An order from the hands-on controls. Returns when the printer has taken it. The effect comes with `states()`.
    func perform(_ command: PrinterCommand) async throws(PrinterError)
    /// The same for the spools. Returns when the printer has begun: loading takes minutes, and `states()` tells how it goes on.
    func perform(_ command: FilamentCommand) async throws(PrinterError)
}

extension PrinterConnection {
    /// For clients without these controls. Their states have no `controls`, so the app never asks.
    public func perform(_ command: PrinterCommand) async throws(PrinterError) {
        throw PrinterError(.notAllowed, "This app cannot control this printer by hand.")
    }

    public func perform(_ command: FilamentCommand) async throws(PrinterError) {
        throw PrinterError(.notAllowed, "This app cannot control this printer by hand.")
    }
}

/// Makes connections. The app has one.
public protocol PrinterService: Sendable {
    func connection(to printer: Printer, secret: PrinterSecret) -> any PrinterConnection
}
