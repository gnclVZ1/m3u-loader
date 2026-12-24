import Foundation

/// Reads a whole address into memory, up to a limit: the address of a live stream, typed by mistake, never ends.
final class Fetch: NSObject, URLSessionDataDelegate {
    #if os(macOS)
    static let agent = "M3ULoader/1.0 (Mac)"
    #else
    static let agent = "M3ULoader/1.0 (iPhone)"
    #endif

    static var configuration: URLSessionConfiguration {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 15
        c.httpAdditionalHeaders = ["User-Agent": agent]
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        return c
    }

    static func data(from url: URL) async throws -> Data {
        let fetch = Fetch()
        let patient = configuration
        // Some servers think for a while before they send a long list.
        patient.timeoutIntervalForRequest = 40
        let session = URLSession(configuration: patient, delegate: fetch, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        do {
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { fetch.done = $0; session.dataTask(with: url).resume() }
            } onCancel: { session.invalidateAndCancel() }
        } catch { throw problem(error) }
    }

    private static let limit = 64 << 20
    private var done: CheckedContinuation<Data, Error>?
    private var bytes = Data()

    private func finish(_ result: Result<Data, Error>) { done?.resume(with: result); done = nil }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        if let p = Self.problem(response) { finish(.failure(p)); completionHandler(.cancel) } else { completionHandler(.allow) }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        bytes.append(data)
        if bytes.count > 4 * 188, bytes[0] == 0x47, bytes[188] == 0x47, bytes[376] == 0x47 {
            finish(.failure(Problem("That address is a single stream, not a playlist.")))
            dataTask.cancel()
        } else if bytes.count > Self.limit {
            finish(.failure(Problem("The file is larger than \(Self.limit >> 20) MB.")))
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        finish(error.map { .failure($0) } ?? .success(bytes))
    }

    /// What a refusal means, or nil when the server agreed.
    static func problem(_ response: URLResponse) -> Problem? {
        guard let code = (response as? HTTPURLResponse)?.statusCode, !(200...299).contains(code) else { return nil }
        switch code {
        case 401, 403: return Problem("The server refused access (HTTP \(code)). Check the login, or whether it is in use on another device.")
        case 404, 410: return Problem("There is nothing at that address any more (HTTP \(code)).")
        default: return Problem("The server answered with an error (HTTP \(code)).")
        }
    }

    static func problem(_ error: Error) -> Error {
        guard let e = error as? URLError else { return error }
        switch e.code {
        case .cancelled: return CancellationError()
        case .notConnectedToInternet, .dataNotAllowed: return Problem("There is no internet connection.")
        case .cannotFindHost, .dnsLookupFailed: return Problem("Can't find that server. Check the address and your connection.")
        case .cannotConnectToHost: return Problem("Can't connect to the server. Is it running?")
        case .timedOut: return Problem("The server took too long to answer.")
        case .networkConnectionLost: return Problem("The connection was cut.")
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid:
            return Problem("The secure connection to the server failed.")
        default: return Problem("The network gave an error (\(e.code.rawValue)).")
        }
    }
}

extension String {
    /// The address, if it is one this app can open.
    var webAddress: URL? {
        let s = trimmingCharacters(in: .whitespacesAndNewlines)
        guard s.count > 8, let u = URL(string: s), let scheme = u.scheme?.lowercased(), scheme == "http" || scheme == "https", u.host?.isEmpty == false else { return nil }
        return u
    }

    var nonEmpty: String? {
        let s = trimmingCharacters(in: .whitespacesAndNewlines)
        return s.isEmpty ? nil : s
    }
}
