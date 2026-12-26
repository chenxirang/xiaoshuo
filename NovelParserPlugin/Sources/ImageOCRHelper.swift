import Foundation
import Vision
import UIKit

/// 图片防盗正文离线 OCR 识别器（基于系统原生 Vision 框架，零第三方依赖）
public enum ImageOCRHelper {

    /// 提取单张图片中的中文/英文文字
    public static func recognizeText(fromImageURL urlString: String, userAgent: String, referer: String, cookies: [HTTPCookie]) async -> String {
        guard let url = URL(string: urlString) else { return "" }
        var req = URLRequest(url: url, timeoutInterval: 20)
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        if !referer.isEmpty {
            req.setValue(referer, forHTTPHeaderField: "Referer")
        }
        if let host = url.host?.lowercased(), !cookies.isEmpty {
            let matched = cookies.filter { cookie in
                let dom = cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
                return host == dom || host.hasSuffix("." + dom)
            }
            if !matched.isEmpty, let header = HTTPCookie.requestHeaderFields(with: matched)["Cookie"] {
                req.setValue(header, forHTTPHeaderField: "Cookie")
            }
        }

        guard let (data, response) = try? await URLSession.shared.data(for: req),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let image = UIImage(data: data),
              let cgImage = image.cgImage else {
            return ""
        }

        return await recognizeText(from: cgImage)
    }

    private static func recognizeText(from cgImage: CGImage) async -> String {
        await withCheckedContinuation { continuation in
            let request = VNRecognizeTextRequest { req, _ in
                guard let observations = req.results as? [VNRecognizedTextObservation] else {
                    continuation.resume(returning: "")
                    return
                }
                let lines = observations.compactMap { $0.topCandidates(1).first?.string }
                continuation.resume(returning: lines.joined(separator: "\n"))
            }
            request.recognitionLevel = .accurate
            request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
            request.usesLanguageCorrection = true

            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    try handler.perform([request])
                } catch {
                    continuation.resume(returning: "")
                }
            }
        }
    }

    /// 替换正文中的图片占位符（__GNOIX_IMG__URL__）为 OCR 识别出的文字
    public static func resolveImagePlaceholders(
        in rawText: String,
        enableOCR: Bool,
        userAgent: String,
        referer: String,
        cookies: [HTTPCookie]
    ) async -> String {
        let marker = "__GNOIX_IMG__"
        guard rawText.contains(marker) else { return rawText }
        if !enableOCR {
            // 关闭 OCR 时移除占位符，保留纯文本
            return rawText
                .components(separatedBy: "\n")
                .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix(marker) }
                .joined(separator: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let lines = rawText.components(separatedBy: "\n")
        var output: [String] = []
        output.reserveCapacity(lines.count)
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix(marker) {
                let imgURL = String(trimmed.dropFirst(marker.count)).trimmingCharacters(in: .whitespaces)
                if !imgURL.isEmpty {
                    let ocrText = await recognizeText(
                        fromImageURL: imgURL,
                        userAgent: userAgent,
                        referer: referer,
                        cookies: cookies
                    )
                    if !ocrText.isEmpty {
                        output.append(ocrText)
                    }
                }
            } else {
                output.append(line)
            }
        }
        return output.joined(separator: "\n")
            .replacingOccurrences(of: "\n{3,}", with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
