import Dispatch
import Foundation
import Synchronization
import dnssd

/// Asks where a service is. Network.framework tells that only by connecting to it.
///
/// The question stays open until the answer comes or nobody wants it any more. Used on one queue, where the answer arrives too.
final class BonjourQuestion {
    struct Answer: Sendable {
        /// "octopi.local."
        let host: String
        let port: UInt16
    }

    private static let count = Atomic(0)

    let number = BonjourQuestion.count.add(1, ordering: .relaxed).newValue
    private let service, type, domain: String
    private let interface: UInt32
    private let queue: DispatchQueue
    private let answer: @Sendable (Int, Answer?) -> Void
    private var reference: DNSServiceRef?

    /// - Parameter answer: gets the number of the question, and nil when it cannot be answered.
    init(_ service: String, _ type: String, _ domain: String, isOnlyThisDevice: Bool, on queue: DispatchQueue, answer: @escaping @Sendable (Int, Answer?) -> Void) {
        self.service = service
        self.type = type
        self.domain = domain
        interface = isOnlyThisDevice ? if_nametoindex("lo0") : 0
        self.queue = queue
        self.answer = answer
    }

    /// Has to be kept until the answer comes.
    func start() {
        let error = DNSServiceResolve(&reference, 0, interface, service, type, domain, { _, _, _, error, _, host, port, _, _, context in
            guard let context else { return }
            let question = Unmanaged<BonjourQuestion>.fromOpaque(context).takeUnretainedValue()
            let isAnswer = error == DNSServiceErrorType(kDNSServiceErr_NoError)
            question.answer(question.number, isAnswer ? host.map { Answer(host: String(cString: $0), port: UInt16(bigEndian: port)) } : nil)
        }, Unmanaged.passUnretained(self).toOpaque())
        if error == DNSServiceErrorType(kDNSServiceErr_NoError), DNSServiceSetDispatchQueue(reference, queue) == DNSServiceErrorType(kDNSServiceErr_NoError) { return }
        cancel()
        queue.async { [number, answer] in answer(number, nil) }
    }

    /// Nothing arrives after this.
    func cancel() {
        if let reference { DNSServiceRefDeallocate(reference) }
        reference = nil
    }

    deinit { cancel() }
}
