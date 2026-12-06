// @Author subuhui
// @Date 2026/12/6 15:45
// @Description 基于 NateScarlet/holiday-cn 公开 JSON 的远端节假日客户端，支持多镜像容错

import Foundation

/// 从开源 holiday-cn 仓库拉取指定年份的法定节假日与调休安排
final class RemoteHolidayClient: HolidayRemoteFetching {
    private let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    /// 依次尝试 CDN 与 GitHub Raw 镜像拉取年度数据，避免单一节点波动导致更新失败
    static func mirrorURLs(for year: Int) -> [URL] {
        [
            "https://cdn.jsdelivr.net/gh/NateScarlet/holiday-cn@master/\(year).json",
            "https://fastly.jsdelivr.net/gh/NateScarlet/holiday-cn@master/\(year).json",
            "https://raw.githubusercontent.com/NateScarlet/holiday-cn/master/\(year).json"
        ].compactMap(URL.init(string:))
    }

    func fetchYear(_ year: Int) async throws -> HolidayDataset {
        var sawNotFound = false
        var lastError: Error?

        for url in Self.mirrorURLs(for: year) {
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
            request.setValue("application/json", forHTTPHeaderField: "Accept")

            do {
                let (data, response) = try await session.data(for: request)
                guard let http = response as? HTTPURLResponse else {
                    lastError = RemoteHolidayError.invalidResponse
                    continue
                }

                switch http.statusCode {
                case 200:
                    let dataset = try HolidayProvider.decodeRemoteDataset(
                        from: data,
                        fallbackSource: url.absoluteString
                    )
                    guard dataset.year == year else {
                        throw RemoteHolidayError.invalidResponse
                    }
                    try HolidayProvider.validate(dataset)
                    return dataset
                case 404:
                    sawNotFound = true
                default:
                    lastError = RemoteHolidayError.networkFailed("HTTP \(http.statusCode)")
                }
            } catch is DecodingError, is HolidayImportError {
                lastError = RemoteHolidayError.invalidResponse
            } catch {
                lastError = RemoteHolidayError.networkFailed(error.localizedDescription)
            }
        }

        if sawNotFound, (lastError as? RemoteHolidayError) != .invalidResponse {
            throw RemoteHolidayError.yearNotPublished(year)
        }
        if let lastError {
            throw lastError
        }
        throw RemoteHolidayError.networkFailed("无可用镜像地址")
    }
}
