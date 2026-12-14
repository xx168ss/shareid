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
        guard let url = URL(string: "https://www.taozi55.com/gongxiang/") else { return }
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1", forHTTPHeaderField: "User-Agent")
        let (data, error) = await Self.fetch(request)
        if let error = error {
            let ns = error as NSError
            // 任务被系统取消（比如甩动刷新结束时）不算失败，保留现有列表
            if ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled { return }
            if !silent { message = "更新失败：\(error.localizedDescription)" }
            return
        }
        guard let data = data, let html = String(data: data, encoding: .utf8) else {
            if !silent { message = "更新失败：页面编码异常" }
            return
        }
        let parsed = Self.parse(html)
        guard !parsed.accounts.isEmpty else {
            if !silent { message = "页面里没有找到账号" }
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

    static func parse(_ html: String) -> (accounts: [Account], updatedAt: String) {
        var result: [Account] = []
        for block in matches("(?s)<li class=\"acc\">(.*?)</li>", html) {
            guard block.count > 1 else { continue }
            let inner = block[1]
            let tag = first("(?s)class=\"acc-tag\">(.*?)<", inner) ?? "未标注地区"
            let status = first("(?s)class=\"acc-ok\">(.*?)<", inner) ?? "可用"
            let copies = matches("(?s)data-copy=\"(.*?)\"", inner).compactMap { $0.count > 1 ? decode($0[1]) : nil }
            let time = first("来源检测时间\\s*([0-9:\\- ]+)", inner)?.trimmingCharacters(in: .whitespaces) ?? ""
            guard copies.count >= 2 else { continue }
            result.append(Account(account: copies[0], password: copies[1], region: tag, checkedAt: time, status: status))
        }
        let updated = first("更新于\\s*([0-9]{1,2}:[0-9]{2})", html) ?? ""
        return (result, updated)
    }

    private static func matches(_ pattern: String, _ text: String) -> [[String]] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { match in
            (0..<match.numberOfRanges).map { index in
                let range = match.range(at: index)
                return range.location == NSNotFound ? "" : ns.substring(with: range)
            }
        }
    }

    private static func first(_ pattern: String, _ text: String) -> String? {
        matches(pattern, text).first.flatMap { $0.count > 1 ? $0[1] : nil }
    }

    private static func decode(_ text: String) -> String {
        var s = text
        s = s.replacingOccurrences(of: "&amp;", with: "&")
        s = s.replacingOccurrences(of: "&quot;", with: "\"")
        s = s.replacingOccurrences(of: "&#39;", with: "'")
        s = s.replacingOccurrences(of: "&lt;", with: "<")
        s = s.replacingOccurrences(of: "&gt;", with: ">")
        return s
    }
}

// MARK: - Theme

enum Theme {
    static let bgTop = Color(red: 0.035, green: 0.05, blue: 0.10)
    static let bgBottom = Color(red: 0.06, green: 0.09, blue: 0.17)
    static let mint = Color(red: 0.35, green: 0.92, blue: 0.78)
    static let blue = Color(red: 0.42, green: 0.62, blue: 1.0)
    static let violet = Color(red: 0.66, green: 0.50, blue: 1.0)
    static let amber = Color(red: 1.0, green: 0.78, blue: 0.35)
    static let green = Color(red: 0.30, green: 0.86, blue: 0.55)
}

// MARK: - Root

struct RootView: View {
    @StateObject private var store = AccountStore()
    @State private var filter = "全部"
    @State private var query = ""
    @State private var toast: String?
    @State private var toastToken = UUID()
    @State private var editingAccount: Account?
    @State private var purchaseDraft = ""
    @State private var now = Date()
    @State private var lastAutoAttempt = Date.distantPast

    private let filters = ["全部", "美区", "港区", "其他"]
    private let ticker = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        ZStack {
            background
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 16) {
                    header
                    noticeCard
                    searchBar
                    filterRow
                    countdownCard
                    summaryRow
                    list
                }
                .padding(.horizontal, 18)
                .padding(.top, 10)
                .padding(.bottom, 44)
            }
            .refreshable {
                await store.refresh()
            }
            if let toast = toast {
                VStack {
                    Spacer()
                    Text(toast)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 22)
                        .padding(.vertical, 12)
                        .background(Capsule().fill(Color.black.opacity(0.82)))
                        .overlay(Capsule().strokeBorder(Theme.mint.opacity(0.5), lineWidth: 1))
                        .padding(.bottom, 28)
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .allowsHitTesting(false)
            }
        }
        .preferredColorScheme(.dark)
        .onReceive(ticker) { date in
            now = date
            if let next = nextRefresh, date >= next,
               date.timeIntervalSince(lastAutoAttempt) > 60, !store.isLoading {
                lastAutoAttempt = date
                Task { await store.refresh(silent: true) }
            }
        }
        .onChange(of: store.message) { value in
            guard let value = value, !value.isEmpty else { return }
            showToast(value)
            store.message = nil
        }
        .alert("记录已购的应用", isPresented: Binding(
            get: { editingAccount != nil },
            set: { if !$0 { editingAccount = nil } }
        )) {
            TextField("例如 GTA、Minecraft", text: $purchaseDraft)
            Button("保存") {
                if let acc = editingAccount {
                    let parts = purchaseDraft.split(whereSeparator: { ",，、;；\n".contains($0) })
                        .map { $0.trimmingCharacters(in: .whitespaces) }
                        .filter { !$0.isEmpty }
                    store.setPurchases(Array(Set(parts)).sorted(), for: acc.account)
                }
                editingAccount = nil
            }
            Button("清空", role: .destructive) {
                if let acc = editingAccount { store.setPurchases([], for: acc.account) }
                editingAccount = nil
            }
            Button("取消", role: .cancel) { editingAccount = nil }
        } message: {
            Text(editingAccount?.account ?? "")
        }
    }

    // MARK: pieces

    private var background: some View {
        ZStack {
            LinearGradient(colors: [Theme.bgTop, Theme.bgBottom], startPoint: .top, endPoint: .bottom)
            Circle().fill(Theme.blue.opacity(0.24)).frame(width: 320, height: 320).blur(radius: 90).offset(x: 150, y: -320)
            Circle().fill(Theme.mint.opacity(0.14)).frame(width: 280, height: 280).blur(radius: 100).offset(x: -160, y: 340)
            Circle().fill(Theme.violet.opacity(0.12)).frame(width: 240, height: 240).blur(radius: 90).offset(x: 120, y: 620)
        }
        .ignoresSafeArea()
    }

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 6) {
                Text("共享ID")
                    .font(.system(size: 34, weight: .heavy, design: .rounded))
                    .foregroundStyle(LinearGradient(colors: [.white, Theme.mint], startPoint: .leading, endPoint: .trailing))
                HStack(spacing: 8) {
                    Circle().fill(Theme.mint).frame(width: 7, height: 7)
                    Text("美区 \(count("美区")) · 港区 \(count("港区")) · 其他 \(count("其他"))")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(.white.opacity(0.62))
                }
            }
            Spacer()
            Button {
                Task { await store.refresh() }
            } label: {
                HStack(spacing: 6) {
                    if store.isLoading {
                        ProgressView().tint(.white).scaleEffect(0.7)
                    } else {
                        Image(systemName: "arrow.clockwise").font(.system(size: 12, weight: .bold))
                    }
                    Text(store.updatedAt.isEmpty ? "更新" : store.updatedAt)
                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                }
                .foregroundColor(.white)
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.09)))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.white.opacity(0.12), lineWidth: 1))
            }
            .disabled(store.isLoading)
        }
    }

    private var noticeCard: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "lock.shield.fill")
                .font(.system(size: 20))
                .foregroundColor(Theme.mint)
            VStack(alignment: .leading, spacing: 3) {
                Text("只在 App Store 里登录")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(.white)
                Text("别在「设置」顶部登录 iCloud。下载完就退出，别改密码。")
                    .font(.system(size: 12.5))
                    .foregroundColor(.white.opacity(0.62))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Theme.mint.opacity(0.09)))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Theme.mint.opacity(0.22), lineWidth: 1))
    }

    private var searchBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").foregroundColor(.white.opacity(0.4))
            TextField("", text: $query, prompt: Text("搜索账号").foregroundColor(.white.opacity(0.35)))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .foregroundColor(.white)
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundColor(.white.opacity(0.35))
                }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.white.opacity(0.07)))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.white.opacity(0.08), lineWidth: 1))
    }

    private var filterRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(filters, id: \.self) { item in
                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) { filter = item }
                    } label: {
                        HStack(spacing: 6) {
                            Text(item)
                            Text("\(countFor(item))").opacity(0.55)
                        }
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(filter == item ? Theme.bgTop : .white.opacity(0.75))
                        .padding(.horizontal, 14).padding(.vertical, 9)
                        .background(Capsule().fill(filter == item ? Theme.mint : Color.white.opacity(0.08)))
                    }
                }
            }
        }
    }

    private var countdownCard: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle().fill(Theme.blue.opacity(0.18)).frame(width: 42, height: 42)
                Image(systemName: "clock.arrow.2.circlepath")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundColor(Theme.blue)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("距平台下次更新")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(.white.opacity(0.5))
                Text(countdownText)
                    .font(.system(size: 26, weight: .bold, design: .monospaced))
                    .foregroundColor(.white)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 3) {
                Text("每 60 分钟刷新")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.white.opacity(0.7))
                Text(store.updatedAt.isEmpty ? "等待更新" : "平台 \(store.updatedAt) 更新")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(.white.opacity(0.4))
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.white.opacity(0.05)))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.white.opacity(0.08), lineWidth: 1))
    }

    private var nextRefresh: Date? {
        let parts = store.updatedAt.split(separator: ":")
        guard parts.count == 2, let h = Int(parts[0]), let m = Int(parts[1]) else { return nil }
        let cal = Calendar.current
        var comps = cal.dateComponents([.year, .month, .day], from: now)
        comps.hour = h
        comps.minute = m
        comps.second = 0
        guard let base = cal.date(from: comps) else { return nil }
        return base.addingTimeInterval(3600)
    }

    private var countdownText: String {
        guard let next = nextRefresh else { return "--:--" }
        let remaining = max(0, Int(next.timeIntervalSince(now)))
        return String(format: "%02d:%02d", remaining / 60, remaining % 60)
    }

    private var summaryRow: some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.seal.fill").font(.system(size: 12)).foregroundColor(Theme.green)
            Text("当前可用 \(usableCount) 个 · 到点自动刷新")
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(.white.opacity(0.55))
            Spacer()
            if let fetched = store.lastFetched {
                Text(fetched, style: .time)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(.white.opacity(0.35))
            }
        }
        .padding(.horizontal, 2)
    }

    private var list: some View {
        LazyVStack(spacing: 14) {
            ForEach(Array(filtered.enumerated()), id: \.element.id) { index, item in
                AccountCard(
                    index: index + 1,
                    item: item,
                    purchased: store.purchases(for: item.account),
                    onCopy: { text, label in copy(text, label) },
                    onEditPurchase: {
                        purchaseDraft = store.purchases(for: item.account).joined(separator: "、")
                        editingAccount = item
                    }
                )
            }
            if filtered.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "tray").font(.system(size: 34)).foregroundColor(.white.opacity(0.25))
                    Text(store.accounts.isEmpty ? "还没有账号，下拉刷新" : "没有匹配的账号")
                        .font(.system(size: 14))
                        .foregroundColor(.white.opacity(0.5))
                }
                .frame(maxWidth: .infinity).padding(.vertical, 60)
            }
        }
    }

    // MARK: computed

    private var filtered: [Account] {
        store.accounts.filter { item in
            let matchFilter: Bool
            switch filter {
            case "美区": matchFilter = item.regionLabel == "美区"
            case "港区": matchFilter = item.regionLabel == "港区"
            case "其他": matchFilter = item.regionLabel == "其他"
            default: matchFilter = true
            }
            guard matchFilter else { return false }
            let q = query.trimmingCharacters(in: .whitespaces).lowercased()
            if q.isEmpty { return true }
            return item.account.lowercased().contains(q)
        }
    }

    private var usableCount: Int {
        store.accounts.filter { $0.isUsable }.count
    }

    private func count(_ label: String) -> Int {
        store.accounts.filter { $0.regionLabel == label }.count
    }

    private func countFor(_ item: String) -> Int {
        item == "全部" ? store.accounts.count : count(item)
    }

    // MARK: actions

    private func copy(_ text: String, _ label: String) {
        UIPasteboard.general.string = text
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        showToast(label)
    }

    private func showToast(_ text: String) {
        let token = UUID()
        toastToken = token
        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { toast = text }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            if toastToken == token {
                withAnimation(.easeOut(duration: 0.2)) { toast = nil }
            }
        }
    }
}

// MARK: - Card

struct AccountCard: View {
    let index: Int
    let item: Account
    let purchased: [String]
    let onCopy: (String, String) -> Void
    let onEditPurchase: () -> Void

    private var regionColor: Color {
        switch item.regionLabel {
        case "美区": return Theme.blue
        case "港区": return Theme.amber
        default: return Theme.violet
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Text(String(format: "#%02d", index))
                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                    .foregroundColor(.white.opacity(0.35))
                Text(item.regionLabel)
                    .font(.system(size: 11.5, weight: .bold))
                    .foregroundColor(regionColor)
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(Capsule().fill(regionColor.opacity(0.16)))
                HStack(spacing: 4) {
                    Image(systemName: item.isUsable ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                        .font(.system(size: 11))
                    Text(item.status)
                        .font(.system(size: 11.5, weight: .semibold))
                }
                .foregroundColor(item.isUsable ? Theme.green : Theme.amber)
                .padding(.horizontal, 9).padding(.vertical, 4)
                .background(Capsule().fill((item.isUsable ? Theme.green : Theme.amber).opacity(0.13)))
                Spacer(minLength: 4)
                Text(item.checkedAt)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundColor(.white.opacity(0.32))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }

            infoRow(icon: "person.crop.circle.fill", text: item.account, tint: Theme.blue)
            infoRow(icon: "key.fill", text: item.password, tint: Theme.mint)

            Button(action: onEditPurchase) {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "bag.fill")
                        .font(.system(size: 14))
                        .foregroundColor(Theme.amber)
                        .frame(width: 22)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("已购应用")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(.white.opacity(0.42))
                        if purchased.isEmpty {
                            Text("未登记 · 点此添加")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundColor(.white.opacity(0.5))
                        } else {
                            Text(purchased.joined(separator: " · "))
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundColor(.white)
                                .fixedSize(horizontal: false, vertical: true)
                                .multilineTextAlignment(.leading)
                        }
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "square.and.pencil")
                        .font(.system(size: 12))
                        .foregroundColor(.white.opacity(0.3))
                }
                .padding(.horizontal, 12).padding(.vertical, 11)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.black.opacity(0.22)))
            }
            .buttonStyle(.plain)

            HStack(spacing: 10) {
                copyButton(title: "复制账号", icon: "doc.on.doc", color: Theme.blue) {
                    onCopy(item.account, "已复制账号")
                }
                copyButton(title: "复制密码", icon: "doc.on.doc.fill", color: Theme.mint) {
                    onCopy(item.password, "已复制密码")
                }
            }
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(Color.white.opacity(0.06))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
        )
    }

    private func infoRow(icon: String, text: String, tint: Color) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).font(.system(size: 15)).foregroundColor(tint).frame(width: 22)
            Text(text)
                .font(.system(size: 15, weight: .medium, design: .monospaced))
                .foregroundColor(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.55)
                .textSelection(.enabled)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12).padding(.vertical, 11)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.black.opacity(0.22)))
    }

    private func copyButton(title: String, icon: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon).font(.system(size: 12, weight: .bold))
                Text(title).font(.system(size: 14, weight: .semibold))
            }
            .foregroundColor(color)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 11)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(color.opacity(0.14)))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(color.opacity(0.28), lineWidth: 1))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - App

@main
struct ShareIDApp: App {
    var body: some Scene {
        WindowGroup {
            RootView()
        }
    }
}
