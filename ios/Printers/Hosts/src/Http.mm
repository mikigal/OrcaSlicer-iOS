// Upstream's class for HTTP requests, with NSURLSession instead of libcurl. Three things are different on purpose:
// - Certificates are checked. One that the system does not trust is only accepted when a person has confirmed exactly this one.
// - Redirects are only followed on the same server, or to its safe connection. So no login or file goes to another one.
// - Nothing waits without an end.
#include "operation.hpp"

#include <slic3r/Utils/Http.hpp>

#include <boost/algorithm/string/case_conv.hpp>
#include <boost/algorithm/string/predicate.hpp>
#include <boost/filesystem/operations.hpp>
#include <boost/log/trivial.hpp>
#include <boost/nowide/convert.hpp>

#include <chrono>
#include <condition_variable>
#include <mutex>
#include <thread>
#include <vector>

#import <CommonCrypto/CommonDigest.h>
#import <Foundation/Foundation.h>
#import <Security/Security.h>

using Clock = std::chrono::steady_clock;
using hosts::Operation;
using hosts::Problem;

static NSString *to_ns(const std::string &text)
{
    return [[NSString alloc] initWithBytes:text.data() length:text.size() encoding:NSUTF8StringEncoding];
}

// Headers go out as Latin-1. So with one letter for each byte, UTF-8 arrives as it is, like from libcurl.
static NSString *to_header(const std::string &text)
{
    return [[NSString alloc] initWithBytes:text.data() length:text.size() encoding:NSISOLatin1StringEncoding];
}

static std::string from_ns(NSString *text)
{
    return text == nil ? std::string() : std::string(text.UTF8String);
}

static double seconds_since(Clock::time_point time)
{
    return std::chrono::duration<double>(Clock::now() - time).count();
}

// --- What is sent ----------------------------------------------------------------------------------------------------

namespace {

struct FileProblem : std::runtime_error
{
    using std::runtime_error::runtime_error;
};

// Texts and parts of files, one after the other.
class Body
{
public:
    void add(std::string text)
    {
        m_size += text.size();
        m_parts.push_back({std::move(text), {}, 0, 0});
    }
    // `length` 0 means until the end.
    void add(const boost::filesystem::path &file, uint64_t offset, uint64_t length)
    {
        boost::system::error_code error;
        const uint64_t            size = boost::filesystem::file_size(file, error);
        if (error || offset > size || length > size - offset)
            throw FileProblem("The file cannot be read.");
        if (length == 0)
            length = size - offset;
        m_size += length;
        m_has_file = true;
        m_parts.push_back({{}, file, offset, length});
    }

    uint64_t size() const { return m_size; }
    bool     has_file() const { return m_has_file; }

    // Returns 0 at the end.
    size_t read(char *buffer, size_t count)
    {
        while (m_part < m_parts.size()) {
            const Part    &part   = m_parts[m_part];
            const uint64_t length = part.file.empty() ? part.text.size() : part.length;
            const size_t   now    = size_t(std::min<uint64_t>(count, length - m_done));
            if (now == 0) {
                ++m_part;
                m_done = 0;
                m_stream.close();
                continue;
            }
            if (part.file.empty()) {
                std::memcpy(buffer, part.text.data() + m_done, now);
            } else {
                if (!m_stream.is_open()) {
                    m_stream.open(part.file, std::ios::binary);
                    m_stream.seekg(std::streamoff(part.offset));
                }
                if (!m_stream.read(buffer, std::streamsize(now)))
                    throw FileProblem("The file cannot be read.");
            }
            m_done += now;
            return now;
        }
        return 0;
    }

    std::string text() // the rest as a whole
    {
        std::string text(size_t(m_size), '\0');
        size_t      at = 0;
        while (const size_t count = read(text.data() + at, text.size() - at))
            at += count;
        return text;
    }

private:
    struct Part
    {
        std::string             text;
        boost::filesystem::path file;
        uint64_t                offset;
        uint64_t                length;
    };
    std::vector<Part>           m_parts;
    uint64_t                    m_size     = 0;
    bool                        m_has_file = false;
    size_t                      m_part     = 0;
    uint64_t                    m_done     = 0; // of the current part
    boost::filesystem::ifstream m_stream;
};

struct FormPart
{
    std::string             name;
    std::string             text;
    boost::filesystem::path file; // instead of the text
    std::string             filename;
    std::string             type;
    uint64_t                offset;
    uint64_t                length;
};

struct Answer
{
    unsigned                           status = 0;
    std::string                        body;
    std::map<std::string, std::string> headers; // names in lower case
    Problem                            problem = Problem::None;
    std::string                        text;  // for people
    std::string                        error; // as libcurl calls it, because upstream looks for these texts
};

} // namespace

// --- One request at a time, as NSURLSession tells about it -----------------------------------------------------------

@interface HostTransfer : NSObject <NSURLSessionDataDelegate> {
@public
    std::mutex              mutex;
    std::condition_variable changed;
    // All of this is for the task with this number. What an older one still has to say is not interesting.
    NSUInteger              number;
    std::string             certificate; // confirmed by a person
    std::string             rejected_certificate;
    bool                    only_confirmed; // the system does not trust it, but a person does
    uint64_t                sent;
    uint64_t                expected;
    size_t                  limit;
    bool                    too_long;
    NSHTTPURLResponse      *login;  // the answer 401, while NSURLSession thinks about another try
    bool                    resent; // NSURLSession wants to send the body again
    bool                    finished;
    std::string             body;
    NSHTTPURLResponse      *response;
    NSError                *error;
}
@end

static std::string fingerprint_of(SecTrustRef trust)
{
    NSArray *chain = CFBridgingRelease(SecTrustCopyCertificateChain(trust));
    if (chain.count == 0)
        return {};
    NSData       *data = CFBridgingRelease(SecCertificateCopyData((__bridge SecCertificateRef) chain[0]));
    unsigned char bytes[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes, CC_LONG(data.length), bytes);
    std::string text;
    char        digits[4];
    for (const unsigned char byte : bytes) {
        std::snprintf(digits, sizeof(digits), "%s%02X", text.empty() ? "" : ":", byte);
        text += digits;
    }
    return text;
}

@implementation HostTransfer

- (void)URLSession:(NSURLSession *)session
                 task:(NSURLSessionTask *)task
  didReceiveChallenge:(NSURLAuthenticationChallenge *)challenge
    completionHandler:(void (^)(NSURLSessionAuthChallengeDisposition, NSURLCredential *))answer
{
    if (![challenge.protectionSpace.authenticationMethod isEqualToString:NSURLAuthenticationMethodServerTrust]) {
        // A login. We send our own, so this one was not accepted. Go on without one, and the answer with its text arrives. Only
        // after a file it does not, because NSURLSession would send that again for it.
        {
            std::lock_guard<std::mutex> lock(mutex);
            if (task.taskIdentifier == number && [challenge.failureResponse isKindOfClass:NSHTTPURLResponse.class])
                login = (NSHTTPURLResponse *) challenge.failureResponse;
        }
        answer(NSURLSessionAuthChallengePerformDefaultHandling, nil);
        return;
    }
    SecTrustRef       trust       = challenge.protectionSpace.serverTrust;
    const std::string fingerprint = trust == nullptr ? std::string() : fingerprint_of(trust);
    std::string       confirmed;
    {
        std::lock_guard<std::mutex> lock(mutex);
        confirmed = certificate;
    }
    const bool trusted  = trust != nullptr && SecTrustEvaluateWithError(trust, nullptr);
    const bool accepted = trusted || (trust != nullptr && !fingerprint.empty() && fingerprint == confirmed);
    if (accepted) {
        std::lock_guard<std::mutex> lock(mutex);
        only_confirmed = !trusted;
        answer(NSURLSessionAuthChallengeUseCredential, [NSURLCredential credentialForTrust:trust]);
        return;
    }
    {
        std::lock_guard<std::mutex> lock(mutex);
        rejected_certificate = fingerprint.empty() ? "unknown" : fingerprint;
    }
    answer(NSURLSessionAuthChallengeCancelAuthenticationChallenge, nil);
}

- (void)URLSession:(NSURLSession *)session
                          task:(NSURLSessionTask *)task
    willPerformHTTPRedirection:(NSHTTPURLResponse *)redirect
                    newRequest:(NSURLRequest *)request
             completionHandler:(void (^)(NSURLRequest *))answer
{
    answer(nil); // perform() decides
}

- (void)URLSession:(NSURLSession *)session
                 task:(NSURLSessionTask *)task
    needNewBodyStream:(void (^)(NSInputStream *))answer
{
    {
        std::lock_guard<std::mutex> lock(mutex);
        if (task.taskIdentifier == number) {
            resent = true;
            changed.notify_all();
        }
    }
    answer(nil); // the first part of the file is gone already, and the app decides whether to start again
}

- (void)URLSession:(NSURLSession *)session
                        task:(NSURLSessionTask *)task
             didSendBodyData:(int64_t)count
              totalBytesSent:(int64_t)total
    totalBytesExpectedToSend:(int64_t)all
{
    std::lock_guard<std::mutex> lock(mutex);
    if (task.taskIdentifier != number)
        return;
    sent = uint64_t(total);
    changed.notify_all();
}

- (void)URLSession:(NSURLSession *)session
              dataTask:(NSURLSessionDataTask *)task
    didReceiveResponse:(NSURLResponse *)answered
     completionHandler:(void (^)(NSURLSessionResponseDisposition))answer
{
    {
        std::lock_guard<std::mutex> lock(mutex);
        if (task.taskIdentifier == number && [answered isKindOfClass:NSHTTPURLResponse.class]) {
            response = (NSHTTPURLResponse *) answered;
            expected = answered.expectedContentLength > 0 ? uint64_t(answered.expectedContentLength) : 0;
            body.clear();
            changed.notify_all();
        }
    }
    answer(NSURLSessionResponseAllow);
}

- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task didReceiveData:(NSData *)data
{
    std::lock_guard<std::mutex> lock(mutex);
    if (task.taskIdentifier != number)
        return;
    if (body.size() + data.length > limit) {
        too_long = true;
        [task cancel];
    } else {
        [data enumerateByteRangesUsingBlock:^(const void *bytes, NSRange range, BOOL *) {
            self->body.append(static_cast<const char *>(bytes), range.length);
        }];
    }
    changed.notify_all();
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)problem
{
    std::lock_guard<std::mutex> lock(mutex);
    if (task.taskIdentifier != number)
        return;
    error    = problem;
    finished = true;
    changed.notify_all();
}

@end

// --- Upstream's class ------------------------------------------------------------------------------------------------

namespace Slic3r {

static std::map<std::string, std::string> s_extra_headers;
static std::mutex                         s_mutex;

struct Http::priv
{
    static constexpr size_t DEFAULT_SIZE_LIMIT = 16 * 1024 * 1024; // the answers that are read are short
    static constexpr int    MOST_REDIRECTS     = 5;

    std::string                                      url;
    std::string                                      method = "GET";
    std::vector<std::pair<std::string, std::string>> headers;
    std::vector<FormPart>                            form;
    std::string                                      text_body;
    boost::filesystem::path                          file_body;
    long                                             timeout_connect = 0; // seconds; 0 is the default
    long                                             timeout_max     = 0; // 0 is without
    size_t                                           limit           = 0;
    enum { NoLogin, Basic, Digest }                  login = NoLogin;
    std::string                                      user;
    std::string                                      password;
    std::atomic<bool>                                cancel{false};
    std::thread                                      thread;
    CompleteFn                                       completefn;
    ErrorFn                                          errorfn;
    ProgressFn                                       progressfn;
    IPResolveFn                                      ipresolvefn;
    HeaderCallbackFn                                 headerfn;

    NSURLSession *session  = nil;
    HostTransfer *transfer = nil;

    explicit priv(std::string url) : url(std::move(url)) {}
    ~priv() { [session invalidateAndCancel]; }

    void        perform();
    Answer      follow(Operation &operation);
    Answer      log_in(Operation &operation, NSURL *target, const std::string &method);
    Answer      request(Operation &operation, NSURL *target, const std::string &method, const std::string &authorization);
    std::string real_method() const;
    Body        make_body(std::string &type) const;
};

// A request with a body is never a GET, even if it started as one. So it is with libcurl.
std::string Http::priv::real_method() const
{
    return method == "GET" && (!form.empty() || !text_body.empty()) ? "POST" : method;
}

static std::string form_quoted(const std::string &text)
{
    std::string result;
    for (const char c : text)
        result += c == '"' ? std::string("%22") : c == '\r' ? std::string("%0D") : c == '\n' ? std::string("%0A") : std::string(1, c);
    return result;
}

Body Http::priv::make_body(std::string &type) const
{
    Body body;
    if (!form.empty()) {
        const std::string boundary = "------------------------" + from_ns([NSUUID.UUID.UUIDString stringByReplacingOccurrencesOfString:@"-" withString:@""]);
        type                       = "multipart/form-data; boundary=" + boundary;
        for (const FormPart &part : form) {
            std::string head = "--" + boundary + "\r\nContent-Disposition: form-data; name=\"" + form_quoted(part.name) + "\"";
            if (!part.filename.empty())
                head += "; filename=\"" + form_quoted(part.filename) + "\"";
            if (!part.type.empty())
                head += "\r\nContent-Type: " + part.type;
            body.add(head + "\r\n\r\n");
            if (part.file.empty())
                body.add(part.text);
            else
                body.add(part.file, part.offset, part.length);
            body.add("\r\n");
        }
        body.add("--" + boundary + "--\r\n");
    } else if (!text_body.empty()) {
        type = "application/x-www-form-urlencoded";
        body.add(text_body);
    } else if (!file_body.empty()) {
        body.add(file_body, 0, 0);
    }
    return body;
}

static std::string error_as_curl(const char *name)
{
    return std::string("curl:") + name;
}

static std::string host_of(NSURL *url)
{
    return from_ns(url.host);
}

static int port_of(NSURL *url)
{
    return url.port != nil ? url.port.intValue : [url.scheme.lowercaseString isEqualToString:@"https"] ? 443 : 80;
}

static std::string server_of(NSURL *url)
{
    return boost::to_lower_copy(from_ns(url.scheme) + "://" + host_of(url) + ":" + std::to_string(port_of(url)));
}

// The path with the query, exactly as it is sent.
static std::string target_of(NSURL *url)
{
    NSURLComponents *parts = [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:YES];
    std::string      path  = from_ns(parts.percentEncodedPath);
    if (path.empty())
        path = "/";
    if (parts.percentEncodedQuery != nil)
        path += "?" + from_ns(parts.percentEncodedQuery);
    return path;
}

// App Transport Security: iOS itself only allows plain HTTP and confirmed certificates for IP addresses, names without a point and
// names that end with ".local".
static void describe_error(NSError *error, const std::string &host, bool sending, bool only_confirmed, Answer &answer)
{
    const NSInteger code = [error.domain isEqualToString:NSURLErrorDomain] ? error.code : 0;
    switch (code) {
    case NSURLErrorCannotFindHost:
    case NSURLErrorDNSLookupFailed:
        answer.problem = Problem::Unreachable;
        answer.error   = error_as_curl("Couldn't resolve host name");
        answer.text    = "There is no device with the name " + host + " in this network.";
        return;
    case NSURLErrorCannotConnectToHost:
        answer.problem = Problem::Unreachable;
        answer.text    = "Nobody answers at " + host + ".";
        break;
    case NSURLErrorAppTransportSecurityRequiresSecureConnection:
        answer.problem = Problem::NotAllowed;
        answer.text    = "iOS does not allow an unencrypted connection to " + host + ". Use the IP address of the printer.";
        break;
    case NSURLErrorSecureConnectionFailed:
    case NSURLErrorServerCertificateHasBadDate:
    case NSURLErrorServerCertificateUntrusted:
    case NSURLErrorServerCertificateHasUnknownRoot:
    case NSURLErrorServerCertificateNotYetValid:
        answer.problem = only_confirmed ? Problem::NotAllowed : Problem::Unreachable;
        answer.text    = only_confirmed ?
                             "iOS does not accept the certificate of " + host + " for this name. Use the IP address of the printer." :
                             "No safe connection to " + host + " is possible. If the printer has none, use the address without https://.";
        break;
    case NSURLErrorNotConnectedToInternet: {
        // So iOS answers when a person has not allowed the app to find devices in the home network.
        NSString *path = [error.userInfo[@"_NSURLErrorNWPathKey"] description];
        if ([path containsString:@"ocal network prohibited"]) {
            answer.problem = Problem::NotAllowed;
            answer.text    = "The app has no permission for devices in this network. Allow it in Settings, under Privacy & Security, Local Network.";
        } else {
            answer.problem = Problem::Unreachable;
            answer.text    = "There is no network connection.";
        }
        break;
    }
    case NSURLErrorNetworkConnectionLost:
    case NSURLErrorRequestBodyStreamExhausted:
    case NSURLErrorCannotParseResponse:
    case NSURLErrorBadServerResponse:
        answer.problem = Problem::Interrupted;
        answer.error   = error_as_curl("Connection was reset");
        answer.text    = sending ? "The connection to " + host + " broke off while sending." :
                                   host + " closed the connection without an answer.";
        return;
    default:
        answer.problem = sending ? Problem::Interrupted : Problem::Unreachable;
        answer.text    = sending ? "The connection to " + host + " broke off while sending." : "Nobody answers at " + host + ".";
        break;
    }
    answer.error = error_as_curl("Couldn't connect to server");
}

// One request and its answer, whatever that is.
Answer Http::priv::request(Operation &operation, NSURL *target, const std::string &method, const std::string &authorization)
{
    const std::string host = host_of(target);
    const std::string path = from_ns(target.path);
    const std::string nobody = "Nobody answers at " + host + "." +
                               ([target.scheme isEqualToString:@"https"] ? " If the printer has no safe connection, use the address without https://." : "");
    Answer            answer;

    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:target];
    request.HTTPMethod           = to_ns(method);
    for (const auto &[name, value] : headers) {
        if (value.find_first_of("\r\n") != std::string::npos) {
            answer.problem = Problem::Address;
            answer.text = answer.error = "The name or the login has a character that cannot be sent.";
            return answer;
        }
        [request setValue:to_header(value) forHTTPHeaderField:to_header(name)];
    }
    if (!authorization.empty())
        [request setValue:to_header(authorization) forHTTPHeaderField:@"Authorization"];

    std::string    type;
    Body           body = make_body(type);
    const uint64_t size = body.size();
    if (!type.empty() && [request valueForHTTPHeaderField:@"Content-Type"] == nil)
        [request setValue:to_ns(type) forHTTPHeaderField:@"Content-Type"];

    NSOutputStream *output = nil;
    if (body.has_file()) {
        NSInputStream *input = nil;
        [NSStream getBoundStreamsWithBufferSize:1024 * 1024 inputStream:&input outputStream:&output];
        [output open];
        request.HTTPBodyStream = input;
        // With the length, NSURLSession does not send in chunks. Many printers could not read those.
        [request setValue:to_ns(std::to_string(size)) forHTTPHeaderField:@"Content-Length"];
    } else if (method != "GET") {
        const std::string text = body.text();
        request.HTTPBody       = [NSData dataWithBytes:text.data() length:text.size()];
    }

    // A file gets a new connection. The printer can have closed the one before, and a file is only sent once.
    if (session != nil && body.has_file()) {
        [session invalidateAndCancel];
        session = nil;
    }
    if (session == nil) {
        NSURLSessionConfiguration *configuration = NSURLSessionConfiguration.ephemeralSessionConfiguration;
        configuration.URLCache                   = nil;
        configuration.URLCredentialStorage       = nil;
        configuration.HTTPCookieStorage          = nil;
        configuration.HTTPShouldSetCookies       = NO;
        configuration.connectionProxyDictionary  = @{};
        configuration.waitsForConnectivity       = NO;
        configuration.timeoutIntervalForRequest  = 24 * 3600; // request() has its own, finer limits
        configuration.timeoutIntervalForResource = 24 * 3600;
        transfer = [HostTransfer new];
        session  = [NSURLSession sessionWithConfiguration:configuration delegate:transfer delegateQueue:nil];
    }

    NSURLSessionDataTask *task = [session dataTaskWithRequest:request];
    {
        std::lock_guard<std::mutex> lock(transfer->mutex);
        transfer->number      = task.taskIdentifier;
        transfer->certificate = operation.certificate;
        transfer->rejected_certificate.clear();
        transfer->only_confirmed = false;
        transfer->sent     = 0;
        transfer->expected = 0;
        transfer->limit    = limit > 0 ? limit : DEFAULT_SIZE_LIMIT;
        transfer->too_long = transfer->resent = transfer->finished = false;
        transfer->body.clear();
        transfer->response = transfer->login = nil;
        transfer->error    = nil;
    }
    // Also when a callback throws.
    struct Ending
    {
        NSURLSessionDataTask *task;
        NSOutputStream       *output;
        ~Ending()
        {
            [task cancel];
            [output close];
        }
    } ending{task, output};

    const hosts::Patience &patience = operation.patience;
    const double    connect  = timeout_connect > 0 ? double(timeout_connect) : patience.connect;
    const auto      start    = Clock::now();
    auto            last     = start; // when something happened
    auto            reported = start;
    uint64_t        sent = 0, received = 0, written = 0;
    bool            answered = false;
    std::vector<char> buffer;
    size_t            buffer_start = 0;
    [task resume];

    std::unique_lock<std::mutex> lock(transfer->mutex);
    while (!transfer->finished && !(transfer->resent && transfer->response == nil)) {
        // Feed the body.
        bool fed = false;
        if (output != nil && !transfer->response) {
            lock.unlock();
            if (buffer_start == buffer.size() && written < size) {
                buffer.resize(256 * 1024);
                size_t count = 0;
                try {
                    count = body.read(buffer.data(), buffer.size());
                } catch (const FileProblem &problem) {
                    answer.problem = Problem::File;
                    answer.text    = problem.what();
                    answer.error   = "Error reading file for file upload";
                    return answer;
                }
                buffer.resize(count);
                buffer_start = 0;
            }
            if (buffer_start < buffer.size() && output.hasSpaceAvailable) {
                const NSInteger count = [output write:reinterpret_cast<const uint8_t *>(buffer.data() + buffer_start)
                                            maxLength:buffer.size() - buffer_start];
                if (count > 0) {
                    buffer_start += size_t(count);
                    written += uint64_t(count);
                    fed = true;
                }
            }
            if (written == size) {
                [output close];
                ending.output = output = nil;
            }
            lock.lock();
        }

        if (!fed)
            transfer->changed.wait_for(lock, std::chrono::milliseconds(output != nil ? 5 : 50));
        if (transfer->sent != sent || transfer->body.size() != received || (transfer->response != nil) != answered) {
            last     = Clock::now();
            sent     = transfer->sent;
            received = transfer->body.size();
            answered = transfer->response != nil;
        }
        // A refusal before the end of the file. The rest is not sent, and NSURLSession would wait for it.
        if (answered && transfer->response.statusCode >= 300 && sent < size &&
            ((transfer->expected > 0 && received >= transfer->expected) || seconds_since(last) > 1))
            break;

        // Tell about it, and ask whether to go on.
        if (!transfer->finished && seconds_since(reported) >= 0.1) {
            reported = Clock::now();
            if (size > 0 && operation.sending) {
                lock.unlock();
                operation.sending(path, double(sent), double(size), false);
                lock.lock();
            }
            if (progressfn) {
                const std::string nothing;
                const Progress    progress(size_t(transfer->expected), size_t(received), size_t(size), size_t(sent), nothing,
                                           double(sent) / std::max(0.001, seconds_since(start)));
                bool              stop = false;
                lock.unlock();
                progressfn(progress, stop);
                lock.lock();
                if (stop)
                    cancel = true;
            }
        }
        if (cancel || operation.canceled()) {
            answer.problem = Problem::Canceled;
            answer.text    = "Canceled.";
            return answer;
        }

        // Without a body there is no sign of a connection before the answer.
        const double patient = answered || (size > 0 && sent > 0 && sent < size) ? patience.transfer :
                               size > 0 && sent == 0                              ? connect :
                               body.has_file()                                    ? patience.digestion :
                                                                                    connect + patience.answer;
        if (seconds_since(last) > patient || (timeout_max > 0 && seconds_since(start) > double(timeout_max))) {
            const bool begun = answered || sent > 0;
            answer.problem   = begun ? Problem::Interrupted : Problem::Unreachable;
            answer.error     = error_as_curl("Timeout was reached");
            answer.text      = begun ? host + " stopped answering." : nobody;
            return answer;
        }
    }

    if (body.has_file() && transfer->response == nil)
        transfer->response = transfer->login;
    if (!transfer->rejected_certificate.empty()) {
        answer.problem = Problem::Certificate;
        answer.text = answer.error = transfer->rejected_certificate;
        return answer;
    }
    if (transfer->too_long) {
        answer.problem = Problem::TooLong;
        answer.text    = host + " sent an answer that is too long.";
        answer.error   = "HTTP body data size exceeded limit (" + std::to_string(transfer->limit) + " bytes)";
        return answer;
    }
    // Some servers refuse a file early and close the connection. Then there is an answer and an error, and the answer counts. A
    // success that broke off does not.
    const NSInteger status = transfer->response.statusCode;
    if (transfer->error != nil && (transfer->response == nil || status < 400)) {
        describe_error(transfer->error, host, sent > 0 || body.has_file(), transfer->only_confirmed, answer);
        return answer;
    }
    if (transfer->response == nil) {
        answer.problem = Problem::Interrupted;
        answer.error   = error_as_curl("Connection was reset");
        answer.text    = host + " closed the connection without an answer.";
        return answer;
    }
    answer.status = unsigned(status);
    answer.body   = std::move(transfer->body);
    if (size > 0 && operation.sending && status < 300)
        operation.sending(path, double(size), double(size), true);
    for (NSString *name in transfer->response.allHeaderFields)
        answer.headers[boost::to_lower_copy(from_ns(name))] = from_ns([transfer->response.allHeaderFields[name] description]);
    return answer;
}

// The same with a login, when the host class has set one.
Answer Http::priv::log_in(Operation &operation, NSURL *target, const std::string &method)
{
    if (login == NoLogin)
        return request(operation, target, method, {});
    if (login == Basic) {
        const std::string text = user + ":" + password;
        NSData           *data = [NSData dataWithBytes:text.data() length:text.size()];
        return request(operation, target, method, "Basic " + from_ns([data base64EncodedStringWithOptions:0]));
    }

    Operation::Server &server    = operation.servers[server_of(target)];
    const auto         authorize = [&]() -> std::string {
        if (!server.challenge)
            return {};
        const std::string client_nonce = boost::to_lower_copy(from_ns([NSUUID.UUID.UUIDString stringByReplacingOccurrencesOfString:@"-" withString:@""]));
        return answer_challenge(*server.challenge, method, target_of(target), user, password, ++server.logins, client_nonce);
    };
    const auto read = [&](const Answer &answer) {
        const auto header = answer.headers.find("www-authenticate");
        const auto found  = answer.status == 401 && header != answer.headers.end() ? hosts::read_challenge(header->second) : std::nullopt;
        if (!found)
            return false;
        server.challenge = found;
        server.logins    = 0;
        return true;
    };

    // The host classes ask for something small first, so the challenge is known before a file goes out.
    const bool   first  = !server.challenge;
    Answer       answer = request(operation, target, method, authorize());
    if (answer.problem != Problem::None)
        return answer;
    const std::string nonce = server.challenge ? server.challenge->nonce : std::string();
    // A challenge can be too old. The same one again means that the login is wrong.
    if (read(answer) && (first || server.challenge->nonce != nonce))
        answer = request(operation, target, method, authorize());
    return answer;
}

// Upstream leaves some characters in addresses that libcurl sends as they are, such as the quotes around a file name for a Duet.
static std::string without_invalid_characters(const std::string &url)
{
    std::string result;
    for (const unsigned char c : url) {
        if (c > 0x20 && c < 0x7F && std::strchr("\"<>\\^`{|}", c) == nullptr) {
            result += char(c);
        } else {
            char escaped[4];
            std::snprintf(escaped, sizeof(escaped), "%%%02X", c);
            result += escaped;
        }
    }
    return result;
}

// The same with redirects.
Answer Http::priv::follow(Operation &operation)
{
    NSURL *target = [NSURL URLWithString:to_ns(without_invalid_characters(url)) encodingInvalidCharacters:NO];
    if (target == nil || target.host.length == 0 || !([target.scheme isEqualToString:@"http"] || [target.scheme isEqualToString:@"https"])) {
        Answer answer;
        answer.problem = Problem::Address;
        answer.error   = error_as_curl("Couldn't resolve host name");
        answer.text    = "The address is not valid.";
        return answer;
    }
    if (!operation.ports.empty()) { // a test printer
        NSURLComponents *parts = [NSURLComponents componentsWithURL:target resolvingAgainstBaseURL:YES];
        parts.port             = @(std::stoi(Operation::port(std::to_string(port_of(target)))));
        target                 = parts.URL;
    }
    const std::string method = real_method();
    for (int redirects = 0;; ++redirects) {
        const std::string moved = operation.servers[server_of(target)].moved_to;
        if (!moved.empty())
            target = [NSURL URLWithString:to_ns(moved + target_of(target)) encodingInvalidCharacters:NO];

        Answer answer = log_in(operation, target, method);
        if (answer.problem != Problem::None || answer.status < 300 || answer.status >= 400 || answer.status == 304)
            return answer;
        const auto location = answer.headers.find("location");
        if (location == answer.headers.end())
            return answer; // perform() makes an error of it
        NSURL     *next    = [NSURL URLWithString:to_ns(location->second) relativeToURL:target].absoluteURL;
        const bool is_http = [next.scheme.lowercaseString isEqualToString:@"http"] || [next.scheme.lowercaseString isEqualToString:@"https"];
        const bool same    = is_http && boost::iequals(host_of(next), host_of(target));
        const bool safer   = same && [target.scheme isEqualToString:@"http"] && [next.scheme.lowercaseString isEqualToString:@"https"];
        if (!same || !(safer || server_of(next) == server_of(target)) || redirects == MOST_REDIRECTS) {
            answer.problem = Problem::Redirect;
            answer.text = answer.error = redirects == MOST_REDIRECTS ?
                                             host_of(target) + " sends the request in a circle." :
                                             host_of(target) + " sends the request on to another address, " + (next ? server_of(next) : "?") +
                                                 ". Nothing was sent there. If this is right, enter that address for the printer.";
            return answer;
        }
        if (safer && target_of(next) == target_of(target))
            operation.servers[server_of(target)].moved_to = server_of(next);
        target = next;
    }
}

void Http::priv::perform()
{
    @autoreleasepool {
        const std::shared_ptr<Operation> current   = Operation::current();
        const std::shared_ptr<Operation> operation = current ? current : std::make_shared<Operation>(nullptr);
        Answer                           answer;
        try {
            answer = follow(*operation);
        } catch (const FileProblem &problem) {
            answer.problem = Problem::File;
            answer.text    = problem.what();
            answer.error   = "Error reading file for file upload";
        }

        static constexpr size_t LONGEST_BODY = 64 * 1024, MOST_EXCHANGES = 64;
        hosts::Exchange         exchange;
        exchange.path    = url.substr(0, url.find('?'));
        exchange.status  = answer.problem == Problem::None ? answer.status : 0;
        exchange.body    = answer.body.substr(0, LONGEST_BODY);
        exchange.problem = answer.problem;
        exchange.text    = answer.text;
        if (operation->exchanges.size() == MOST_EXCHANGES)
            operation->exchanges.erase(operation->exchanges.begin());
        operation->exchanges.push_back(std::move(exchange));

        if (answer.problem == Problem::Canceled) {
            bool canceled = true;
            if (progressfn)
                progressfn(Progress(0, 0, 0, 0, std::string()), canceled);
        } else if (answer.problem != Problem::None) {
            if (errorfn)
                errorfn(std::move(answer.body), answer.error, 0);
        } else {
            if (headerfn) {
                std::string text;
                for (const auto &[name, value] : answer.headers)
                    text += name + ": " + value + "\r\n";
                headerfn(text);
            }
            if (answer.status == 304 || answer.status / 100 == 2) {
                if (completefn)
                    completefn(std::move(answer.body), answer.status);
            } else if (errorfn) {
                errorfn(std::move(answer.body), std::string(), answer.status);
            }
        }
    }
}

Http::Http(const std::string &url) : p(new priv(url))
{
    std::lock_guard<std::mutex> lock(s_mutex);
    for (const auto &[name, value] : s_extra_headers)
        header(name, value);
}

Http::Http(Http &&other) : p(std::move(other.p)) {}

Http::~Http()
{
    if (p && p->thread.joinable())
        p->thread.detach();
}

Http Http::get(std::string url) { return Http{url}; }

Http Http::post(std::string url)
{
    Http http{url};
    http.p->method = "POST";
    return http;
}

Http Http::put(std::string url)
{
    Http http{url};
    http.p->method = "PUT";
    return http;
}

Http Http::put2(std::string url) { return put(std::move(url)); }

Http Http::patch(std::string url)
{
    Http http{url};
    http.p->method = "PATCH";
    return http;
}

Http Http::del(std::string url)
{
    Http http{url};
    http.p->method = "DELETE";
    return http;
}

void Http::set_extra_headers(std::map<std::string, std::string> headers)
{
    std::lock_guard<std::mutex> lock(s_mutex);
    s_extra_headers.swap(headers);
}

std::map<std::string, std::string> Http::get_extra_headers()
{
    std::lock_guard<std::mutex> lock(s_mutex);
    return s_extra_headers;
}

Http &Http::timeout_connect(long timeout)
{
    p->timeout_connect = std::max(0L, timeout);
    return *this;
}

Http &Http::timeout_max(long timeout)
{
    p->timeout_max = std::max(0L, timeout);
    return *this;
}

Http &Http::size_limit(size_t limit)
{
    p->limit = limit;
    return *this;
}

Http &Http::set_range(const std::string &range) { return header("Range", "bytes=" + range); }

Http &Http::header(std::string name, const std::string &value)
{
    // NSURLSession makes these itself.
    for (const char *own : {"", "Expect", "Connection", "Content-Length"})
        if (boost::iequals(name, own))
            return *this;
    remove_header(name);
    if (!value.empty()) // as libcurl does it
        p->headers.emplace_back(std::move(name), value);
    return *this;
}

Http &Http::headers_reset()
{
    p->headers.clear();
    for (const auto &[name, value] : get_extra_headers())
        header(name, value);
    return *this;
}

Http &Http::remove_header(std::string name)
{
    auto &headers = p->headers;
    headers.erase(std::remove_if(headers.begin(), headers.end(), [&](const auto &header) { return boost::iequals(header.first, name); }),
                  headers.end());
    return *this;
}

Http &Http::auth_digest(const std::string &user, const std::string &password)
{
    p->login    = priv::Digest;
    p->user     = user;
    p->password = password;
    return *this;
}

Http &Http::auth_basic(const std::string &user, const std::string &password)
{
    auth_digest(user, password);
    p->login = priv::Basic;
    return *this;
}

// Certificates are checked in one way only, above.
Http &Http::ca_file(const std::string &) { return *this; }
Http &Http::tls_verify(bool) { return *this; }
bool  Http::ca_file_supported() { return false; }

Http &Http::form_clear()
{
    p->form.clear();
    return *this;
}

Http &Http::form_add(const std::string &name, const std::string &contents)
{
    p->form.push_back({name, contents, {}, {}, {}, 0, 0});
    return *this;
}

Http &Http::form_add_file(const std::string &name, const boost::filesystem::path &path, const std::string &filename,
                          boost::filesystem::ifstream::off_type offset, size_t length)
{
    p->form.push_back({name, {}, path, filename, "application/octet-stream", uint64_t(offset), uint64_t(length)});
    return *this;
}

// Upstream sends the whole path as the name here, which is nobody's business.
Http &Http::form_add_file(const std::string &name, const boost::filesystem::path &path, boost::filesystem::ifstream::off_type offset, size_t length)
{
    return form_add_file(name, path, path.filename().string(), offset, length);
}

Http &Http::form_add_file(const std::wstring &name, const boost::filesystem::path &path, boost::filesystem::ifstream::off_type offset, size_t length)
{
    return form_add_file(boost::nowide::narrow(name), path, offset, length);
}

Http &Http::mime_form_add_text(std::string &name, std::string &value)
{
    p->form.push_back({name, value, {}, {}, "multipart/form-data", 0, 0});
    return *this;
}

Http &Http::mime_form_add_file(std::string &name, const char *path)
{
    p->form.push_back({"file", {}, path, name, "multipart/form-data", 0, 0});
    return *this;
}

// Upstream reads the whole file into memory here.
Http &Http::set_post_body(const boost::filesystem::path &path) { return set_put_body(path); }

Http &Http::set_post_body(const std::string &body)
{
    p->text_body = body;
    return *this;
}

Http &Http::set_put_body(const boost::filesystem::path &path)
{
    p->file_body = path;
    return *this;
}

Http &Http::set_del_body(const std::string &body) { return set_post_body(body); }

Http &Http::on_complete(CompleteFn fn)
{
    p->completefn = std::move(fn);
    return *this;
}

Http &Http::on_error(ErrorFn fn)
{
    p->errorfn = std::move(fn);
    return *this;
}

Http &Http::on_progress(ProgressFn fn)
{
    p->progressfn = std::move(fn);
    return *this;
}

// Never called. Upstream uses the address only to find the printer faster the next time.
Http &Http::on_ip_resolve(IPResolveFn fn)
{
    p->ipresolvefn = std::move(fn);
    return *this;
}

Http &Http::on_header_callback(HeaderCallbackFn fn)
{
    p->headerfn = std::move(fn);
    return *this;
}

Http::Ptr Http::perform()
{
    auto self       = std::make_shared<Http>(std::move(*this));
    self->p->thread = std::thread([self, operation = Operation::current()] {
        const Operation::Scope scope(operation);
        try {
            self->p->perform();
        } catch (const std::exception &exception) { // from a callback
            BOOST_LOG_TRIVIAL(error) << "Http: " << exception.what();
        }
    });
    return self;
}

void Http::perform_sync() { p->perform(); }
void Http::cancel() { p->cancel = true; }

void Http::print() const
{
    BOOST_LOG_TRIVIAL(info) << "Http: " << p->real_method() << " " << p->url.substr(0, p->url.find('?'));
}

std::string Http::tls_global_init() { return {}; }
std::string Http::tls_system_cert_store() { return {}; }

std::string Http::url_encode(const std::string &text)
{
    std::string result;
    char        code[4];
    for (const unsigned char c : text) {
        if (c < 0x80 && (std::isalnum(c) || c == '-' || c == '.' || c == '_' || c == '~')) {
            result += char(c);
        } else {
            std::snprintf(code, sizeof(code), "%%%02X", c);
            result += code;
        }
    }
    return result;
}

std::string Http::url_decode(const std::string &text)
{
    std::string result;
    for (size_t i = 0; i < text.size(); ++i) {
        if (text[i] == '%' && i + 2 < text.size() && std::isxdigit((unsigned char) text[i + 1]) && std::isxdigit((unsigned char) text[i + 2])) {
            result += char(std::stoi(text.substr(i + 1, 2), nullptr, 16));
            i += 2;
        } else {
            result += text[i];
        }
    }
    return result;
}

std::string Http::get_filename_from_url(const std::string &url)
{
    const std::string path  = url.substr(0, url.find('?'));
    const size_t      slash = path.find_last_of('/');
    return path.size() == url.size() || slash == std::string::npos ? std::string() : path.substr(slash + 1);
}

std::string Http::get_host_from_url(const std::string &url, std::string *port)
{
    const std::string whole = url.find("//") == std::string::npos ? "http://" + url : url;
    NSURLComponents  *parts = [NSURLComponents componentsWithString:to_ns(whole) encodingInvalidCharacters:NO];
    if (port != nullptr)
        *port = parts.port != nil ? from_ns(parts.port.stringValue) : std::string();
    return parts.percentEncodedHost.length > 0 ? from_ns(parts.percentEncodedHost) : url;
}

std::string Http::get_host_header_value(const std::string &url)
{
    std::string       port;
    const std::string host = get_host_from_url(url, &port);
    return port.empty() ? host : host + ":" + port;
}

std::ostream &operator<<(std::ostream &os, const Http::Progress &progress)
{
    return os << "Http::Progress(dltotal = " << progress.dltotal << ", dlnow = " << progress.dlnow << ", ultotal = " << progress.ultotal
              << ", ulnow = " << progress.ulnow << ")";
}

} // namespace Slic3r
