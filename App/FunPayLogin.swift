import SwiftUI
import WebKit

@MainActor
final class FunPayLogin: ObservableObject {
    static let home = URL(string: "https://funpay.com/")!
    static let sales = URL(string: "https://funpay.com/orders/trade")!
    let browser: WKWebView

    init() {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        browser = WKWebView(frame: .zero, configuration: configuration)
    }

    func profile(for seller: String?) -> URL {
        guard let seller, !seller.isEmpty, seller.utf8.allSatisfy({ (48...57).contains($0) }) else {
            return Self.home
        }
        return Self.home.appending(path: "users").appending(component: seller).appending(path: "")
    }

    func open(_ url: URL) {
        browser.load(URLRequest(url: url))
    }

    func restoreDashboard() async throws -> Dashboard {
        open(Self.home)
        for _ in 0..<80 {
            try await Task.sleep(for: .milliseconds(200))
            if browser.url != nil, !browser.isLoading {
                return try await dashboard()
            }
        }
        throw LoginError.unavailable
    }

    func dashboard() async throws -> Dashboard {
        guard browser.url?.scheme == "https", browser.url?.host == "funpay.com" else {
            throw LoginError.signIn
        }
        guard let scriptURL = Bundle.main.url(forResource: "FunPaySales", withExtension: "js") else {
            throw LoginError.unavailable
        }
        let script = try String(contentsOf: scriptURL, encoding: .utf8)
        let result = try await browser.callAsyncJavaScript(script, contentWorld: .defaultClient)
        guard let json = result as? String else { throw LoginError.unavailable }
        if json == "sign_in" { throw LoginError.signIn }
        if json == "rate_limit" { throw LoginError.rateLimit }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(Dashboard.self, from: Data(json.utf8))
    }

    enum LoginError: LocalizedError {
        case signIn, unavailable, rateLimit
        var errorDescription: String? {
            switch self {
            case .signIn: "Сначала войди на странице FunPay, затем нажми «Показать статистику»."
            case .unavailable: "Не удалось загрузить статистику FunPay."
            case .rateLimit: "FunPay временно ограничил запросы. Подожди немного и попробуй снова."
            }
        }
    }
}

private struct FunPayBrowser: UIViewRepresentable {
    let login: FunPayLogin
    func makeUIView(context: Context) -> WKWebView { login.browser }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

struct FunPayLoginSheet: View {
    @Environment(\.dismiss) private var dismiss
    let login: FunPayLogin
    var initialPage: URL? = nil
    let complete: (Dashboard) -> Void
    @State private var loading = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                FunPayBrowser(login: login)
                VStack(spacing: 8) {
                    if let error {
                        Text(error).font(.footnote).foregroundStyle(.red)
                    }
                    Button {
                        Task { await load() }
                    } label: {
                        if loading { ProgressView() } else { Text("Показать статистику") }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(loading)
                }
                .padding()
                .frame(maxWidth: .infinity)
                .background(.bar)
            }
            .navigationTitle(initialPage == nil ? "Вход в FunPay" : "FunPay")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Закрыть") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("Главная") { login.open(FunPayLogin.home) }
                }
            }
        }
        .onAppear {
            if let initialPage {
                login.open(initialPage)
            } else if login.browser.url == nil {
                login.open(FunPayLogin.sales)
            }
        }
    }

    private func load() async {
        loading = true
        error = nil
        defer { loading = false }
        do {
            complete(try await login.dashboard())
            dismiss()
        } catch {
            self.error = (error as? FunPayLogin.LoginError)?.errorDescription
                ?? "Не удалось прочитать продажи. Проверь, что страница FunPay открывается."
        }
    }
}
