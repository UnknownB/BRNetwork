//
//  BRRequest.swift
//
//
//  Created by BR on 2024/12/4.
//

import BRFoundation


/// `BRRequest` 封裝網路請求資訊
///
///  # 功能
///
///  - 提供 DSL 語法建立
///  - 提供 Log 打印
///  - Release 模式下隱藏 url、header 資訊
///
///  # 範例
///
///  ``` swift
///  BRRequest.get(url)
///      .name("fetch User")
///  ```
public class BRRequest: CustomStringConvertible {
        
    public enum Method: String {
        case get, post, put, patch, delete
    }
        
    public enum BodyType {
        case none, json, raw, multipart
    }
    
    public let url: URL
    public var method: Method
    public var bodyType: BodyType
    
    public var name: String?
    public var httpShouldHandleCookies: Bool = true
    public var cachePolicy: URLRequest.CachePolicy = .useProtocolCachePolicy
    public var cacheEnabled: Bool = true
    public var onCustomErrorMessage: ((Int?, String?) -> String?)?
    
    public private(set) var headers: [String: String] = [:]
    public private(set) var queryParams: [String: String] = [:]
    public private(set) var bodyParams: [String: Any] = [:]
    public private(set) var uploadParts: [BRUploadPart] = []

    private let maskMark = "****"
    private var maskedHeaders: [String: String] = [:]
    private var maskedQueryParams: [String: String] = [:]
    private var maskedBodyParams: [String: Any] = [:]
    
    
    // MARK: - Timeout
    

    /// 使用者自訂 timeout 時間
    public var customTimeout: TimeInterval? = nil
    
    /// 計算出的自適應時間
    var dynamicTimeout: TimeInterval? = nil
    
    /// 超時錯誤的延長時間
    var retryTimeout: TimeInterval? = nil

    
    /// 請求發出的 timeout 時間
    public var timeout: TimeInterval {
        retryTimeout ?? customTimeout ?? dynamicTimeout ?? BRNetworkStatus.defaultTimeout
    }
    
    
    // MARK: - URLRequest


    public init(_ url: URL, method: Method, bodyType: BodyType) {
        self.url = url
        self.method = method
        self.bodyType = bodyType
    }
    
    
    public func urlRequest() throws -> URLRequest {
        guard let url = url.br.appendingQuery(from: queryParams) else {
            fatalError("Invalid query params")
        }
        var request = URLRequest(url: url)
        request.httpMethod = method.rawValue
        request.allHTTPHeaderFields = headers
        request.timeoutInterval = timeout
        request.httpShouldHandleCookies = self.httpShouldHandleCookies
        request.cachePolicy = cachePolicy
        
        switch bodyType {
        case .json:
            request.httpBody = try? JSONSerialization.data(withJSONObject: bodyParams)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        case .raw:
            let raws = bodyParams.map { "\($0.key)=\($0.value)" }.joined(separator: "&")
            request.httpBody = raws.data(using: .utf8)
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        case .multipart:
            let boundary = "Boundary-\(UUID().uuidString)"
            request.httpBody = multipartBody(params: bodyParams, parts: uploadParts, boundary: boundary)
            request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        case .none: break
        }
        return request
    }

    
    /// 格式化 Request 的詳細資訊
    public var description: String {
        var description = "Request:\n"
        description += "    Name: \(name ?? "nil")\n"
        description += "    Timeout: \(timeout)\n"
        description += "    Cookies: \(httpShouldHandleCookies)\n"

        #if DEBUG
        description += "    URL: \(url.absoluteString)\n"
        #else
        description += "    URL: ****\(url.lastPathComponent)\n"
        #endif
        
        description += "    Method: \(method.rawValue)\n"
        
        #if DEBUG
        description += "    Headers: \n"
        maskedHeaders.br.sortedByKey(<).forEach { key, value in
            description += "        \(key): \(value)\n"
        }
        #endif

        description += "    Query: \n"
        maskedQueryParams.br.sortedByKey(<).forEach { key, value in
            description += "        \(key): \(value)\n"
        }

        description += "    Body: \n"
        maskedBodyParams.br.sortedByKey(<).forEach { key, value in
            description += "        \(key): \(value)\n"
        }
        
        description += "    Parts: \n"
        uploadParts.forEach { value in
            description += "        \(value.key)\n"
        }
        return description
    }
    
    
    // MARK: - Multipart
    
    
    /// 依 RFC 7578 組成 multipart/form-data body
    private func multipartBody(params: [String: Any], parts: [BRUploadPart], boundary: String) -> Data {
        var body = Data()

        for (key, value) in params {
            body.append(multipartParams(key: key, value: value, boundary: boundary))
        }

        for part in parts {
            body.append(multipartFile(part, boundary: boundary))
        }

        body.append("--\(boundary)--\r\n".data(using: .utf8)!)
        return body
    }


    private func multipartParams(key: String, value: Any, boundary: String) -> Data {
        var parts = Data()

        switch value {
        case let values as [Any]:
            for value in values {
                parts.append(multipartParams(key: key, value: value, boundary: boundary))
            }

        case let dictionary as [String: Any]:
            for (subKey, value) in dictionary {
                parts.append(multipartParams(key: "\(key)[\(subKey)]", value: value, boundary: boundary))
            }

        default:
            parts.append(multipartParam(key: key, value: value, boundary: boundary))
        }
        return parts
    }


    private func multipartParam(key: String, value: Any, boundary: String) -> Data {
        let name = key.br.multipartEscaped

        var part = Data()
        part.append("--\(boundary)\r\n".data(using: .utf8)!)
        part.append("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".data(using: .utf8)!)
        part.append("\(value)".data(using: .utf8)!)
        part.append("\r\n".data(using: .utf8)!)
        return part
    }


    private func multipartFile(_ uploadPart: BRUploadPart, boundary: String) -> Data {
        let name = uploadPart.key.br.multipartEscaped
        let filename = uploadPart.filename.br.multipartEscaped

        var part = Data()
        part.append("--\(boundary)\r\n".data(using: .utf8)!)
        part.append("Content-Disposition: form-data; name=\"\(name)\"; filename=\"\(filename)\"\r\n".data(using: .utf8)!)
        part.append("Content-Type: \(uploadPart.mimeType.rawValue)\r\n\r\n".data(using: .utf8)!)
        part.append(uploadPart.data)
        part.append("\r\n".data(using: .utf8)!)
        return part
    }
    
    
}


// MARK: - DSL


public extension BRRequest {
    

    @discardableResult
    func query(_ key: String, _ value: CustomStringConvertible?, masked: Bool = false) -> Self {
        if let value = value {
            queryParams[key] = "\(value)"
            maskedQueryParams[key] = masked ? maskMark : "\(value)"
        }
        return self
    }
    
    
    @discardableResult
    func queries(_ params: [String: CustomStringConvertible?], masked: Bool = false) -> Self {
        for (key, value) in params {
            if let value = value {
                queryParams[key] = "\(value)"
                maskedQueryParams[key] = masked ? maskMark : "\(value)"
            }
        }
        return self
    }

    
    @discardableResult
    func header(_ key: String, _ value: String?, masked: Bool = false) -> Self {
        if let value = value {
            headers[key] = value
            maskedHeaders[key] = masked ? maskMark : value
        }
        return self
    }
    
    
    @discardableResult
    func headers(_ params: [String: String?], masked: Bool = false) -> Self {
        for (key, value) in params {
            if let value = value {
                headers[key] = value
                maskedHeaders[key] = masked ? maskMark : value
            }
        }
        return self
    }

    
    @discardableResult
    func body(_ key: String, _ value: Any?, masked: Bool = false) -> Self {
        if let value = value {
            bodyParams[key] = value
            maskedBodyParams[key] = masked ? maskMark : value
        }
        return self
    }
    
    
    @discardableResult
    func bodies(_ params: [String: Any?], masked: Bool = false) -> Self {
        for (key, value) in params {
            if let value = value {
                bodyParams[key] = value
                maskedBodyParams[key] = masked ? maskMark : value
            }
        }
        return self
    }
    
    
    @discardableResult
    func uploadPart(_ part: BRUploadPart) -> Self {
        uploadParts.append(part)
        return self
    }

    
    @discardableResult
    func uploadParts(_ parts: [BRUploadPart]) -> Self {
        uploadParts.append(contentsOf: parts)
        return self
    }
    
    
    @discardableResult
    func name(_ name: String) -> Self {
        self.name = name
        return self
    }
    
    
    @discardableResult
    func customTimeout(_ timeout: TimeInterval?) -> Self {
        self.customTimeout = timeout
        return self
    }
    
    
    @discardableResult
    func method(_ method: Method) -> Self {
        self.method = method
        return self
    }
    
    
    @discardableResult
    func bodyType(_ bodyType: BodyType) -> Self {
        self.bodyType = bodyType
        return self
    }
    
    
    @discardableResult
    func httpShouldHandleCookies(_ flag: Bool) -> Self {
        self.httpShouldHandleCookies = flag
        return self
    }
    
    
    /// 用來調整 API Resquest 的 Cache 讀取策略
    ///
    /// ## 參數說明
    ///
    /// - useProtocolCachePolicy
    ///
    ///     - 預設值，檢查 `Cache.db-wal`、`Cache.db`，成功命中時，遵循 HTTP Response Header (Cache-Control、Expires、ETag) 指示判斷是否發起網路請求
    ///
    /// - reloadRevalidatingCacheData
    ///
    ///     - 當快取命中時，依然向伺服器發送網路驗證更新快取
    ///
    /// - reloadIgnoringLocalCacheData
    ///
    ///     - 略過本地快取讀取，每次都重新發送請求
    ///
    /// - reloadIgnoringLocalAndRemoteCacheData & reloadIgnoringCacheData
    ///
    ///     - 略過本地、代理伺服器的快取讀取，每次都重新發送請求
    ///
    /// - returnCacheDataElseLoad
    ///
    ///     - 當 `Cache.db-wal`、`Cache.db` 成功命中時，無論是否過期都判定成功，僅在不存在資料時發起網路請求
    ///
    /// - returnCacheDataDontLoad
    ///
    ///     - 僅使用 `Cache.db-wal`、`Cache.db` 紀錄，當不存在資料時請求失敗
    ///
    /// ---
    /// ## Note
    ///
    /// - 此策略不影響寫入行為 200 回應將遵循 HTTP Response Header 決定是否寫入 Cache.db-wal
    ///     - e.g. `Cache-Control: no-store` 將不寫入 Cache
    /// - 需要完全不寫入 `Cache.db` 請改用 ``cacheEnabled(_:)`` 設為 `false`
    ///
    @discardableResult
    func cachePolicy(_ policy: URLRequest.CachePolicy) -> Self {
        self.cachePolicy = policy
        return self
    }


    /// 是否允許此 API 使用本地 HTTP Cache（`URLCache` / `Cache.db`）
    ///
    /// - true（預設）：依照 ``cachePolicy(_:)`` 與 Server 回應標頭決定是否讀寫快取
    /// - false：完全繞過 `URLCache`，即使 200 OK 也不會寫入 `Cache.db`
    @discardableResult
    func cacheEnabled(_ flag: Bool) -> Self {
        self.cacheEnabled = flag
        return self
    }


    @discardableResult
    func onCustomErrorMessage(_ closure: ((Int?, String?) -> String?)?) -> Self {
        self.onCustomErrorMessage = closure
        return self
    }
    
    
}


// MARK: - 快速建立


public extension BRRequest {
    
    
    static func get(_ url: URL) -> BRRequest {
        BRRequest(url, method: .get, bodyType: .none)
    }
    
    
    static func postJSON(_ url: URL) -> BRRequest {
        BRRequest(url, method: .post, bodyType: .json)
    }
    
    
    static func postForm(_ url: URL) -> BRRequest {
        BRRequest(url, method: .post, bodyType: .raw)
    }
    
    
    static func upload(_ url: URL) -> BRRequest {
        BRRequest(url, method: .post, bodyType: .multipart)
    }
    
    
    static func putJSON(_ url: URL) -> BRRequest {
        BRRequest(url, method: .put, bodyType: .json)
    }
    

    static func patchJSON(_ url: URL) -> BRRequest {
        BRRequest(url, method: .patch, bodyType: .json)
    }
    

    static func delete(_ url: URL) -> BRRequest {
        BRRequest(url, method: .delete, bodyType: .none)
    }
    
    
}
