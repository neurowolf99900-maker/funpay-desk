import Foundation
import Security

struct Sale: Codable, Identifiable {
    let id: String
    let day: String
    let title: String
    let status: String
    let price: Double
    let currency: String
    var buyer: String? = nil

    var statusText: String {
        switch status {
        case "CLOSED": "Закрыт"
        case "PAID": "Оплачен"
        case "REFUNDED": "Возврат"
        case "PARTIALLY_REFUNDED": "Частичный возврат"
        case "UNPAID": "Не оплачен"
        case "DISPUTED": "Спор"
        default: "Другой статус"
        }
    }

    var refunded: Bool { status == "REFUNDED" || status == "PARTIALLY_REFUNDED" }
    var needsAttention: Bool { refunded || status == "DISPUTED" }
    var orderURL: URL? { URL(string: "https://funpay.com/orders/")?.appendingPathComponent(id) }
}

struct Dashboard: Codable {
    let balance: Double?
    var balanceCurrency: String? = nil
    let updatedAt: Date
    let asOf: String
    let complete: Bool
    let orders: [Sale]
    var historyDays: Int? = nil
    var sellerId: String? = nil

    func period(_ days: Int) -> [Sale] {
        let parts = asOf.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return [] }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        let components = DateComponents(year: parts[0], month: parts[1], day: parts[2])
        guard let lastDay = calendar.date(from: components),
              let firstDay = calendar.date(byAdding: .day, value: 1 - days, to: lastDay) else { return [] }
        let first = calendar.dateComponents([.year, .month, .day], from: firstDay)
        let key = String(format: "%04d-%02d-%02d", first.year ?? 0, first.month ?? 0, first.day ?? 0)
        return orders.filter { $0.day >= key && $0.day <= asOf }
    }

    static var demo: Dashboard {
        let today = Date.now
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone(identifier: "Europe/Moscow")
        format.dateFormat = "yyyy-MM-dd"
        let products = ["Telegram · просмотры", "TikTok · лайки", "VK · подписчики", "Steam · аренда"]
        return Dashboard(balance: 640.25, updatedAt: today, asOf: format.string(from: today), complete: true,
                         orders: (0..<31).map { index in
            Sale(id: "DEMO\(String(format: "%04d", index))",
                 day: format.string(from: today.addingTimeInterval(-Double(index / 2) * 86_400)),
                 title: products[index % products.count],
                 status: index % 7 == 0 ? "REFUNDED" : index % 5 == 0 ? "PAID" : "CLOSED",
                 price: Double(12 + index * 2), currency: "RUB")
        })
    }
}

enum DashboardCache {
    private static func file(_ name: String) throws -> URL {
        let directory = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                     appropriateFor: nil, create: true)
        return directory.appendingPathComponent(name)
    }

    static func read<Value: Decodable>(_ type: Value.Type, name: String) -> Value? {
        guard let url = try? file(name), let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    static func save<Value: Encodable>(_ value: Value, name: String) throws {
        var url = try file(name)
        try JSONEncoder().encode(value).write(to: url, options: [.atomic, .completeFileProtection])
        var resource = URLResourceValues()
        resource.isExcludedFromBackup = true
        try url.setResourceValues(resource)
    }
}

enum DeskError: LocalizedError {
    case address, token, unauthorized, unavailable, keychain

    var errorDescription: String? {
        switch self {
        case .address: "Укажи адрес сервера, начинающийся с https://"
        case .token: "Введи действующий ключ доступа к панели."
        case .unauthorized: "Сервер отклонил ключ доступа."
        case .unavailable: "Не удалось получить данные. Проверь подключение и повтори."
        case .keychain: "iPhone не смог сохранить ключ доступа."
        }
    }
}

enum DeskKeychain {
    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "app.funpaydesk.seller",
        kSecAttrAccount as String: "dashboard",
    ]

    static func read() -> String? {
        var request = query
        request[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func save(_ token: String) throws {
        let value = [kSecValueData as String: Data(token.utf8)]
        let status = SecItemUpdate(query as CFDictionary, value as CFDictionary)
        if status == errSecSuccess { return }
        guard status == errSecItemNotFound else { throw DeskError.keychain }
        var item = query.merging(value) { _, value in value }
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw DeskError.keychain }
    }

    static func remove() { SecItemDelete(query as CFDictionary) }
}

private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

enum DeskClient {
    private static let session = URLSession(configuration: .ephemeral, delegate: NoRedirect(), delegateQueue: nil)

    static func fetch(address: String, token: String) async throws -> Dashboard {
        guard let parts = URLComponents(string: address), parts.scheme == "https",
              parts.host?.isEmpty == false, parts.user == nil, parts.password == nil,
              parts.query == nil, parts.fragment == nil, let base = parts.url else { throw DeskError.address }
        guard token.count >= 32, token.utf8.allSatisfy({ (33...126).contains($0) }) else { throw DeskError.token }
        var request = URLRequest(url: base.appending(path: "v1/dashboard"), cachePolicy: .reloadIgnoringLocalCacheData,
                                 timeoutInterval: 100)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw DeskError.unavailable }
        if http.statusCode == 401 { throw DeskError.unauthorized }
        guard http.statusCode == 200 else { throw DeskError.unavailable }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(Dashboard.self, from: data)
    }
}
