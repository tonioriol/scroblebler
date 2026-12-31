import Foundation

class LastFmWebClient {
    enum Error: Swift.Error {
        case httpError(Int)
        case unexpectedResponse
        case missingCookie(String)
        case authenticationFailed(String)
        case robotCheck
    }

    // Web session credentials
    private var csrfToken: String?
    private var sessionId: String?
    private var username: String

    // Use a dedicated URLSession instance with persistent cookie storage
    private let session: URLSession
    private let loginURL = "https://www.last.fm/login"

    init(username: String, configuration config: URLSessionConfiguration = .default) {
        self.username = username

        // Cookies are kept between launches
        config.httpCookieStorage = HTTPCookieStorage.shared
        config.httpCookieAcceptPolicy = .always
        config.httpShouldSetCookies = true
        self.session = URLSession(configuration: config)
    }

    // MARK: - Authentication

    /// Authenticate and obtain web session credentials
    /// This requires username and password for web login
    func authenticate(username: String, password: String) async throws {
        // Step 1: Get initial CSRF token from login page
        let loginPageURL = URL(string: loginURL)!
        var loginPageRequest = URLRequest(url: loginPageURL)
        loginPageRequest.httpMethod = "GET"

        let (loginPage, loginPageResponse) = try await session.loggedData(for: loginPageRequest)
        guard loginPageResponse is HTTPURLResponse else {
            throw Error.unexpectedResponse
        }

        // Extract CSRF token from cookies
        if let cookies = HTTPCookieStorage.shared.cookies(for: loginPageURL) {
            for cookie in cookies {
                if cookie.name == "csrftoken" {
                    self.csrfToken = cookie.value
                }
            }
        }

        guard let csrfToken = self.csrfToken else {
            throw Self.isRobotCheck(loginPage) ? Error.robotCheck : Error.missingCookie("csrftoken")
        }

        // Step 2: Perform login POST request
        let loginRequestURL = URL(string: loginURL)!
        var loginRequest = URLRequest(url: loginRequestURL)
        loginRequest.httpMethod = "POST"
        loginRequest.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        loginRequest.setValue(loginURL, forHTTPHeaderField: "Referer")

        var formComponents = URLComponents()
        formComponents.queryItems = [
            URLQueryItem(name: "csrfmiddlewaretoken", value: csrfToken),
            URLQueryItem(name: "username_or_email", value: username),
            URLQueryItem(name: "password", value: password)
        ]
        loginRequest.httpBody = formComponents.query?.data(using: .utf8)

        let (loginAnswer, loginResponse) = try await session.loggedData(for: loginRequest)
        guard let loginHttpResponse = loginResponse as? HTTPURLResponse else {
            throw Error.unexpectedResponse
        }

        // A login stored earlier stays good when this one meets the robot check
        let robotCheck = Self.isRobotCheck(loginAnswer)
        // Check for successful login (redirect or 200)
        if loginHttpResponse.statusCode != 200 && !robotCheck {
            throw Error.authenticationFailed("Login failed with status \(loginHttpResponse.statusCode)")
        }

        // Extract sessionid cookie
        if let cookies = HTTPCookieStorage.shared.cookies(for: loginRequestURL) {
            for cookie in cookies {
                if cookie.name == "sessionid" {
                    self.sessionId = cookie.value
                }
                // Also refresh csrftoken in case it changed
                if cookie.name == "csrftoken" {
                    self.csrfToken = cookie.value
                }
            }
        }

        guard self.sessionId != nil else {
            throw robotCheck ? Error.robotCheck : Error.missingCookie("sessionid")
        }

        self.username = username
        Logger.info("Last.fm web authentication successful for user: \(username)", log: Logger.authentication)
    }

    // MARK: - Scrobble Deletion

    /// Delete a scrobble using the Last.fm web endpoint
    func deleteScrobble(username: String, artist: String, track: String, timestamp: Int) async throws {
        // Build the deletion endpoint URL
        let deleteURL = URL(string: "https://www.last.fm/user/\(username)/library/delete")!

        // Read CSRF token fresh from cookies (like Go implementation does)
        // This is important because CSRF tokens can change between requests
        guard let cookies = HTTPCookieStorage.shared.cookies(for: deleteURL),
              let csrfCookie = cookies.first(where: { $0.name == "csrftoken" }) else {
            throw Error.missingCookie("csrftoken")
        }
        let currentCsrfToken = csrfCookie.value

        var request = URLRequest(url: deleteURL)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("https://www.last.fm", forHTTPHeaderField: "Referer")
        request.setValue("*/*", forHTTPHeaderField: "Accept")

        // Build form data (cookies are automatically handled by the session)
        var formComponents = URLComponents()
        formComponents.queryItems = [
            URLQueryItem(name: "artist_name", value: artist),
            URLQueryItem(name: "track_name", value: track),
            URLQueryItem(name: "timestamp", value: String(timestamp)),
            URLQueryItem(name: "csrfmiddlewaretoken", value: currentCsrfToken),
            URLQueryItem(name: "ajax", value: "1")
        ]
        request.httpBody = formComponents.query?.data(using: .utf8)

        let (data, response) = try await session.loggedData(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw Error.unexpectedResponse
        }

        if Self.isRobotCheck(data) {
            throw Error.robotCheck
        }
        if httpResponse.statusCode >= 400 {
            throw Error.httpError(httpResponse.statusCode)
        }

        // Parse JSON response to validate deletion success
        struct DeleteResponse: Codable {
            let result: Bool
        }

        do {
            let deleteResponse = try JSONDecoder().decode(DeleteResponse.self, from: data)
            // If the scrobble does not exist (already deleted / never present), Last.fm returns
            // `result: false` with a 200 response. Treat this as a no-op success so local history
            // can move on.
            if !deleteResponse.result {
                Logger.info("Last.fm web delete: scrobble not found (already gone): \(artist) - \(track) @ \(timestamp)", log: Logger.scrobbling)
                return
            }
        } catch {
            throw Error.authenticationFailed("Failed to parse delete response: \(error.localizedDescription)")
        }

        Logger.info("Deleted scrobble via web endpoint: \(artist) - \(track)", log: Logger.scrobbling)
    }

    // MARK: - Helper Methods

    /// Last.fm's website sometimes answers with a page only a browser can get past.
    private static func isRobotCheck(_ data: Data) -> Bool {
        String(decoding: data, as: UTF8.self).contains("<title>Client Challenge</title>")
    }

    /// Check if web session is authenticated
    var isAuthenticated: Bool {
        return csrfToken != nil && sessionId != nil
    }

    /// Manually set web session credentials (for testing or when obtained elsewhere)
    func setCredentials(csrfToken: String, sessionId: String) {
        self.csrfToken = csrfToken
        self.sessionId = sessionId
    }
}

extension LastFmWebClient.Error: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .robotCheck: return "Last.fm's website asked for a robot check, which Scroblebler can't pass, so it can't delete plays there."
        case .missingCookie("sessionid"): return "Last.fm didn't accept the login. Check your password and try again."
        case .httpError(let status): return "Last.fm's website answered with HTTP \(status)."
        case .authenticationFailed(let message): return message
        default: return "Last.fm's website sent an unexpected answer."
        }
    }
}
