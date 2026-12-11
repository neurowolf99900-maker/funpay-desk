import SwiftUI
import Charts

@main
struct FunPayDeskApp: App {
    var body: some Scene { WindowGroup { DeskView() } }
}

private struct DeskView: View {
    @AppStorage("dashboardAddress") private var address = ""
    @AppStorage("directLoginPreferred") private var directLoginPreferred = false
    @State private var dashboard: Dashboard?
    @State private var days = 30
    @State private var month = ""
    @State private var monthly = false
    @State private var chartMetric = "Выручка"
    @State private var filter = "Все"
    @State private var currency = "RUB"
    @State private var search = ""
    @State private var error: String?
    @State private var loading = false
    @State private var demo = false
    @State private var connecting = false
    @State private var showingLogin = false
    @State private var browserPage: URL?
    @State private var direct = false
    @State private var favorites = DashboardCache.read(Set<String>.self, name: "favorite-buyers.json") ?? []
    @StateObject private var login = FunPayLogin()

    private let accent = Color(red: 0.26, green: 0.78, blue: 0.69)
    private var sales: [Sale] {
        guard let dashboard else { return [] }
        return month.isEmpty ? dashboard.period(days) : dashboard.orders.filter { $0.day.hasPrefix(month) }
    }
    private var closed: [Sale] { sales.filter { $0.status == "CLOSED" && $0.currency == currency } }
    private var refunds: [Sale] { sales.filter(\.refunded) }
    private var currencies: [String] { Array(Set(sales.map(\.currency))).sorted() }
    private var openPaid: [Sale] { sales.filter { $0.status == "PAID" } }
    private var months: [String] {
        Array(Set((dashboard?.orders ?? []).map { String($0.day.prefix(7)) })).sorted(by: >)
    }
    private var visible: [Sale] {
        sales.filter {
            (filter == "Все" || filter == $0.statusText || filter == "Возвраты" && $0.refunded ||
             filter == "Проблемные" && $0.needsAttention) &&
            (search.isEmpty || $0.title.localizedCaseInsensitiveContains(search) ||
             $0.id.localizedCaseInsensitiveContains(search) || $0.buyer?.localizedCaseInsensitiveContains(search) == true)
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
                                metric("В работе", "\(openPaid.count)", "clock")
                                metric("Возвраты", "\(refunds.count)", "arrow.uturn.backward")
                            }
                            if !dashboard.complete {
                                Label("История загружена частично.", systemImage: "exclamationmark.triangle")
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                            if let error {
                                Label(error, systemImage: "exclamationmark.triangle").font(.footnote)
                                if direct { Button("Открыть вход в FunPay") { openFunPay() }.font(.footnote) }
                            }
                            chart
                            details
                            products
                            recent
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
                        Button("Войти в FunPay") { openFunPay() }.buttonStyle(.borderedProminent)
                        Button("Посмотреть демо") { demo = true; dashboard = .demo; error = nil }
                    }
                }
            }
            .tabItem { Label("Обзор", systemImage: "chart.bar.xaxis") }

            NavigationStack {
                List {
                    Picker("Статус", selection: $filter) {
                        ForEach(["Все", "Закрыт", "Оплачен", "Не оплачен", "Возвраты", "Проблемные"], id: \.self) { Text($0) }
                    }
                    if visible.isEmpty {
                        ContentUnavailableView("Заказов нет", systemImage: "tray",
                                               description: filter == "Не оплачен"
                                               ? Text("FunPay показывает неоплаченные заказы только если они есть в доступном списке продаж.") : nil)
                    }
                    ForEach(visible) { sale in
                        if let url = sale.orderURL, !demo, direct {
                            Button { openFunPay(url) } label: { orderRow(sale) }.foregroundStyle(.primary)
                                .contextMenu {
                                    if let buyer = sale.buyer {
                                        Button(favorites.contains(buyer) ? "Убрать клиента из избранного" : "Добавить клиента в избранное",
                                               systemImage: favorites.contains(buyer) ? "star.slash" : "star") {
                                            toggleFavorite(buyer)
                                        }
                                    }
                                }
                        } else if let url = sale.orderURL, !demo {
                            Link(destination: url) { orderRow(sale) }.foregroundStyle(.primary)
                        } else {
                            orderRow(sale)
                        }
                    }
                }
                .navigationTitle(month.isEmpty ? "Заказы · \(days) дн." : "Заказы · \(month)")
                .searchable(text: $search, prompt: "Услуга, покупатель или номер")
                .refreshable { await reload() }
            }
            .tabItem { Label("Заказы", systemImage: "list.bullet.rectangle") }

            NavigationStack {
                customers
            }
            .tabItem { Label("Клиенты", systemImage: "person.2") }

            NavigationStack {
                Form {
                    Section("Подключение") {
                        Button("Войти в FunPay") { openFunPay() }
                        Button("Подключить свой сервер") { connecting = true }
                        if !address.isEmpty {
                            Button("Отключить", role: .destructive) {
                                DeskKeychain.remove()
                                address = ""; dashboard = nil; error = nil; demo = false
                            }
                        }
                    }
                    Section("Магазин") {
                        Button("Мои лоты на FunPay") { openFunPay(login.profile(for: dashboard?.sellerId)) }
                        Button("Мои продажи на FunPay") { openFunPay(FunPayLogin.sales) }
                        Text("На странице FunPay можно добавить лот или изменить цену.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .navigationTitle("Настройки")
            }
            .tabItem { Label("Настройки", systemImage: "gearshape") }
        }
        .tint(accent)
        .overlay(alignment: .top) { if loading { ProgressView().padding(10).background(.regularMaterial, in: Capsule()) } }
        .sheet(isPresented: $showingLogin) {
            FunPayLoginSheet(login: login, initialPage: browserPage) { result in
                direct = true
                directLoginPreferred = true
                demo = false
                error = nil
                setDirectDashboard(result)
            }
        }
        .sheet(isPresented: $connecting) {
            ConnectionView(address: address) { endpoint, token in
                let result = try await DeskClient.fetch(address: endpoint, token: token)
                try DeskKeychain.save(token)
                address = endpoint
                dashboard = result
                direct = false
                directLoginPreferred = false
                demo = false
                error = nil
                selectCurrency()
                connecting = false
            }
        }
        .task { await restore() }
        .onChange(of: days) { selectCurrency() }
        .onChange(of: month) { selectCurrency() }
    }

    private func openFunPay(_ page: URL? = nil) {
        browserPage = page
        showingLogin = true
    }

    private func setDirectDashboard(_ result: Dashboard) {
        let updated: Dashboard
        if !result.complete, let previous = dashboard, let seller = result.sellerId, seller == previous.sellerId {
            let ids = Set(result.orders.map(\.id))
            let cutoff = result.orders.map(\.day).min()
            let retained = previous.orders.filter { order in
                !ids.contains(order.id) && (cutoff.map { order.day < $0 } ?? true)
            }
            updated = Dashboard(balance: result.balance, balanceCurrency: result.balanceCurrency,
                                updatedAt: result.updatedAt, asOf: result.asOf, complete: false,
                                orders: result.orders + retained,
                                historyDays: result.historyDays, sellerId: seller)
        } else {
            updated = result
        }
        dashboard = updated
        if !month.isEmpty && !months.contains(month) { month = "" }
        selectCurrency()
        do {
            try DashboardCache.save(updated, name: "funpay-dashboard.json")
        } catch {
            self.error = "Обновление получено, но сохранить его на телефоне не удалось."
        }
    }

    private func restore() async {
        if !directLoginPreferred, !address.isEmpty { await reload(); return }
        guard !loading, dashboard == nil, !demo else { return }
        let previouslyConnected = directLoginPreferred
        if previouslyConnected {
            direct = true
            dashboard = DashboardCache.read(Dashboard.self, name: "funpay-dashboard.json")
        }
        selectCurrency()
        loading = true
        defer { loading = false }
        do {
            let result = try await login.restoreDashboard()
            guard !demo, address.isEmpty || directLoginPreferred else { return }
            directLoginPreferred = true
            direct = true
            error = nil
            setDirectDashboard(result)
        } catch {
            guard !demo, previouslyConnected, directLoginPreferred else { return }
            self.error = (error as? FunPayLogin.LoginError)?.errorDescription
                ?? "Не удалось обновить продажи. Проверь вход в FunPay."
        }
    }

    private func reload() async {
        if direct && !demo {
            guard !loading else { return }
            loading = true
            defer { loading = false }
            do {
                let result = if login.browser.url == nil {
                    try await login.restoreDashboard()
                } else {
                    try await login.dashboard()
                }
                error = nil
                setDirectDashboard(result)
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
        VStack(spacing: 10) {
            Picker("Период", selection: $days) {
                ForEach((dashboard?.historyDays ?? 90) > 90 ? [7, 30, 90, 365] : [7, 30, 90], id: \.self) {
                    Text($0 == 365 ? "Год" : "\($0) дн.").tag($0)
                }
            }
            .pickerStyle(.segmented)
            .disabled(!month.isEmpty)
            if !months.isEmpty {
                HStack {
                    Text("Месяц").foregroundStyle(.secondary)
                    Spacer()
                    Picker("Месяц", selection: $month) {
                        Text("Скользящий период").tag("")
                        ForEach(months, id: \.self) { Text(monthName($0)).tag($0) }
                    }
                    .labelsHidden()
                }
            }
        }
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
        let rows = chartMetric == "Выручка" ? closed : chartMetric == "Возвраты" ? refunds : sales
        let grouped = Dictionary(grouping: rows) { monthly ? String($0.day.prefix(7)) : $0.day }
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Динамика").font(.headline)
                Spacer()
                if currencies.count > 1 {
                    Picker("Валюта", selection: $currency) {
                        ForEach(currencies, id: \.self) { Text($0).tag($0) }
                    }
                }
            }
            Picker("Что показать", selection: $chartMetric) {
                ForEach(["Выручка", "Заказы", "Возвраты"], id: \.self) { Text($0) }
            }.pickerStyle(.segmented)
            Picker("Группировка", selection: $monthly) {
                Text("По дням").tag(false)
                Text("По месяцам").tag(true)
            }.pickerStyle(.segmented)
            Text(chartMetric == "Выручка" ? money(closed.reduce(0) { $0 + $1.price }, currency) : "\(rows.count)")
                .font(.title2.monospacedDigit())
            if grouped.isEmpty {
                Text("За выбранный период данных нет.").font(.footnote).foregroundStyle(.secondary)
            } else {
                Chart(grouped.keys.sorted(), id: \.self) { date in
                    let bucket = grouped[date, default: []]
                    let value = chartMetric == "Выручка" ? bucket.reduce(0) { $0 + $1.price } : Double(bucket.count)
                    BarMark(x: .value("Период", date), y: .value("Значение", value))
                        .foregroundStyle(accent)
                }
                .chartXAxis {
                    let keys = grouped.keys.sorted()
                    let stride = max(1, (keys.count + 3) / 4)
                    AxisMarks(values: keys.enumerated().filter { $0.offset % stride == 0 }.map(\.element)) { value in
                        AxisTick()
                        AxisValueLabel {
                            if let day = value.as(String.self) {
                                Text(monthly ? monthName(day) : String(day.suffix(5)))
                            }
                        }
                    }
                }
                .frame(height: 155)
            }
        }
        .padding(16)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
    }

    private var details: some View {
        let revenue = closed.reduce(0.0) { $0 + $1.price }
        let total = sales.count
        let refundRate = total == 0 ? 0 : Double(refunds.count) / Double(total)
        return VStack(alignment: .leading, spacing: 10) {
            Text("Показатели периода").font(.headline)
            LabeledContent("Средний закрытый заказ", value: closed.isEmpty ? "—" : money(revenue / Double(closed.count), currency))
            LabeledContent("Оплачено, ещё открыто", value: money(openPaid.filter { $0.currency == currency }.reduce(0) { $0 + $1.price }, currency))
            LabeledContent("Сумма возвратов", value: money(refunds.filter { $0.currency == currency }.reduce(0) { $0 + $1.price }, currency))
            LabeledContent("Доля возвратов", value: refundRate.formatted(.percent.precision(.fractionLength(1))))
            LabeledContent("Всего заказов", value: "\(total)")
        }
        .font(.subheadline)
    }

    private var recent: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Последние заказы").font(.headline)
            ForEach(Array(sales.prefix(5))) { order in
                if direct, let url = order.orderURL {
                    Button { openFunPay(url) } label: { orderRow(order) }.foregroundStyle(.primary)
                } else {
                    orderRow(order)
                }
            }
        }
    }

    private var customers: some View {
        let counts = sales.reduce(into: [String: Int]()) { result, sale in
            if let buyer = sale.buyer { result[buyer, default: 0] += 1 }
        }
        let names = Set(counts.keys.filter { counts[$0, default: 0] > 1 }).union(favorites).sorted {
            if favorites.contains($0) != favorites.contains($1) { return favorites.contains($0) }
            let lhs = counts[$0, default: 0], rhs = counts[$1, default: 0]
            return lhs == rhs ? $0 < $1 : lhs > rhs
        }
        return List {
            if names.isEmpty {
                ContentUnavailableView("Нет повторных покупателей", systemImage: "person.2",
                                       description: Text("Здесь появятся покупатели с несколькими заказами за выбранный период."))
            }
            ForEach(names, id: \.self) { name in
                HStack {
                    VStack(alignment: .leading) {
                        Text(name)
                        Text("Заказы за период: \(counts[name, default: 0])").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    favoriteButton(name)
                }
            }
        }
        .navigationTitle("Клиенты")
        .refreshable { await reload() }
    }

    private func favoriteButton(_ buyer: String) -> some View {
        Button {
            toggleFavorite(buyer)
        } label: {
            Image(systemName: favorites.contains(buyer) ? "star.fill" : "star")
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(favorites.contains(buyer) ? "Убрать из избранного" : "Добавить в избранное")
    }

    private func toggleFavorite(_ buyer: String) {
        if favorites.contains(buyer) { favorites.remove(buyer) } else { favorites.insert(buyer) }
        do {
            try DashboardCache.save(favorites, name: "favorite-buyers.json")
        } catch {
            self.error = "Не удалось сохранить избранного покупателя."
        }
    }

    private func monthName(_ month: String) -> String {
        let input = DateFormatter()
        input.locale = Locale(identifier: "en_US_POSIX")
        input.dateFormat = "yyyy-MM"
        guard let date = input.date(from: month) else { return month }
        return date.formatted(Date.FormatStyle().month(.abbreviated).year().locale(Locale(identifier: "ru_RU")))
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
                if let buyer = sale.buyer { Text(buyer).font(.caption).foregroundStyle(.secondary) }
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
