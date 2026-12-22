import Foundation
import Synchronization
@testable import GitCockpitCore

/// A GitHub that answers from a closure instead of the network and remembers every request.
/// Each instance has its own session, so tests can run in parallel.
final class StubGitHub: Sendable {
    struct Request: Sendable {
        let method: String
        let url: URL
        let headers: [String: String]
        let body: Data

        /// The JSON body, for comparing single fields.
        var json: [String: Any] {
            (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
        }
        /// "PATCH /repos/me/app/issues/7"
        var summary: String { "\(method) \(url.path)" }
    }

    struct Response: Sendable {
        var status = 200
        var headers: [String: String] = [:]
        var body = "{}"
    }

    private let recorded = Mutex<[Request]>([])
    private let answer: @Sendable (Request) -> Response
    let client: GitHubAPIClient

    init(_ answer: @escaping @Sendable (Request) -> Response) {
        self.answer = answer
        let id = UUID().uuidString
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        configuration.httpAdditionalHeaders = [StubProtocol.header: id]
        client = GitHubAPIClient(session: URLSession(configuration: configuration))
        StubProtocol.stubs.withLock { $0[id] = self }
    }

    var requests: [Request] { recorded.withLock { $0 } }

    fileprivate func respond(to request: Request) -> Response {
        recorded.withLock { $0.append(request) }
        return answer(request)
    }

    static func issue(_ number: Int, _ state: IssueState) -> String {
        """
        {"number": \(number), "title": "Issue \(number)", "state": "\(state.rawValue)",
         "html_url": "https://github.com/me/app/issues/\(number)"}
        """
    }
}

private final class StubProtocol: URLProtocol {
    static let header = "X-Stub"
    static let stubs = Mutex<[String: StubGitHub]>([:])

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url,
              let id = request.value(forHTTPHeaderField: Self.header),
              let stub = Self.stubs.withLock({ $0[id] })
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        let response = stub.respond(to: StubGitHub.Request(
            method: request.httpMethod ?? "GET", url: url,
            headers: request.allHTTPHeaderFields ?? [:], body: Self.body(of: request)
        ))
        guard let http = HTTPURLResponse(
            url: url, statusCode: response.status, httpVersion: nil, headerFields: response.headers
        ) else { return }
        client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(response.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    /// URLSession hands a body to protocols as a stream.
    private static func body(of request: URLRequest) -> Data {
        guard let stream = request.httpBodyStream else { return request.httpBody ?? Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4_096)
        while true {
            let count = unsafe stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { return data }
            data.append(contentsOf: buffer[..<count])
        }
    }
}
