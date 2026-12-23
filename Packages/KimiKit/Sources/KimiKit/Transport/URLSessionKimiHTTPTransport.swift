import Foundation

public final class URLSessionKimiHTTPTransport: KimiHTTPTransport, @unchecked Sendable {
    public let session: URLSession

    public init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            self.session = Self.makeDefaultSession()
        }
    }

    static func makeDefaultSession(timeout: TimeInterval = 35) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = timeout
        return URLSession(configuration: configuration)
    }

    public func perform(_ request: KimiHTTPRequest) async throws -> KimiHTTPResponse {
        var urlRequest = URLRequest(
            url: request.url,
            timeoutInterval: request.timeout > 0 ? request.timeout : 35
        )
        urlRequest.httpMethod = request.method
        for (name, value) in request.headers.sorted(by: { $0.key < $1.key }) {
            urlRequest.setValue(value, forHTTPHeaderField: name)
        }

        let method = request.method.uppercased()
        if let progress = request.uploadProgress {
            return try await performWithProgress(
                request: request,
                urlRequest: urlRequest,
                method: method,
                progress: progress
            )
        }

        let data: Data
        let response: URLResponse
        if let fileURL = request.fileURL {
            (data, response) = try await session.upload(for: urlRequest, fromFile: fileURL)
        } else if method != "GET" && method != "HEAD", let body = request.body {
            (data, response) = try await session.upload(for: urlRequest, from: body)
        } else {
            if let body = request.body {
                urlRequest.httpBody = body
            }
            (data, response) = try await session.data(for: urlRequest)
        }

        guard let httpResponse = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        return makeKimiHTTPResponse(httpResponse: httpResponse, body: data)
    }

    // MARK: - Progress session per upload

    private func performWithProgress(
        request: KimiHTTPRequest,
        urlRequest: URLRequest,
        method: String,
        progress: @escaping @Sendable (Int64, Int64) -> Void
    ) async throws -> KimiHTTPResponse {
        let configuration = (session.configuration.copy() as? URLSessionConfiguration)
            ?? URLSessionConfiguration.ephemeral
        let delegate = UploadProgressDelegate(progress: progress)
        let progressSession = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        delegate.onFinish = { [weak progressSession] in
            progressSession?.finishTasksAndInvalidate()
        }

        let task: URLSessionDataTask
        if let fileURL = request.fileURL {
            task = progressSession.uploadTask(with: urlRequest, fromFile: fileURL)
        } else if method != "GET" && method != "HEAD", let body = request.body {
            task = progressSession.uploadTask(with: urlRequest, from: body)
        } else {
            var getRequest = urlRequest
            getRequest.httpBody = request.body
            task = progressSession.dataTask(with: getRequest)
        }
        delegate.task = task

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                delegate.setContinuation(continuation)
                task.resume()
            }
        } onCancel: {
            delegate.cancel()
        }
    }

}

private func makeKimiHTTPResponse(httpResponse: HTTPURLResponse, body: Data) -> KimiHTTPResponse {
    var headers: [String: String] = [:]
    var setCookieLines: [String] = []
    for (rawKey, rawValue) in httpResponse.allHeaderFields {
        let key = String(describing: rawKey).lowercased()
        let value: String
        if let string = rawValue as? String {
            value = string
            if key == "set-cookie" { setCookieLines.append(string) }
        } else if let values = rawValue as? [String] {
            value = values.joined(separator: ", ")
            if key == "set-cookie" { setCookieLines.append(contentsOf: values) }
        } else {
            value = String(describing: rawValue)
            if key == "set-cookie" { setCookieLines.append(value) }
        }
        headers[key] = value
    }
    return KimiHTTPResponse(
        statusCode: httpResponse.statusCode,
        headers: headers,
        body: body,
        setCookieHeaders: setCookieLines.flatMap { KimiSetCookieParser.split($0) }
    )
}

private final class UploadProgressDelegate: NSObject, URLSessionDataDelegate, URLSessionTaskDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private let progress: @Sendable (Int64, Int64) -> Void
    private var continuation: CheckedContinuation<KimiHTTPResponse, Error>?
    private var resumed = false
    private var data = Data()
    private var httpResponse: HTTPURLResponse?
    weak var task: URLSessionDataTask?
    var onFinish: (() -> Void)?

    init(progress: @escaping @Sendable (Int64, Int64) -> Void) {
        self.progress = progress
    }

    func setContinuation(_ continuation: CheckedContinuation<KimiHTTPResponse, Error>) {
        lock.lock()
        self.continuation = continuation
        lock.unlock()
    }

    func cancel() {
        task?.cancel()
        lock.lock()
        let cont = resumed ? nil : continuation
        resumed = true
        continuation = nil
        let finish = onFinish
        onFinish = nil
        lock.unlock()
        cont?.resume(throwing: CancellationError())
        finish?()
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didSendBodyData bytesSent: Int64,
        totalBytesSent: Int64,
        totalBytesExpectedToSend: Int64
    ) {
        progress(totalBytesSent, totalBytesExpectedToSend)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        lock.lock()
        httpResponse = response as? HTTPURLResponse
        lock.unlock()
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        self.data.append(data)
        lock.unlock()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        guard !resumed else {
            lock.unlock()
            return
        }
        resumed = true
        let cont = continuation
        continuation = nil
        let response = httpResponse ?? (task.response as? HTTPURLResponse)
        let body = data
        let finish = onFinish
        onFinish = nil
        lock.unlock()

        if let error {
            cont?.resume(throwing: error)
        } else if let response {
            cont?.resume(returning: makeKimiHTTPResponse(httpResponse: response, body: body))
        } else {
            cont?.resume(throwing: URLError(.badServerResponse))
        }
        finish?()
    }
}
