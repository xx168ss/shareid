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
/// 主源是 GitHub Pages 自建源，原站兜底。
enum DataSource {
    static let all: [String] = [
        "https://xx168ss.github.io/shareid/",
        "https://www.taozi55.com/gongxiang/",
    ]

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
            guard let data = data, let html = String(data: data, encoding: .utf8) else { continue }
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
    @State private var tab = 0

    private let filters = ["全部", "美区", "港区", "其他"]
    private let ticker = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        ZStack {
            background
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    tabSwitcher
                    if tab == 0 {
                        header
                        countdownBlock
                        searchBar
                        filterRow
                        noticeLine
                        list
                    } else {
                        sitePage
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 16)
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

    private var tabSwitcher: some View {
        HStack(spacing: 8) {
            tabButton(title: "免费共享", index: 0)
            tabButton(title: "苹果软件站", index: 1)
        }
        .padding(.bottom, 20)
    }

    private func tabButton(title: String, index: Int) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.2)) { tab = index }
        } label: {
            Text(title)
                .font(.system(size: 14, weight: tab == index ? .bold : .medium))
                .foregroundColor(.white.opacity(tab == index ? 0.95 : 0.55))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .liquidGlass(tint: tab == index ? Theme.mint : .white, cornerRadius: 16)
        }
        .buttonStyle(.plain)
    }

    private var sitePage: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("苹果软件站")
                .font(.system(size: 34, weight: .black))
                .foregroundColor(.white)
            Text("www.iios.club · 账号 / 游戏分享站")
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(.white.opacity(0.42))
            VStack(alignment: .leading, spacing: 6) {
                Text("站点状态")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.white.opacity(0.45))
                Text("接口被 Cloudflare 拦截（403），本页暂时拉不到积分账号。原站可以正常打开，登录后可用积分兑换。")
                    .font(.system(size: 14))
                    .foregroundColor(.white.opacity(0.8))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.white.opacity(0.045)))
            Link(destination: URL(string: "https://www.iios.club/")!) {
                Text("打开苹果软件站")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(Theme.blue)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .liquidGlass(tint: Theme.blue, cornerRadius: 14)
            }
            Text("已探测到站点接口：/api/user/login、/api/registerCode、/api/apps、/api/points 等；接口放通后可在这里直接列出账号。")
                .font(.system(size: 12))
                .foregroundColor(.white.opacity(0.35))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: pieces

    private var background: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.04, green: 0.045, blue: 0.07),
                    Color(red: 0.065, green: 0.07, blue: 0.10)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            RadialGradient(colors: [Theme.mint.opacity(0.16), .clear], center: .topTrailing, startRadius: 10, endRadius: 320)
                .frame(height: 420)
                .frame(maxHeight: .infinity, alignment: .top)
            RadialGradient(colors: [Theme.blue.opacity(0.14), .clear], center: .topLeading, startRadius: 10, endRadius: 360)
                .frame(height: 420)
                .frame(maxHeight: .infinity, alignment: .top)
        }
        .ignoresSafeArea()
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center) {
                Text("共享ID")
                    .font(.system(size: 36, weight: .black))
                    .foregroundColor(.white)
                Spacer()
                Button {
                    Task { await store.refresh() }
                } label: {
                    HStack(spacing: 5) {
                        if store.isLoading {
                            ProgressView().tint(.white).scaleEffect(0.65)
                        } else {
                            Image(systemName: "arrow.clockwise").font(.system(size: 12, weight: .bold))
                        }
                        Text("刷新").font(.system(size: 13, weight: .semibold))
                    }
                    .foregroundColor(.white.opacity(0.85))
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .liquidGlass(tint: Theme.mint, cornerRadius: 20)
                }
                .disabled(store.isLoading)
            }
            Text("美区 \(count("美区"))  ·  港区 \(count("港区"))  ·  其他 \(count("其他"))")
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(.white.opacity(0.42))
        }
        .padding(.bottom, 26)
    }

    private var countdownBlock: some View {
        HStack(alignment: .lastTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text("距平台下次更新")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(.white.opacity(0.4))
                Text(countdownText)
                    .font(.system(size: 44, weight: .bold, design: .monospaced))
                    .foregroundColor(.white)
                    .monospacedDigit()
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 3) {
                Text(store.updatedAt.isEmpty ? "等待更新" : "平台 \(store.updatedAt) 更新")
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .foregroundColor(.white.opacity(0.55))
                Text("每 60 分钟")
                    .font(.system(size: 11))
                    .foregroundColor(.white.opacity(0.32))
            }
        }
        .padding(.bottom, 24)
    }

    private var searchBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 14, weight: .medium))
                .foregroundColor(.white.opacity(0.35))
            TextField("", text: $query, prompt: Text("搜索账号").foregroundColor(.white.opacity(0.3)))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .foregroundColor(.white)
                .font(.system(size: 15))
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundColor(.white.opacity(0.3))
                }
            }
        }
        .padding(.vertical, 10)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color.white.opacity(0.1)).frame(height: 1)
        }
        .padding(.bottom, 16)
    }

    private var filterRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(filters, id: \.self) { item in
                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) { filter = item }
                    } label: {
                        HStack(spacing: 5) {
                            Text(item)
                            Text("\(countFor(item))").opacity(0.55)
                        }
                        .font(.system(size: 13, weight: filter == item ? .bold : .medium))
                        .foregroundColor(.white.opacity(filter == item ? 0.95 : 0.6))
                        .padding(.horizontal, 14).padding(.vertical, 9)
                        .liquidGlass(tint: filter == item ? Theme.mint : .white, cornerRadius: 18)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.bottom, 12)
    }

    private var noticeLine: some View {
        HStack(spacing: 8) {
            Image(systemName: "lock.fill")
                .font(.system(size: 11))
                .foregroundColor(Theme.mint.opacity(0.8))
            Text("只在 App Store 登录，别登 iCloud；下载完就退出，别改密码。")
                .font(.system(size: 12))
                .foregroundColor(.white.opacity(0.45))
            Spacer(minLength: 0)
        }
        .padding(.bottom, 16)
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

    private var usableCount: Int {
        store.accounts.filter { $0.isUsable }.count
    }

    private var list: some View {
        LazyVStack(spacing: 10) {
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
                    Image(systemName: "tray").font(.system(size: 30)).foregroundColor(.white.opacity(0.18))
                    Text(store.accounts.isEmpty ? "还没有账号，下拉刷新" : "没有匹配的账号")
                        .font(.system(size: 14))
                        .foregroundColor(.white.opacity(0.4))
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
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(String(format: "%02d", index))
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundColor(.white.opacity(0.28))
                Text(item.regionLabel)
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(regionColor)
                Text(item.status)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(item.isUsable ? Theme.green : Theme.amber)
                Spacer(minLength: 4)
                Text(item.checkedAt)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundColor(.white.opacity(0.28))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .padding(.bottom, 14)

            fieldRow(icon: "person.crop.circle", text: item.account, tint: Theme.blue)
            hairline.padding(.vertical, 10)
            fieldRow(icon: "key", text: item.password, tint: Theme.mint)
            hairline.padding(.vertical, 10)

            Button(action: onEditPurchase) {
                HStack(spacing: 10) {
                    Image(systemName: "bag")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(Theme.amber.opacity(0.9))
                        .frame(width: 20)
                    if purchased.isEmpty {
                        Text("已购应用 · 未登记")
                            .font(.system(size: 13))
                            .foregroundColor(.white.opacity(0.38))
                    } else {
                        Text(purchased.joined(separator: " · "))
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundColor(.white.opacity(0.9))
                            .fixedSize(horizontal: false, vertical: true)
                            .multilineTextAlignment(.leading)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "square.and.pencil")
                        .font(.system(size: 11))
                        .foregroundColor(.white.opacity(0.25))
                }
            }
            .buttonStyle(.plain)
            .padding(.bottom, 14)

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
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color.white.opacity(0.045))
        )
    }

    private var hairline: some View {
        Rectangle().fill(Color.white.opacity(0.07)).frame(height: 1)
    }

    private func fieldRow(icon: String, text: String, tint: Color) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(tint.opacity(0.85))
                .frame(width: 20)
            Text(text)
                .font(.system(size: 15, weight: .medium, design: .monospaced))
                .foregroundColor(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.55)
                .textSelection(.enabled)
            Spacer(minLength: 0)
        }
    }

    private func copyButton(title: String, icon: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon).font(.system(size: 11, weight: .bold))
                Text(title).font(.system(size: 14, weight: .semibold))
            }
            .foregroundColor(color)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 11)
            .liquidGlass(tint: color, cornerRadius: 13)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Liquid Glass

struct LiquidGlass: ViewModifier {
    var tint: Color = .white
    var cornerRadius: CGFloat = 14

    func body(content: Content) -> some View {
        content
            .background(
                ZStack {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(.ultraThinMaterial)
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(LinearGradient(colors: [tint.opacity(0.26), tint.opacity(0.05)], startPoint: .topLeading, endPoint: .bottomTrailing))
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(LinearGradient(colors: [.white.opacity(0.25), .white.opacity(0.0)], startPoint: .topLeading, endPoint: .bottomTrailing))
                }
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [.white.opacity(0.6), .white.opacity(0.06), tint.opacity(0.4)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 1
                    )
            )
            .shadow(color: .black.opacity(0.35), radius: 7, x: 0, y: 4)
            .shadow(color: tint.opacity(0.18), radius: 10, x: 0, y: 0)
    }
}

extension View {
    func liquidGlass(tint: Color = .white, cornerRadius: CGFloat = 14) -> some View {
        modifier(LiquidGlass(tint: tint, cornerRadius: cornerRadius))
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
