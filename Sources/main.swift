import AppKit
import SwiftUI

@main
struct SneakyStonkApp {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let model = AppModel()
    private var statusItem: NSStatusItem?
    private var floatingPanelController: FloatingPanelController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        model.load()
        configureStatusItem()
        configureFloatingPanel()
    }

    private func configureStatusItem() {
        let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.image = NSImage(systemSymbolName: "chart.line.uptrend.xyaxis", accessibilityDescription: "SneakyStonk")
        statusItem.button?.imagePosition = .imageOnly

        let menu = NSMenu()
        menu.addItem(NSMenuItem(title: "SneakyStonk", action: nil, keyEquivalent: ""))
        menu.addItem(NSMenuItem.separator())

        let opacityItem = NSMenuItem()
        opacityItem.view = MenuSliderView(
            title: "透明度",
            minimumValue: 0.35,
            maximumValue: 1,
            value: model.opacity
        ) { [weak self] value in
            self?.model.opacity = value
        }
        menu.addItem(opacityItem)

        let scaleItem = NSMenuItem()
        scaleItem.view = MenuSliderView(
            title: "大小",
            minimumValue: 0.75,
            maximumValue: 1,
            value: model.scale
        ) { [weak self] value in
            self?.model.scale = value
        }
        menu.addItem(scaleItem)

        menu.addItem(NSMenuItem.separator())
        let quitItem = NSMenuItem(title: "退出", action: #selector(quit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
        self.statusItem = statusItem
    }

    private func configureFloatingPanel() {
        let controller = FloatingPanelController(model: model)
        controller.show()
        floatingPanelController = controller
    }

    @objc private func quit() {
        model.save()
        NSApplication.shared.terminate(nil)
    }
}

@MainActor
final class AppModel: ObservableObject {
    @Published var watchedStocks: [WatchedStock] = [
        WatchedStock(name: "贵州茅台", code: "600519", market: .a, price: 1458.30, changePercent: 1.26),
        WatchedStock(name: "腾讯控股", code: "00700", market: .hk, price: 384.20, changePercent: -0.42),
        WatchedStock(name: "宁德时代", code: "300750", market: .a, price: 192.88, changePercent: 0.88),
        WatchedStock(name: "小米集团", code: "01810", market: .hk, price: 18.62, changePercent: 2.13)
    ]
    @Published var searchResults: [StockSearchResult] = []
    @Published var opacity: Double = 0.92 {
        didSet { save() }
    }
    @Published var scale: Double = 1.0 {
        didSet { save() }
    }
    @Published var floatingOrigin: CGPoint = CGPoint(x: 80, y: 600) {
        didSet { save() }
    }

    private let storage = AppStorage()
    private let quoteService: StockQuoteServicing = FreeStockQuoteService()
    private var refreshTask: Task<Void, Never>?

    init() {
        startRefreshing()
    }

    deinit {
        refreshTask?.cancel()
    }

    func load() {
        let state = storage.load()
        if !state.watchedStocks.isEmpty {
            watchedStocks = state.watchedStocks
        }
        opacity = state.opacity
        scale = state.scale
        floatingOrigin = state.floatingOrigin
    }

    func save() {
        storage.save(
            AppState(
                watchedStocks: watchedStocks,
                opacity: opacity,
                scale: scale,
                floatingOrigin: floatingOrigin
            )
        )
    }

    func search(_ query: String) {
        Task { @MainActor in
            searchResults = await quoteService.search(query: query)
        }
    }

    func add(_ result: StockSearchResult) {
        guard !watchedStocks.contains(where: { $0.code == result.code && $0.market == result.market }) else { return }
        watchedStocks.append(
            WatchedStock(
                name: result.name,
                code: result.code,
                market: result.market,
                price: result.price,
                changePercent: result.changePercent
            )
        )
        searchResults.removeAll()
        save()
    }

    func delete(_ stock: WatchedStock) {
        watchedStocks.removeAll { $0.id == stock.id }
        save()
    }

    private func startRefreshing() {
        refreshTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                watchedStocks = await quoteService.refresh(stocks: watchedStocks)
                save()
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }
}

final class FloatingPanelController: NSObject {
    private let model: AppModel
    private let panel: DraggablePanel

    init(model: AppModel) {
        self.model = model
        self.panel = DraggablePanel(contentRect: NSRect(origin: model.floatingOrigin, size: NSSize(width: 292, height: 184)))
        super.init()

        let contentView = FloatingRootView(model: model)
        panel.contentView = NSHostingView(rootView: contentView)
        panel.onMove = { [weak model, weak panel] in
            guard let frame = panel?.frame else { return }
            model?.floatingOrigin = frame.origin
        }
    }

    func show() {
        panel.orderFrontRegardless()
    }
}

final class DraggablePanel: NSPanel {
    var onMove: (() -> Void)?

    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isMovableByWindowBackground = true
        hidesOnDeactivate = false
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func mouseDragged(with event: NSEvent) {
        let origin = frame.origin
        setFrameOrigin(CGPoint(x: origin.x + event.deltaX, y: origin.y - event.deltaY))
        onMove?()
    }
}

struct FloatingRootView: View {
    @ObservedObject var model: AppModel
    @State private var isExpanded = false
    @State private var searchText = ""

    var body: some View {
        ZStack(alignment: .topTrailing) {
            if isExpanded {
                expandedView
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
            } else {
                collapsedView
                    .transition(.opacity.combined(with: .scale(scale: 0.86)))
            }
        }
        .scaleEffect(model.scale)
        .opacity(model.opacity)
        .frame(width: 292, height: 184, alignment: .topTrailing)
        .animation(.easeInOut(duration: 0.16), value: isExpanded)
        .onHover { hovering in
            isExpanded = hovering
        }
    }

    private var collapsedView: some View {
        Image(systemName: "chart.line.uptrend.xyaxis")
            .font(.system(size: 19, weight: .medium))
            .foregroundStyle(.secondary)
            .frame(width: 44, height: 44)
            .background(.ultraThinMaterial, in: Circle())
            .overlay(Circle().stroke(.white.opacity(0.16), lineWidth: 1))
            .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
            .padding(8)
    }

    private var expandedView: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "chart.line.uptrend.xyaxis")
                    .foregroundStyle(.secondary)
                Text("SneakyStonk")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Button {
                    searchText = ""
                    model.searchResults.removeAll()
                } label: {
                    Image(systemName: "plus")
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            }

            SearchBar(text: $searchText) { query in
                model.search(query)
            }

            if !model.searchResults.isEmpty {
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(model.searchResults) { result in
                            Button {
                                model.add(result)
                                searchText = ""
                            } label: {
                                SearchResultRow(result: result)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .frame(height: 74)
            } else {
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(model.watchedStocks) { stock in
                            StockRow(stock: stock) {
                                model.delete(stock)
                            }
                        }
                    }
                }
                .frame(height: 96)
            }
        }
        .padding(10)
        .frame(width: 292, height: 184)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(.white.opacity(0.12), lineWidth: 1))
        .shadow(color: .black.opacity(0.18), radius: 16, y: 8)
        .padding(8)
    }
}

struct StockRow: View {
    let stock: WatchedStock
    let onDelete: () -> Void
    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(stock.name)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                Text("\(stock.code) · \(stock.market.rawValue)")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(stock.priceText)
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                Text(stock.changeText)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(stock.changePercent >= 0 ? .red : .green)
            }
            if isHovering {
                Button(action: onDelete) {
                    Image(systemName: "trash")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 22, height: 22)
                        .background(.red.opacity(0.84), in: Circle())
                }
                .buttonStyle(.plain)
                .transition(.opacity.combined(with: .move(edge: .trailing)))
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 28)
        .background(isHovering ? Color.white.opacity(0.12) : Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
        .onHover { hovering in
            isHovering = hovering
        }
        .animation(.easeInOut(duration: 0.12), value: isHovering)
    }
}

struct SearchBar: View {
    @Binding var text: String
    let onChange: (String) -> Void

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
            TextField("名称 / 代码", text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 11))
                .onChange(of: text) { newValue in
                    onChange(newValue)
                }
        }
        .padding(.horizontal, 8)
        .frame(height: 24)
        .background(Color.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 8))
    }
}

struct SearchResultRow: View {
    let result: StockSearchResult

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(result.name)
                    .font(.system(size: 11, weight: .medium))
                Text("\(result.code) · \(result.market.rawValue)")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text("\(result.priceText)  \(result.changeText)")
                .font(.system(size: 10, weight: .medium, design: .rounded))
                .foregroundStyle(result.changePercent >= 0 ? .red : .green)
        }
        .padding(.horizontal, 8)
        .frame(height: 28)
        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }
}

final class MenuSliderView: NSView {
    private let valueLabel = NSTextField(labelWithString: "")
    private let onChange: (Double) -> Void

    init(title: String, minimumValue: Double, maximumValue: Double, value: Double, onChange: @escaping (Double) -> Void) {
        self.onChange = onChange
        super.init(frame: NSRect(x: 0, y: 0, width: 230, height: 46))

        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = .systemFont(ofSize: 12, weight: .medium)
        titleLabel.frame = NSRect(x: 12, y: 24, width: 70, height: 16)

        valueLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        valueLabel.alignment = .right
        valueLabel.frame = NSRect(x: 166, y: 24, width: 52, height: 16)

        let slider = NSSlider(value: value, minValue: minimumValue, maxValue: maximumValue, target: nil, action: nil)
        slider.frame = NSRect(x: 12, y: 4, width: 206, height: 20)
        slider.target = self
        slider.action = #selector(sliderChanged(_:))

        addSubview(titleLabel)
        addSubview(valueLabel)
        addSubview(slider)
        updateValueLabel(value)
    }

    required init?(coder: NSCoder) {
        nil
    }

    @objc private func sliderChanged(_ sender: NSSlider) {
        updateValueLabel(sender.doubleValue)
        onChange(sender.doubleValue)
    }

    private func updateValueLabel(_ value: Double) {
        valueLabel.stringValue = "\(Int(value * 100))%"
    }
}

protocol StockQuoteServicing {
    func search(query: String) async -> [StockSearchResult]
    func refresh(stocks: [WatchedStock]) async -> [WatchedStock]
}

struct FreeStockQuoteService: StockQuoteServicing {
    private let session: URLSession = .shared
    private let fallback = FallbackStockQuoteService()

    func search(query: String) async -> [StockSearchResult] {
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedQuery.isEmpty else { return [] }

        if let url = URL(string: "https://suggest3.sinajs.cn/suggest/type=11,12&key=\(trimmedQuery.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? trimmedQuery)") {
            do {
                var request = URLRequest(url: url)
                request.timeoutInterval = 4
                request.setValue("https://finance.sina.com.cn", forHTTPHeaderField: "Referer")
                let (data, _) = try await session.data(for: request)
                if let body = data.stringFromSinaResponse {
                    let results = parseSuggestResponse(body)
                    if !results.isEmpty { return results }
                }
            } catch {
                NSLog("SneakyStonk search fallback: \(error.localizedDescription)")
            }
        }

        return await fallback.search(query: trimmedQuery)
    }

    func refresh(stocks: [WatchedStock]) async -> [WatchedStock] {
        guard !stocks.isEmpty else { return [] }
        let symbols = stocks.map(sinaSymbol(for:)).joined(separator: ",")
        guard let url = URL(string: "https://hq.sinajs.cn/list=\(symbols)") else { return stocks }

        do {
            var request = URLRequest(url: url)
            request.timeoutInterval = 4
            request.setValue("https://finance.sina.com.cn", forHTTPHeaderField: "Referer")
            let (data, _) = try await session.data(for: request)
            guard let body = data.stringFromSinaResponse else { return stocks }
            let quotes = parseQuoteResponse(body)
            return stocks.map { stock in
                guard let quote = quotes[sinaSymbol(for: stock)] else { return stock }
                var refreshed = stock
                refreshed.price = quote.price
                refreshed.changePercent = quote.changePercent
                return refreshed
            }
        } catch {
            NSLog("SneakyStonk refresh fallback: \(error.localizedDescription)")
            return await fallback.refresh(stocks: stocks)
        }
    }

    private func parseSuggestResponse(_ body: String) -> [StockSearchResult] {
        guard let payload = body.components(separatedBy: "=\"").dropFirst().first?.components(separatedBy: "\";").first else { return [] }
        return payload.split(separator: ";").compactMap { item in
            let fields = item.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
            guard fields.count >= 5 else { return nil }
            let symbol = fields[3]
            let name = fields[4].isEmpty ? fields[0] : fields[4]
            guard let market = market(fromSinaSymbol: symbol) else { return nil }
            let code = code(fromSinaSymbol: symbol, market: market)
            return StockSearchResult(name: name, code: code, market: market, price: 0, changePercent: 0)
        }
    }

    private func parseQuoteResponse(_ body: String) -> [String: QuoteSnapshot] {
        var snapshots: [String: QuoteSnapshot] = [:]
        for line in body.components(separatedBy: .newlines) {
            guard let variable = line.components(separatedBy: "=").first?.replacingOccurrences(of: "var hq_str_", with: ""),
                  let payload = line.components(separatedBy: "=\"").dropFirst().first?.components(separatedBy: "\";").first,
                  !payload.isEmpty else { continue }
            let fields = payload.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
            if variable.hasPrefix("hk") {
                guard fields.count > 7,
                      let previousClose = Double(fields[3]),
                      let price = Double(fields[6]) else { continue }
                let changePercent = previousClose == 0 ? 0 : (price - previousClose) / previousClose * 100
                snapshots[variable] = QuoteSnapshot(price: price, changePercent: changePercent)
            } else {
                guard fields.count > 3,
                      let open = Double(fields[1]),
                      let previousClose = Double(fields[2]),
                      let price = Double(fields[3]) else { continue }
                let displayPrice = price == 0 ? open : price
                let changePercent = previousClose == 0 ? 0 : (displayPrice - previousClose) / previousClose * 100
                snapshots[variable] = QuoteSnapshot(price: displayPrice, changePercent: changePercent)
            }
        }
        return snapshots
    }

    private func sinaSymbol(for stock: WatchedStock) -> String {
        stock.market == .hk ? "hk\(stock.code)" : "\(aSharePrefix(for: stock.code))\(stock.code)"
    }

    private func aSharePrefix(for code: String) -> String {
        code.hasPrefix("6") ? "sh" : "sz"
    }

    private func market(fromSinaSymbol symbol: String) -> StockMarket? {
        if symbol.hasPrefix("hk") { return .hk }
        if symbol.hasPrefix("sh") || symbol.hasPrefix("sz") { return .a }
        return nil
    }

    private func code(fromSinaSymbol symbol: String, market: StockMarket) -> String {
        switch market {
        case .a:
            return String(symbol.dropFirst(2))
        case .hk:
            return String(symbol.dropFirst(2))
        }
    }
}

struct QuoteSnapshot {
    let price: Double
    let changePercent: Double
}

struct FallbackStockQuoteService: StockQuoteServicing {
    private let candidates: [StockSearchResult] = [
        StockSearchResult(name: "贵州茅台", code: "600519", market: .a, price: 1458.30, changePercent: 1.26),
        StockSearchResult(name: "宁德时代", code: "300750", market: .a, price: 192.88, changePercent: 0.88),
        StockSearchResult(name: "招商银行", code: "600036", market: .a, price: 36.24, changePercent: -0.31),
        StockSearchResult(name: "腾讯控股", code: "00700", market: .hk, price: 384.20, changePercent: -0.42),
        StockSearchResult(name: "小米集团", code: "01810", market: .hk, price: 18.62, changePercent: 2.13),
        StockSearchResult(name: "美团", code: "03690", market: .hk, price: 121.70, changePercent: 0.74)
    ]

    func search(query: String) async -> [StockSearchResult] {
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmedQuery.isEmpty else { return [] }
        return candidates.filter { result in
            result.name.lowercased().contains(trimmedQuery)
                || result.code.lowercased().contains(trimmedQuery)
                || result.market.rawValue.lowercased().contains(trimmedQuery)
        }
    }

    func refresh(stocks: [WatchedStock]) async -> [WatchedStock] {
        stocks.map { stock in
            var refreshed = stock
            let delta = Double.random(in: -0.35...0.35)
            refreshed.price = max(0.01, stock.price * (1 + delta / 100))
            refreshed.changePercent = stock.changePercent + Double.random(in: -0.08...0.08)
            return refreshed
        }
    }
}

struct AppStorage {
    private let stateURL: URL = {
        let baseURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return baseURL.appendingPathComponent("SneakyStonk/state.json")
    }()

    func load() -> AppState {
        guard let data = try? Data(contentsOf: stateURL),
              let state = try? JSONDecoder().decode(AppState.self, from: data) else {
            return AppState.default
        }
        return state
    }

    func save(_ state: AppState) {
        do {
            try FileManager.default.createDirectory(at: stateURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(state)
            try data.write(to: stateURL, options: .atomic)
        } catch {
            NSLog("SneakyStonk failed to save state: \(error.localizedDescription)")
        }
    }
}

struct AppState: Codable {
    let watchedStocks: [WatchedStock]
    let opacity: Double
    let scale: Double
    let floatingOrigin: CGPoint

    static let `default` = AppState(
        watchedStocks: [],
        opacity: 0.92,
        scale: 1.0,
        floatingOrigin: CGPoint(x: 80, y: 600)
    )
}

struct WatchedStock: Identifiable, Codable, Equatable {
    let id: UUID
    let name: String
    let code: String
    let market: StockMarket
    var price: Double
    var changePercent: Double

    init(id: UUID = UUID(), name: String, code: String, market: StockMarket, price: Double, changePercent: Double) {
        self.id = id
        self.name = name
        self.code = code
        self.market = market
        self.price = price
        self.changePercent = changePercent
    }

    var priceText: String {
        String(format: "%.2f", price)
    }

    var changeText: String {
        String(format: "%@%.2f%%", changePercent >= 0 ? "+" : "", changePercent)
    }
}

struct StockSearchResult: Identifiable, Equatable {
    let id = UUID()
    let name: String
    let code: String
    let market: StockMarket
    let price: Double
    let changePercent: Double

    var priceText: String {
        String(format: "%.2f", price)
    }

    var changeText: String {
        String(format: "%@%.2f%%", changePercent >= 0 ? "+" : "", changePercent)
    }
}

enum StockMarket: String, Codable {
    case a = "A"
    case hk = "HK"
}

extension Data {
    var stringFromSinaResponse: String? {
        let gb18030 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        let encodings: [String.Encoding] = [.utf8, gb18030]
        for encoding in encodings {
            if let string = String(data: self, encoding: encoding) {
                return string
            }
        }
        return nil
    }
}
