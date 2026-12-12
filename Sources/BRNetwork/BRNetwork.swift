//
//  BRNetwork.swift
//
//
//  Created by BR on 2024/11/29.
//

import Foundation


public struct BRRequestOptions {
    let retryMax: UInt
    let useStatusCode: Bool
    let includesBodyInDescription: Bool
    let onCustomAPIResponseError: BRNetwork.CustomAPIResponseError?
    let onFailure: BRNetwork.FailureHandler?
    let onRetry: BRNetwork.RetryHandler?
    
    public init(retryMax: UInt = 3, useStatusCode: Bool = true, includesBodyInDescription: Bool = false, onCustomAPIResponseError: BRNetwork.CustomAPIResponseError? = nil, onFailure: BRNetwork.FailureHandler? = nil, onRetry: BRNetwork.RetryHandler? = nil) {
        self.retryMax = retryMax
        self.useStatusCode = useStatusCode
        self.includesBodyInDescription = includesBodyInDescription
        self.onCustomAPIResponseError = onCustomAPIResponseError
        self.onFailure = onFailure
        self.onRetry = onRetry
    }
}


private struct BRResponseContext {
    let data: Data
    let urlResponse: URLResponse
    let startTime: Date
    let retry: Int
}


/// 提供 iOS 網路功能封裝
///
/// # 元件
///
/// ## BRNetwork
///
/// - 負責網路請求等功能操作
///
/// ## BRNetworkError
///
/// - 封裝網路請求過程的 Error
/// - 依據錯誤端區分成 client、server、network 等錯誤
///
/// ## BRRequest
///
/// - 封裝網路請求資訊
/// - 提供 DSL 語法建立
/// - 提供 Log 打印
/// - Release 模式下隱藏 url、header 資訊
///
/// ## BRResponse
///
/// - 封裝 Request、Response 等，網路請求的完整資訊
/// - 提供 Log 打印
public class BRNetwork {
    
    public typealias operationHandler = () async throws -> (Data, URLResponse)
    public typealias CustomAPIResponseError = (BRResponse) -> (errorCode: Int?, message: String?)
    public typealias FailureHandler = ((Error, BRResponse) throws -> Void)
    public typealias RetryHandler = @MainActor (_ response: BRResponse, _ timeout: TimeInterval, _ error: Error) async -> Bool
    
    private let session: URLSession
    private let noCacheSession: URLSession


    public init(session: URLSession = .shared) {
        self.session = session

        let noCacheConfig = session.configuration
        noCacheConfig.urlCache = nil
        noCacheConfig.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.noCacheSession = URLSession(configuration: noCacheConfig, delegate: session.delegate, delegateQueue: session.delegateQueue)
    }
    
    
    /// 發送網路請求，提供給用戶端實作 `fetchAPI` funcs
    ///
    /// - 特性
    ///     - 可自訂自動重試次數
    ///     - 錯誤處理封裝
    ///     - 錯誤訊息補強
    /// - 參數
    ///     - request:
    ///         - 封裝好的 `BRRequest` 物件，提供在 Log 中印出完整 request 資訊
    ///     - options:
    ///         - retryMax:
    ///             - 制定最多嘗試次數，預設為 3 次。注意：當提供 onRetry 時改由 onRetry 回傳是否繼續嘗試
    ///         - useStatusCode:
    ///             - 當設定為 true，Response 將以 statusCode 判定是否成功，否則將參考 onCustomAPIResponseError 的 errorCode 是否等於 0，預設為 true
    ///         - onCustomAPIResponseError:
    ///             - 發生 errorStatusCode 時，用來解析 ErrorResponse 訊息 (可選)
    ///         - onFailure:
    ///             - 拋出錯誤前的 closure，可以觀看錯誤內容，以及更改錯誤 (可選)
    ///         - onRetry:
    ///             - 自訂是否繼續嘗試
    /// - 回傳
    ///     - `BRResponse` 此次網路請求的完整資訊，可以在 Log 中印出完整 request 與 response 資訊
    ///
    /// # 範例
    ///
    /// ``` swift
    /// import BRFoundation
    /// import BRNetwork
    /// import Foundation
    ///
    ///
    /// final class ReqResService {
    ///
    ///     static let shared = ReqResService()
    ///     private let network = BRNetwork()
    ///
    ///     var host = URL(string: "https://reqres.in/api")!
    ///
    ///
    ///     private init() {}
    ///
    ///
    ///     func request(form request: BRRequest) -> BRRequest {
    ///         request
    ///             .header("x-api-key", "reqres-free-v1")
    ///     }
    ///
    ///
    ///     func fetchAPI<T: Decodable>(_ request: BRRequest, as type: T.Type) async throws -> (BRResponse, T) {
    ///         let response = try await network.sendRequest(request, options: BRRequestOptions(
    ///             onCustomAPIResponseError: { response in
    ///                 let decoded = try? APIResponse.fromJSONData(response.data)
    ///                 return (decoded?.errorCode, decoded?.errorMessage)
    ///             },
    ///             onFailure: { error, response in
    ///                 #BRLog(.network, .error, "[Network] response error: \(error)")
    ///                 #BRLog(.network, .error, "[Network] response: \n\(response)")
    ///             }
    ///         ))
    ///         let data = try JSONDecoder().decode(T.self, from: response.data)
    ///         return (response, data)
    ///     }
    ///
    ///
    /// }
    /// ```
    @available(iOS 13.0.0, *)
    public func sendRequest(_ request: BRRequest, options: BRRequestOptions = .init()) async throws -> BRResponse {
        let response = try await performRequest(request, options: options) {
            let activeSession = request.cacheEnabled ? self.session : self.noCacheSession

            if #available(iOS 15.0, *) {
                return try await activeSession.data(for: request.urlRequest())
            } else {
                return try await activeSession.br.data(for: request.urlRequest())
            }
        }
        return response
    }
    
    
    // MARK: - Help
    
    
    @available(iOS 13.0.0, *)
    private func performRequest(_ request: BRRequest, options: BRRequestOptions, operation: @escaping operationHandler) async throws -> BRResponse {
        request.dynamicTimeout = await BRNetworkStatus.dynamicTimeout(for: request.name)
        let myResponse = BRResponse(request: request)
        var retry = 0
        while true {
            let startTime = Date()
            do {
                let (data, response) = try await executeRequest(operation)
                let context = BRResponseContext(data: data, urlResponse: response, startTime: startTime, retry: retry)
                try validateResponse(myResponse, options: options, context: context)
                return myResponse
            } catch {
                let duration = Date().timeIntervalSince(startTime)
                myResponse.duration = duration
                myResponse.retry = retry
                
                if case BRNetworkError.server(response: _, errorCode: _, message: _) = error {
                    try options.onFailure?(error, myResponse)
                    throw error
                }
                
                let nextTimeout = BRNetworkStatus.retryTimeout(base: await request.timeout)
                
                if await options.onRetry?(myResponse, nextTimeout, error) ?? (retry < options.retryMax) {
                    myResponse.request.retryTimeout = nextTimeout
                    retry += 1
                } else {
                    try options.onFailure?(error, myResponse)
                    throw error
                }
            }
        }
    }
    
    
    @available(iOS 13.0.0, *)
    private func executeRequest(_ operation: @escaping operationHandler) async throws -> (Data, URLResponse) {
        do {
            return try await operation()
        } catch let urlError as URLError {
            throw BRNetworkError.network(urlError)
        } catch {
            throw BRNetworkError.unknown(error)
        }
    }
    
    
    private func validateResponse(_ myResponse: BRResponse, options: BRRequestOptions, context: BRResponseContext) throws {
        let duration = Date().timeIntervalSince(context.startTime)
        guard let httpURLResponse = context.urlResponse as? HTTPURLResponse else {
            throw BRNetworkError.unexpectedResponse
        }
        myResponse.response = context.urlResponse
        myResponse.data = context.data
        myResponse.duration = duration
        myResponse.retry = context.retry
        myResponse.includesBodyInDescription = options.includesBodyInDescription
        myResponse.statusCode = httpURLResponse.statusCode
        myResponse.responseHeaders = httpURLResponse.allHeaderFields.br.toStringDictionary()

        BRNetworkStatus.record(duration: duration, name: myResponse.request.name)
        
        if options.useStatusCode {
            if myResponse.isErrorStatusCode {
                let decoded = options.onCustomAPIResponseError?(myResponse)
                let message = myResponse.request.onCustomErrorMessage?(decoded?.errorCode, decoded?.message) ?? decoded?.message
                throw BRNetworkError.server(response: myResponse, errorCode: decoded?.errorCode, message: message)
            }
        } else {
            let decoded = options.onCustomAPIResponseError?(myResponse)
            let message = myResponse.request.onCustomErrorMessage?(decoded?.errorCode, decoded?.message) ?? decoded?.message
            if myResponse.isErrorStatusCode || (decoded?.errorCode != nil && decoded?.errorCode != 0) {
                throw BRNetworkError.server(response: myResponse, errorCode: decoded?.errorCode, message: message)
            }
        }
    }
    
    
}
    
