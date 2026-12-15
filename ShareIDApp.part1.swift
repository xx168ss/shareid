import SwiftUI
import UIKit

// MARK: - Model

struct Account: Identifiable, Codable, Hashable {
    var id: String { account }
    let account: String
    let password: String
    let region: String
    let checkedAt: String
    let status: String

    var regionLabel: String {
        switch region {
        case "美国": return "美区"
        case "香港": return "港区"
        default: return "其他"
        }
    }

    var isUsable: Bool {
        status.contains("可用")
    }
}

struct Snapshot: Codable {
    let updatedAt: String
    let fetchedAt: Date
    let accounts: [Account]
}

// MARK: - Data source

/// 数据源：按顺序尝试，第一个拿到账号的就用。
/// 主源是 GitHub Pages 自建源，原站作为兜底。
enum DataSource {
    static let all: [String] = [
        "https://xx168ss.github.io/shareid/",
        "https://www.taozi55.com/gongxiang/",
    ]

    static var primary: String { all.first ?? "" }
}

// MARK: - Store

@MainActor
final class AccountStore: ObservableObject {
    @Published var accounts: [Account] = []
    @Published var updatedAt: String = ""
    @Published var lastFetched: Date?
    @Published var isLoading = false
    @Published var message: String?
    @Published var purchases: [String: [String]] = [:]

    private let snapshotKey = "shareid.snapshot.v2"
    private let purchaseKey = "shareid.purchases.v1"

    init() {
        load()
        loadPurchases()
    }

    private func loadPurchases() {
        if let data = UserDefaults.standard.data(forKey: purchaseKey),
           let dict = try? JSONDecoder().decode([String: [String]].self, from: data) {
            purchases = dict
        }
    }

    func purchases(for account: String) -> [String] {
        purchases[account] ?? []
    }

    func setPurchases(_ list: [String], for account: String) {
        if list.isEmpty {
            purchases.removeValue(forKey: account)
        } else {
            purchases[account] = list
        }
        if let data = try? JSONEncoder().encode(purchases) {
            UserDefaults.standard.set(data, forKey: purchaseKey)
        }
    }

    private static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    private static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return e
    }

    func load() {
        if let data = UserDefaults.standard.data(forKey: snapshotKey),
           let snap = try? Self.decoder().decode(Snapshot.self, from: data),
           !snap.accounts.isEmpty {
            accounts = snap.accounts
            updatedAt = snap.updatedAt
            lastFetched = snap.fetchedAt
            return
        }
        if let url = Bundle.main.url(forResource: "accounts", withExtension: "json"),
           let data = try? Data(contentsOf: url),
           let snap = try? Self.decoder().decode(Snapshot.self, from: data) {
            accounts = snap.accounts
            updatedAt = snap.updatedAt
            lastFetched = snap.fetchedAt
        }
    }

    func refresh(silent: Bool = false) async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }

        var parsed: (accounts: [Account], updatedAt: String) = ([], "")
        var lastError: Error?

        // 按 DataSource.all 顺序逐个尝试，第一个拿到账号的就用
        for source in DataSource.all {
            guard let url = URL(string: source) else { continue }
            var request = URLRequest(url: url)
            request.timeoutInterval = 20
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1", forHTTPHeaderField: "User-Agent")
            let (data, error) = await Self.fetch(request)
            if let error = error {
                let ns = error as NSError
                // 任务被系统取消（比如甩动刷新结束时）不算失败，保留现有列表
                if ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled { return }
                lastError = error
                continue
            }
            guard let data = data, let html = String(data: data, encoding: .utf8) else {
                continue
            }
            let result = Self.parse(html)
            if result.accounts.isEmpty { continue }
            parsed = result
            break
        }

        guard !parsed.accounts.isEmpty else {
            if !silent {
                message = lastError.map { "更新失败：\($0.localizedDescription)" } ?? "页面里没有找到账号"
            }
            return
        }

        accounts = parsed.accounts
        if !parsed.updatedAt.isEmpty { updatedAt = parsed.updatedAt }
        lastFetched = Date()
        let snap = Snapshot(updatedAt: updatedAt, fetchedAt: Date(), accounts: parsed.accounts)
        if let encoded = try? Self.encoder().encode(snap) {
            UserDefaults.standard.set(encoded, forKey: snapshotKey)
        }
        if !silent { message = "已更新 \(parsed.accounts.count) 个账号" }
    }

    private static func fetch(_ request: URLRequest) async -> (Data?, Error?) {
        await withCheckedContinuation { continuation in
            URLSession.shared.dataTask(with: request) { data, _, error in
                continuation.resume(returning: (data, error))
            }.resume()
        }
    }
