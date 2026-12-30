import Foundation

/// Asks the services on the internet: it waits when they ask for it, tries again when that
/// helps, and keeps their answers.
struct WebClient: Sendable {
    typealias Fetch = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    private let fetch: Fetch
    private let limiter: RateLimiter
    private let cache: ResponseCache?
    private let pause: @Sendable (Duration) async throws -> Void

    init(limiter: RateLimiter, cache: ResponseCache?) {
        // Ephemeral: no cookies or cache shared with anything else.
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        let session = URLSession(configuration: configuration)
        self.init(limiter: limiter, cache: cache) { try await session.data(for: $0) }
    }

    init(
        limiter: RateLimiter = RateLimiter(perMinute: 100), cache: ResponseCache? = nil,
        pause: @escaping @Sendable (Duration) async throws -> Void = {
            try await Task.sleep(for: $0)
        },
        fetch: @escaping Fetch
    ) {
        self.fetch = fetch
        self.limiter = limiter
        self.cache = cache
        self.pause = pause
    }

    func get<Answer: Decodable>(
        _ host: String, _ path: String, _ query: [URLQueryItem], id: String = ""
    ) async throws -> Answer {
        var components = URLComponents()
        components.scheme = "https"
        components.host = host
        components.path = path
        components.queryItems = query
        // `+` is legal in a query, but servers read it as a space.
        components.percentEncodedQuery = components.percentEncodedQuery?
            .replacing("+", with: "%2B")
        let data = try await data(components.url!, id: id)
        do {
            return try JSONDecoder().decode(Answer.self, from: data)
        } catch {
            // Ask again next time instead of keeping an answer that is no use.
            cache?.remove(components.url!)
            throw MetadataError.unexpectedResponse
        }
    }

    func data(_ url: URL, id: String = "") async throws -> Data {
        var request = URLRequest(url: url)
        request.setValue("audiobook-forge", forHTTPHeaderField: "User-Agent")
        // Otherwise the system sends the languages of the user.
        request.setValue("en", forHTTPHeaderField: "Accept-Language")

        if let kept = cache?.data(for: url) { return kept }
        var attempt = 0
        while true {
            do {
                try await limiter.wait()
                try Task.checkCancellation()
                let data = try await answer(to: request, id: id)
                cache?.store(data, for: url)
                return data
            } catch let error as MetadataError {
                guard attempt < 3, let wait = Self.wait(after: error, attempt) else { throw error }
                attempt += 1
                try await pause(wait)
            }
        }
    }

    /// How long to wait before asking again. Nil when that would not help, or it is so long
    /// that the user should decide.
    private static func wait(after error: MetadataError, _ attempt: Int) -> Duration? {
        let growing = Duration.seconds(1 << attempt)
        switch error {
        case .rateLimited(let wait?): return wait <= .seconds(30) ? max(wait, growing) : nil
        case .rateLimited(nil), .unavailable(nil): return growing
        case .unavailable(let status?):
            return status == 408 || status >= 500 ? growing : nil
        default: return nil
        }
    }

    private func answer(to request: URLRequest, id: String) async throws -> Data {
        let (data, response) = try await send(request)
        guard let response = response as? HTTPURLResponse else {
            throw MetadataError.unexpectedResponse
        }
        switch response.statusCode {
        case 200..<300: return data
        // It has the identifier, but it is not a book.
        case 400, 404: throw MetadataError.notFound(id: id)
        case 429:
            let wait = response.value(forHTTPHeaderField: "Retry-After").flatMap(Int.init)
                .flatMap { 0...86_400 ~= $0 ? $0 : nil }
            throw MetadataError.rateLimited(retryAfter: wait.map { .seconds($0) })
        case let status: throw MetadataError.unavailable(status: status)
        }
    }

    private func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        do {
            return try await fetch(request)
        } catch let error as URLError {
            switch error.code {
            case .cancelled:
                throw CancellationError()
            case .notConnectedToInternet, .cannotFindHost, .dnsLookupFailed,
                .dataNotAllowed, .internationalRoamingOff:
                throw MetadataError.offline
            default:
                throw MetadataError.unavailable(status: nil)
            }
        }
    }
}

/// Allows a number of requests in any span of one minute.
actor RateLimiter {
    private let limit: Int
    private var recent: [ContinuousClock.Instant] = []

    init(perMinute limit: Int) { self.limit = limit }

    func wait() async throws {
        while true {
            let now = ContinuousClock.now
            recent.removeAll { now - $0 >= .seconds(60) }
            if recent.count < limit {
                recent.append(now)
                return
            }
            try await Task.sleep(until: recent[0] + .seconds(60), clock: .continuous)
        }
    }
}
