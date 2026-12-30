import Foundation
import WebKit
import Observation

/// Správa Pinterest session (nepovinná: hledání funguje i bez přihlášení) — login přes WKWebView, persistentní cookies.
///
/// Port z eagle clonu (PixelFinder). Architektura (z reverzního inženýrství Eagle pluginu):
///   1. WKWebView načte pinterest.com → uživatel se přihlásí ručně.
///      (Používá DESKTOP UA viz PinterestLoginView — Google OAuth funguje jen s desktop login page.)
///   2. Cookies se persistují přes `WKWebsiteDataStore.default()` — přežijí restart appky.
///   3. Ty samé cookies pak používá `PinterestVisualClient` přes `URLSession` pro API call.
///
/// Jednorázový login → appka si vás pamatuje dokud session neexpirovala
/// (Pinterest session je dlouhá, typicky měsíce).
@MainActor @Observable
final class PinterestAuthStore {
    static let shared = PinterestAuthStore()

    /// True pokud máme platné Pinterest cookies v persistent store.
    /// Rychlá kontrola — neoverujeme session platnost (to zjistí až API call vrátí 401).
    private(set) var isLoggedIn: Bool = false

    /// Probíhá právě login sheet? (pro view binding)
    var isLoginSheetPresented: Bool = false

    /// Proběhla už úvodní kontrola cookies? Aby view věděl, že může věřit isLoggedIn.
    /// Race condition: view dorazí rychleji než asynchronní checkLoginStatus v initu.
    private(set) var initialCheckDone: Bool = false

    private var cookieStore: WKHTTPCookieStore {
        WKWebsiteDataStore.default().httpCookieStore
    }

    private init() {
        // Při startu asynchronně ověříme, jestli už máme cookies.
        Task { [weak self] in
            await self?.checkLoginStatus()
        }
    }

    /// Načte cookies z WKWebView store a zjistí, jestli obsahují Pinterest session.
    /// Pozn.: tohle neoveruje platnost session — jen přítomnost cookies.
    @MainActor
    func checkLoginStatus() async {
        let cookies = await cookieStore.allCookies()
        // Jen `_auth=1` znamená přihlášení; csrftoken a _pinterest_sess dostane i nepřihlášený.
        isLoggedIn = cookies.contains { $0.domain.contains("pinterest.com") && $0.name == "_auth" && $0.value == "1" }
        initialCheckDone = true
    }

    /// Hlavička Cookie pro `PinterestClient`, jen pro přihlášený účet.
    func cookieHeader() async -> String? {
        await checkLoginStatus()
        guard isLoggedIn else { return nil }
        let cookies = await cookieStore.allCookies().filter { $0.domain.contains("pinterest.com") }
        return cookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
    }

    /// Po přihlášení v okně.
    func onLoginSuccess() async {
        await checkLoginStatus()
        isLoginSheetPresented = false
    }

    func logout() async {
        let store = WKWebsiteDataStore.default()
        await store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
        isLoggedIn = false
    }
}
