import SwiftUI
import Charts

@main
struct FunPayDeskApp: App {
    var body: some Scene { WindowGroup { DeskView() } }
}

private struct DeskView: View {
    @AppStorage("dashboardAddress") private var address = ""
    @State private var dashboard: Dashboard?
    @State private var days = 30
    @State private var filter = "Все"
    @State private var currency = "RUB"
    @State private var search = ""
    @State private var error: String?
    @State private var loading = false
    @State private var demo = false
    @State private var connecting = false
    @State private var showingLogin = false
    @State private var direct = false
    @StateObject private var login = FunPayLogin()

    private let accent = Color(red: 0.26, green: 0.78, blue: 0.69)
    private var sales: [Sale] { dashboard?.period(days) ?? [] }
    private var closed: [Sale] { sales.filter { $0.status == "CLOSED" && $0.currency == currency } }
    private var refunds: [Sale] { sales.filter(\.refunded) }
    private var currencies: [String] { Array(Set(sales.map(\.currency))).sorted() }
    private var visible: [Sale] {
        sales.filter {
            (filter == "Все" || filter == $0.statusText || filter == "Возвраты" && $0.refunded) &&
            (search.isEmpty || $0.title.localizedCaseInsensitiveContains(search) || $0.id.localizedCaseInsensitiveContains(search))
        }
    }

    var body: some View {
        TabView {
            NavigationStack {
                if let dashboard {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 18) {
                            balance(dashboard)
                            controls
                            HStack(spacing: 10) {
                                metric("Закрыто", "\(sales.filter { $0.status == "CLOSED" }.count)", "checkmark.circle")
                                metric("В работе", "\(sales.filter { $0.status == "PAID" }.count)", "clock")
                                metric("Возвраты", "\(refunds.count)", "arrow.uturn.backward")
                            }
                            if !dashboard.complete {
                                Label("Доступна часть истории за 90 дней.", systemImage: "exclamationmark.triangle")
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                            if let error {
                                Label(error, systemImage: "exclamationmark.triangle").font(.footnote)
                            }
                            chart
                            products
                        }
                        .padding()
                    }
                    .refreshable { await reload() }
                } else {
                    ContentUnavailableView {
                        Label("FunPay Desk", systemImage: "chart.bar.xaxis")
                    } description: {
                        Text(error ?? "Войди в FunPay, чтобы увидеть баланс и продажи.")
                    } actions: {
                        Button("Войти в FunPay") { showingLogin = true }.buttonStyle(.borderedProminent)
                        Button("Посмотреть демо") { demo = true; dashboard = .demo; error = nil }
                    }
                }
            }
            .tabItem { Label("Обзор", systemImage: "chart.bar.xaxis") }

            NavigationStack {
                List {
                    Picker("Статус", selection: $filter) {
                        ForEach(["Все", "Закрыт", "Оплачен", "Возвраты"], id: \.self) { Text($0) }
                    }
                    if visible.isEmpty {
                        ContentUnavailableView("Заказов нет", systemImage: "tray")
                    }
                    ForEach(visible) { sale in
                        if let url = sale.orderURL, !demo {
                            Link(destination: url) { orderRow(sale) }.foregroundStyle(.primary)
                        } else {
                            orderRow(sale)
                        }
                    }
                }
                .navigationTitle("Заказы · \(days) дн.")
                .searchable(text: $search, prompt: "Услуга или номер заказа")
                .refreshable { await reload() }
            }
            .tabItem { Label("Заказы", systemImage: "list.bullet.rectangle") }

            NavigationStack {
                Form {
                    Section("Подключение") {
                        Button("Войти в FunPay") { showingLogin = true }
                        Button("Подключить свой сервер") { connecting = true }
                        if !address.isEmpty {
                            Button("Отключить", role: .destructive) {
                                DeskKeychain.remove()
                                address = ""; dashboard = nil; error = nil; demo = false
                            }
                        }
                    }
                }
                .navigationTitle("Настройки")
            }
            .tabItem { Label("Настройки", systemImage: "gearshape") }
        }
        .tint(accent)
        .overlay(alignment: .top) { if loading { ProgressView().padding(10).background(.regularMaterial, in: Capsule()) } }
        .sheet(isPresented: $showingLogin) {
            FunPayLoginSheet(login: login) { result in
                direct = true
                demo = false
                dashboard = result
                error = nil
                selectCurrency()
            }
        }
        .sheet(isPresented: $connecting) {
            ConnectionView(address: address) { endpoint, token in
                let result = try await DeskClient.fetch(address: endpoint, token: token)
                try DeskKeychain.save(token)
                address = endpoint
                dashboard = result
                direct = false
                demo = false
                error = nil
                selectCurrency()
                connecting = false
            }
        }
        .task { await reload() }
        .onChange(of: days) { selectCurrency() }
    }

    private func reload() async {
        if direct && !demo {
            guard !loading else { return }
            loading = true
            defer { loading = false }
            do {
                dashboard = try await login.dashboard()
                selectCurrency()
                error = nil
            } catch {
                self.error = (error as? FunPayLogin.LoginError)?.errorDescription
                    ?? "Не удалось обновить продажи. Проверь вход в FunPay."
            }
            return
        }
        guard !loading, !demo, !address.isEmpty, let token = DeskKeychain.read() else { return }
        let endpoint = address
        loading = true
        defer { loading = false }
        do {
            let result = try await DeskClient.fetch(address: endpoint, token: token)
            guard address == endpoint, DeskKeychain.read() == token, !demo else { return }
            dashboard = result
            selectCurrency()
            error = nil
        } catch {
            guard address == endpoint, DeskKeychain.read() == token, !demo else { return }
            self.error = (error as? DeskError)?.errorDescription ?? DeskError.unavailable.errorDescription
        }
    }

    private func selectCurrency() {
        if !currencies.contains(currency) { currency = currencies.first ?? "RUB" }
    }

    private func balance(_ dashboard: Dashboard) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(demo ? "Демо · баланс FunPay" : "Баланс FunPay", systemImage: "wallet.bifold")
                .font(.subheadline)
            Text(dashboard.balance.map { money($0, dashboard.balanceCurrency ?? "RUB") } ?? "Недоступен")
                .font(.system(.largeTitle, design: .rounded, weight: .semibold))
                .monospacedDigit()
            Text("Обновлено \(dashboard.updatedAt.formatted(date: .abbreviated, time: .shortened))")
                .font(.footnote)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(22)
        .foregroundStyle(.white)
        .background(
            LinearGradient(colors: [Color(red: 0.09, green: 0.27, blue: 0.28), Color(red: 0.04, green: 0.13, blue: 0.19)],
                           startPoint: .topLeading, endPoint: .bottomTrailing),
            in: RoundedRectangle(cornerRadius: 24)
        )
    }

    private var controls: some View {
        Picker("Период", selection: $days) {
            ForEach([7, 30, 90], id: \.self) { Text("\($0) дн.").tag($0) }
        }
        .pickerStyle(.segmented)
    }

    private func metric(_ label: String, _ value: String, _ symbol: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: symbol).foregroundStyle(accent)
            Text(value).font(.title2.monospacedDigit().weight(.semibold))
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 15))
    }

    private var chart: some View {
        let daily = Dictionary(grouping: closed, by: \.day)
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Сумма закрытых заказов").font(.headline)
                Spacer()
                if currencies.count > 1 {
                    Picker("Валюта", selection: $currency) {
                        ForEach(currencies, id: \.self) { Text($0).tag($0) }
                    }
                }
            }
            Text(money(closed.reduce(0) { $0 + $1.price }, currency)).font(.title2.monospacedDigit())
            if daily.isEmpty {
                Text("За выбранный период закрытых заказов нет.").font(.footnote).foregroundStyle(.secondary)
            } else {
                Chart(daily.keys.sorted(), id: \.self) { date in
                    BarMark(x: .value("Дата", String(date.suffix(5))),
                            y: .value("Сумма", daily[date, default: []].reduce(0) { $0 + $1.price }))
                        .foregroundStyle(accent)
                }
                .chartXAxis(.hidden)
                .frame(height: 126)
            }
        }
        .padding(16)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
    }

    private var products: some View {
        let groups = Dictionary(grouping: sales, by: \.title)
        let top = groups.keys.sorted {
            let lhs = groups[$0, default: []].count
            let rhs = groups[$1, default: []].count
            return lhs == rhs ? $0 < $1 : lhs > rhs
        }
        return VStack(alignment: .leading, spacing: 10) {
            Text("Популярные услуги").font(.headline)
            ForEach(Array(top.prefix(6)), id: \.self) { title in
                let orders = groups[title, default: []]
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title)
                        Text("Возвраты: \(orders.filter(\.refunded).count) из \(orders.count)")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text("\(orders.count)").monospacedDigit()
                }
                Divider()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func orderRow(_ sale: Sale) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(sale.title).font(.subheadline.bold())
                Text("#\(sale.id)  ·  \(sale.day)").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 4) {
                Text(money(sale.price, sale.currency)).font(.subheadline.monospacedDigit())
                Text(sale.statusText).font(.caption).foregroundStyle(sale.refunded ? Color.orange : Color.secondary)
            }
        }
        .padding(.vertical, 3)
    }

    private func money(_ amount: Double, _ currency: String) -> String {
        amount.formatted(.currency(code: currency).locale(Locale(identifier: "ru_RU")))
    }
}

private struct ConnectionView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var address: String
    @State private var token = ""
    @State private var loading = false
    @State private var error: String?
    let connect: (String, String) async throws -> Void

    init(address: String, connect: @escaping (String, String) async throws -> Void) {
        _address = State(initialValue: address)
        self.connect = connect
    }

    var body: some View {
        NavigationStack {
            Form {
                TextField("https://сервер", text: $address)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                SecureField("Ключ доступа", text: $token)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                if let error { Text(error).font(.footnote).foregroundStyle(.red) }
                Button {
                    Task { await submit() }
                } label: {
                    if loading { ProgressView() } else { Text("Подключить") }
                }
                .disabled(loading || address.isEmpty || token.isEmpty)
            }
            .navigationTitle("Подключение")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Закрыть") { dismiss() }.disabled(loading) } }
            .interactiveDismissDisabled(loading)
        }
    }

    private func submit() async {
        loading = true
        defer { loading = false }
        do {
            try await connect(address.trimmingCharacters(in: .whitespacesAndNewlines),
                              token.trimmingCharacters(in: .whitespacesAndNewlines))
        } catch {
            self.error = (error as? DeskError)?.errorDescription ?? DeskError.unavailable.errorDescription
        }
    }
}
