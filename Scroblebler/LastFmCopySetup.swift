import SwiftUI
import WebKit

/// Window where the user creates an account in MetaBrainz, the makers of ListenBrainz, or signs in.
/// The rest happens by itself: ListenBrainz gets connected here and is asked to copy the Last.fm history.
@MainActor
final class LastFmCopySetup: NSObject, ObservableObject {
    @Published private(set) var message = "Create a free account, or sign in below, and allow access to ListenBrainz. Scroblebler does the rest, and will also send the songs you play there."
    @Published private(set) var isDone = false

    let webView = PasteableWebView(frame: .zero, configuration: {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        return configuration
    }())

    private static var window: NSWindow?
    private static let signUpPage = URL(string: "https://metabrainz.org/signup")!
    private static let loginPage = URL(string: "https://listenbrainz.org/login/musicbrainz/?next=/settings/music-services/details/")!

    private let lastFmUsername: String
    private var connectTask: Task<Void, Never>?

    /// Runs in ListenBrainz's page. Returns the user's token once logged in, and the error if
    /// ListenBrainz refused to connect Last.fm.
    private static let connectScript = """
        const props = document.getElementById('global-react-props');
        const token = props && JSON.parse(props.textContent).current_user.auth_token;
        if (!token) return {};

        const post = (path, body) => fetch('/settings/music-services/' + path, {
            method: 'POST', headers: {'Content-Type': 'application/json'}, body: JSON.stringify(body)
        });
        const details = await (await post('details/', {})).json();
        if (details.current_lastfm_permissions === 'import') return {token};

        const answer = await post('lastfm/connect/', {external_user_id: username});
        if (answer.ok) return {token};
        const reply = await answer.json().catch(() => ({}));
        return {token, error: reply.error || 'ListenBrainz answered with error ' + answer.status};
        """

    static func show() {
        guard let username = Defaults.shared.credentials(for: .lastfm)?.username else { return }
        (NSApp.delegate as? AppDelegate)?.closePopover()

        window?.close()
        let setup = LastFmCopySetup(lastFmUsername: username)
        let window = NSWindow(contentViewController: NSHostingController(rootView: LastFmCopySetupView(setup: setup)))
        window.title = "Get your Last.fm history"
        window.isReleasedWhenClosed = false
        window.delegate = setup
        window.center()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        self.window = window
    }

    init(lastFmUsername: String) {
        self.lastFmUsername = lastFmUsername
        super.init()
        webView.navigationDelegate = self
        webView.pageZoom = 0.8
        webView.load(URLRequest(url: Self.signUpPage))
    }

    func close() {
        Self.window?.close()
    }

    /// Asks again every few seconds while ListenBrainz refuses, as the user may be confirming
    /// their email or changing a Last.fm setting.
    private func connect() async {
        while !Task.isCancelled {
            do {
                let answer = try await runConnectScript()
                guard let token = answer["token"] else { return }

                guard let error = answer["error"] else {
                    try await finish(token: token)
                    return
                }
                Logger.error("ListenBrainz refused to connect Last.fm: \(error)", log: Logger.authentication)
                message = Self.explanation(for: error)
            } catch {
                Logger.error("Connecting ListenBrainz failed: \(error)", log: Logger.authentication)
                message = "Something went wrong. Trying again…"
            }
            try? await Task.sleep(nanoseconds: 10_000_000_000)
        }
    }

    /// The async version of `callAsyncJavaScript` needs macOS 12.
    private func runConnectScript() async throws -> [String: String] {
        try await withCheckedThrowingContinuation { continuation in
            webView.callAsyncJavaScript(
                Self.connectScript, arguments: ["username": lastFmUsername], in: nil, in: .defaultClient
            ) { result in
                continuation.resume(with: result.map { $0 as? [String: String] ?? [:] })
            }
        }
    }

    private func finish(token: String) async throws {
        let credentials = try await ScrobbleManager.shared.completeAuthentication(service: .listenbrainz, token: token)
        let defaults = Defaults.shared
        // First, so that the import started by the new credentials waits for the copy
        defaults.isWaitingForLastFmCopy = true
        defaults.addOrUpdateCredentials(credentials)
        if defaults.mainServicePreference == nil {
            defaults.mainServicePreference = .listenbrainz
        }
        message = "Done! ListenBrainz is copying your Last.fm history. It can take a while, and it will show up in Scroblebler by itself."
        isDone = true
    }

    static func explanation(for error: String) -> String {
        if error.contains("verify an email") {
            return "Almost done: open the email MetaBrainz sent you and click its link. This window goes on by itself."
        }
        if error.contains("privacy") {
            return "Almost done: turn off “Hide recent listening information” in last.fm/settings/privacy. This window goes on by itself."
        }
        return error
    }
}

extension LastFmCopySetup: WKNavigationDelegate {
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        connectTask?.cancel()
        if webView.url?.host == "listenbrainz.org" {
            connectTask = Task { await connect() }
        } else if webView.url?.host == "metabrainz.org" && webView.url?.path == "/" {
            // Signing up or in ends on MetaBrainz's home page
            webView.load(URLRequest(url: Self.loginPage))
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        // A page replaced by the next one
        guard (error as? URLError)?.code != .cancelled else { return }
        Logger.error("ListenBrainz's page didn't load: \(error)", log: Logger.authentication)
        message = "ListenBrainz couldn't be opened. Close this window and try again later."
    }
}

extension LastFmCopySetup: NSWindowDelegate {
    func windowWillClose(_ notification: Notification) {
        connectTask?.cancel()
        Self.window = nil
    }
}

struct LastFmCopySetupView: View {
    @ObservedObject var setup: LastFmCopySetup

    var body: some View {
        VStack(spacing: 0) {
            Text(setup.message)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding()
            if setup.isDone {
                Button("Close", action: setup.close)
                    .keyboardShortcut(.defaultAction)
                    .padding([.horizontal, .bottom])
                    .frame(maxWidth: .infinity, alignment: .trailing)
            } else {
                Divider()
                WebViewContainer(webView: setup.webView)
                    .frame(height: 620)
            }
        }
        .frame(width: 560)
    }
}

private struct WebViewContainer: NSViewRepresentable {
    let webView: WKWebView

    func makeNSView(context: Context) -> WKWebView { webView }
    func updateNSView(_ view: WKWebView, context: Context) {}
}
