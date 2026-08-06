//
//  BRNetworkStatus.swift
//  BRNetwork
//
//  Created by BR on 2026/7/23.
//

import BRFoundation
import Network


/// `BRNetworkStatus` 監測網路狀態並提供自適應 timeout
///
///  ``` swift
///  BRNetworkStatus.maxTimeout = 60
///
///  if await BRNetworkStatus.isConnected {
///      let timeout = await BRNetworkStatus.dynamicTimeout(for: "fetch User")
///  }
///  ```
public actor BRNetworkStatus {
    
    
    /// 網路介面
    public enum Interface: String, Sendable {
        /// Wifi
        case wifi
        
        /// 行動網路
        case cellular
        
        /// 有線網路
        case wiredEthernet
        
        /// 其他不明網路
        case other
        
        /// 無網路
        case none
    }
    
    
    // MARK: - 校正參數
    
    
    /// 每個 API 花費時間採樣數
    public static var maxSamples = 5
    
    /// 動態超時時間 = 最大歷史花費時間 * timeoutMultiplier
    public static var timeoutMultiplier = 1.5
    
    /// 重試超時時間 = 上次失敗時間 * retryMultiplier
    public static var retryMultiplier = 2.0
    
    /// 最小超時時間
    public static var minTimeout: TimeInterval = 5
    
    /// 最大超時時間
    public static var maxTimeout: TimeInterval = 120
    
    /// 尚未套用自適應 timeout 時的預設值（如直接取用 `BRRequest.timeout`）
    public static var defaultTimeout: TimeInterval = 30
    
    
    // MARK: - 狀態
    
    
    private static let shared = BRNetworkStatus()
    
    private let monitor = NWPathMonitor()
    private let monitorQueue = DispatchQueue(label: "com.br.network.status.monitor")
    
    /// 以「網路介面 → API 名稱（request.name）」分層記錄的請求耗時樣本
    private var durations: [Interface: [String: [TimeInterval]]] = [:]
    
    private var isConnected = false
    private var interface: Interface = .none
    private var isExpensive = false
    private var isConstrained = false
    
    
    // MARK: - Public
    
    
    /// 是否有連網
    public static var isConnected: Bool {
        get async { await shared.isConnected }
    }
    
    
    /// 網路類型
    public static var interface: Interface {
        get async { await shared.interface }
    }
    
    
    /// 是否為 WiFi
    public static var isWiFi: Bool {
        get async { await shared.interface == .wifi }
    }
    
    
    /// 是否為吃流量的連線（如個人熱點、行動網路）
    public static var isExpensive: Bool {
        get async { await shared.isExpensive }
    }
    
    
    /// 是否為低數據模式（使用者開啟省流量）
    public static var isConstrained: Bool {
        get async { await shared.isConstrained }
    }
    
    
    /// 紀錄網路請求花費時間（以 API 名稱 `request.name` 為 key，依當前網路介面分別累積）
    public static func record(duration: TimeInterval, name: String?) {
        guard duration > 0 else { return }
        guard let name else { return }
        Task {
            await shared.append(duration: duration, name: name)
        }
    }
    
    
    /// 根據指定 API（`request.name`）在當前網路介面的歷史最大回應時間，計算自適應 Timeout 時長
    public static func dynamicTimeout(for name: String?) async -> TimeInterval {
        guard let name else { return Self.defaultTimeout }
        return await shared.adaptiveTimeout(for: name)
    }
    
    
    /// 根據上次失敗時間，計算重試 Timeout 時長
    public static func retryTimeout(base: TimeInterval) -> TimeInterval {
        let suggested = base * Self.retryMultiplier
        return min(max(suggested, Self.minTimeout), Self.maxTimeout)
    }
    
    
    // MARK: - Init
    
    
    private init() {
        monitor.pathUpdateHandler = { path in
            Task {
                await BRNetworkStatus.shared.updateNetworkStatus(with: path)
            }
        }
        monitor.start(queue: monitorQueue)
    }
    
    
    deinit {
        monitor.cancel()
    }
    
    
    // MARK: - Private
    
    
    private func updateNetworkStatus(with path: NWPath) {
        let interface: Interface
        
        if path.status != .satisfied {
            interface = .none
        } else if path.usesInterfaceType(.wifi) {
            interface = .wifi
        } else if path.usesInterfaceType(.cellular) {
            interface = .cellular
        } else if path.usesInterfaceType(.wiredEthernet) {
            interface = .wiredEthernet
        } else {
            interface = .other
        }
        
        #BRLog(.network, .info, "[Network] Interface: \(interface.rawValue), isExpensive: \(path.isExpensive), isConstrained: \(path.isConstrained)")
        
        self.isConnected = path.status == .satisfied
        self.interface = interface
        self.isExpensive = path.isExpensive
        self.isConstrained = path.isConstrained
    }
    
    
    private func append(duration: TimeInterval, name: String) {
        var apiSamples = durations[interface, default: [:]]
        var samples = apiSamples[name, default: []]
        
        samples.append(duration)
        if samples.count > Self.maxSamples {
            samples.removeFirst(samples.count - Self.maxSamples)
        }
        
        apiSamples[name] = samples
        durations[interface] = apiSamples
    }
    
    
    private func adaptiveTimeout(for name: String) -> TimeInterval {
        guard let recentMax = recentMaxDuration(for: interface, name: name) else {
            return baseTimeout(for: interface)
        }
        let suggested = recentMax * Self.timeoutMultiplier
        return min(max(suggested, Self.minTimeout), Self.maxTimeout)
    }
    
    
    /// 指定 API 在某介面「最近樣本中的最大耗時」
    private func recentMaxDuration(for interface: Interface, name: String) -> TimeInterval? {
        durations[interface]?[name]?.max()
    }
    
    
    /// 尚無樣本時的基準 timeout；省流量模式（isConstrained）下傳輸受限、較慢，放寬基準
    private func baseTimeout(for interface: Interface) -> TimeInterval {
        let base: TimeInterval
        switch interface {
        case .wifi, .wiredEthernet: base = 15
        case .cellular: base = 30
        case .other: base = 20
        case .none: base = 30
        }
        return isConstrained ? base * 1.5 : base
    }
    
    
}
