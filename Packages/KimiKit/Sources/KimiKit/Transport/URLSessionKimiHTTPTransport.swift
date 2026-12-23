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
        delegate.configure(task: task) { [weak progressSession] in
            progressSession?.finishTasksAndInvalidate()
        }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                delegate.setContinuation(continuation)
                if Task.isCancelled || delegate.isCancelled {
                    // 预取消/已取消：绝不 resume task，直接取消 task 并由 delegate 以 CancellationError 完成
                    task.cancel()
                    delegate.cancel()
                    return
                }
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
    /// 首个到达的结果（响应、错误或取消）。一旦非 nil 即代表已终结，continuation 只据此恢复一次。
    private var pendingResult: Result<KimiHTTPResponse, Error>?
    private var cancelled = false
    private var data = Data()
    private var httpResponse: HTTPURLResponse?
    private weak var task: URLSessionDataTask?
    private var onFinish: (() -> Void)?

    init(progress: @escaping @Sendable (Int64, Int64) -> Void) {
        self.progress = progress
    }

    var isCancelled: Bool {
        lock.withLock { cancelled }
    }

    private var currentTask: URLSessionDataTask? {
        lock.withLock { task }
    }

    func configure(task: URLSessionDataTask, onFinish: @escaping () -> Void) {
        let alreadyFinished: Bool = lock.withLock {
            self.task = task
            if pendingResult != nil { return true }
            self.onFinish = onFinish
            return false
        }
        if alreadyFinished {
            task.cancel()
            onFinish()
        }
    }

    /// 若 `cancel` 已先于 `setContinuation` 执行，立即用已保存的取消结果恢复；否则保存等待后续恢复。
    func setContinuation(_ continuation: CheckedContinuation<KimiHTTPResponse, Error>) {
        let alreadyResult = lock.withLock { () -> Result<KimiHTTPResponse, Error>? in
            if let pendingResult { return pendingResult }
            self.continuation = continuation
            return nil
        }
        if let alreadyResult {
            continuation.resume(with: alreadyResult)
        }
    }

    func cancel() {
        let currentTask = lock.withLock { () -> URLSessionDataTask? in
            cancelled = true
            return task
        }
        currentTask?.cancel()
        finish(with: .failure(CancellationError()))
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didSendBodyData bytesSent: Int64,
        totalBytesSent: Int64,
        totalBytesExpectedToSend: Int64
    ) {
        if isCancelled { return }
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
        let result: Result<KimiHTTPResponse, Error>
        if let error {
            result = .failure(error)
        } else {
            let (response, body): (HTTPURLResponse?, Data) = lock.withLock {
                (httpResponse ?? (task.response as? HTTPURLResponse), data)
            }
            if let response {
                result = .success(makeKimiHTTPResponse(httpResponse: response, body: body))
            } else {
                result = .failure(URLError(.badServerResponse))
            }
        }
        finish(with: result, alreadyFinishedCancelTarget: task)
    }

    private func finish(
        with result: Result<KimiHTTPResponse, Error>,
        alreadyFinishedCancelTarget: URLSessionTask? = nil
    ) {
        let state: (CheckedContinuation<KimiHTTPResponse, Error>?, (() -> Void)?)? = lock.withLock {
            guard pendingResult == nil else { return nil }
            pendingResult = result
            let cont = continuation
            continuation = nil
            let finish = onFinish
            onFinish = nil
            return (cont, finish)
        }
        guard let state else {
            // 已恢复过（例如提前取消）：迟到的完成回调不再触碰 continuation，但仍取消 task 释放底层资源。
            (alreadyFinishedCancelTarget ?? currentTask)?.cancel()
            return
        }
        // 先关闭会话清理钩子，再恢复 continuation，避免调用方恢复后释放 session 局部引用导致清理闭包弱引用失效。
        state.1?()
        state.0?.resume(with: result)
    }
}
