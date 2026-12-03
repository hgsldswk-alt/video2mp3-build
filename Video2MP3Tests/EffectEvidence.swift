import UIKit
import XCTest
import UniformTypeIdentifiers

struct EffectRow: Encodable {
    let sample: String
    let originalBytes: Int64?
    let outputBytes: Int64?
    let target: String
    let passed: Bool
    let metric: String?
    let errorValue: Double?
    let detail: String?

    func encode(to encoder: Encoder) throws {
        var row = encoder.container(keyedBy: Keys.self)
        try row.encode(sample, forKey: .sample)
        try row.encode(originalBytes, forKey: .originalBytes)
        try row.encode(outputBytes, forKey: .outputBytes)
        try row.encode(target, forKey: .target)
        try row.encode(passed, forKey: .passed)
        try row.encode(metric, forKey: .metric)
        try row.encode(errorValue, forKey: .errorValue)
        try row.encode(detail, forKey: .detail)
    }

    private enum Keys: String, CodingKey {
        case sample, originalBytes, outputBytes, target, passed, metric, errorValue, detail
    }
}

struct EffectResult {
    let before: CGImage
    let after: CGImage
    let passed: Bool
    let metric: String
    let error: Double
    var detail: String? = nil
}

struct EffectEvidence {
    private var rows: [EffectRow] = []

    mutating func sample(_ name: String, target: String, test: XCTestCase,
                         process: (URL, inout Int64?, inout Int64?) async throws -> EffectResult) async {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        var input: Int64?
        var output: Int64?
        var result: EffectResult?
        var failure: String?
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            result = try await process(folder, &input, &output)
        } catch {
            failure = String(describing: error)
        }

        let passed = result?.passed == true && (input ?? 0) > 0 && (output ?? 0) > 0
            && result?.error.isFinite == true
        let row = EffectRow(sample: name, originalBytes: input, outputBytes: output, target: target,
                            passed: passed, metric: result?.metric,
                            errorValue: result.flatMap { $0.error.isFinite ? $0.error : nil },
                            detail: failure ?? result?.detail)
        rows.append(row)
        let picture = Self.panel(row, result)
        if let png = picture.pngData() {
            Self.attach(png, type: .png, name: "effect-\(name)", test: test)
        } else {
            XCTFail("Unable to encode comparison for \(name)")
        }
        XCTAssertTrue(passed, "\(name): \(Self.bytes(input)) → \(Self.bytes(output)); \(target); \(row.detail ?? "")")
    }

    func finish(_ test: XCTestCase) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        Self.attach(try encoder.encode(rows), type: .json, name: "effect-summary", test: test)
    }

    static func size(_ url: URL) throws -> Int64 {
        Int64(try XCTUnwrap(url.resourceValues(forKeys: [.fileSizeKey]).fileSize))
    }

    private static func attach(_ data: Data, type: UTType, name: String, test: XCTestCase) {
        let attachment = XCTAttachment(data: data, uniformTypeIdentifier: type.identifier)
        attachment.name = name
        attachment.lifetime = .keepAlways
        test.add(attachment)
    }

    private static func bytes(_ size: Int64?) -> String {
        size.map { "\($0) B" } ?? "unavailable"
    }

    private static func panel(_ row: EffectRow, _ result: EffectResult?) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let tileWidth = CGFloat(max(result?.before.width ?? 360, result?.after.width ?? 360))
        let tileHeight = CGFloat(max(result?.before.height ?? 180, result?.after.height ?? 180))
        let width = max(2 * tileWidth + 36, 760)
        let size = CGSize(width: width, height: tileHeight + 148)
        return UIGraphicsImageRenderer(size: size, format: format).image { renderer in
            let context = renderer.cgContext
            context.setFillColor(UIColor(white: 0.10, alpha: 1).cgColor)
            context.fill(CGRect(origin: .zero, size: size))
            context.interpolationQuality = .none
            let status = row.passed ? "PASS" : "FAIL"
            let measure = row.errorValue.map { String(format: "%.3f", $0) } ?? "unavailable"
            let lines = [
                "\(row.sample)  •  \(status)  •  \(bytes(row.originalBytes)) → \(bytes(row.outputBytes))",
                "Target: \(row.target)",
                "\(row.metric ?? "Comparison"): \(measure)  \(row.detail ?? "")"
            ]
            for (index, line) in lines.enumerated() {
                (line as NSString).draw(in: CGRect(x: 12, y: CGFloat(9 + index * 26),
                                                    width: width - 24, height: 28),
                                        withAttributes: [.font: UIFont.monospacedSystemFont(ofSize: 13, weight: .medium),
                                                         .foregroundColor: UIColor.white])
            }
            let xPositions = [CGFloat(12), tileWidth + 24]
            for (index, x) in xPositions.enumerated() {
                let label = index == 0 ? "SOURCE" : "OUTPUT"
                (label as NSString).draw(at: CGPoint(x: x, y: 97),
                                         withAttributes: [.font: UIFont.boldSystemFont(ofSize: 13),
                                                          .foregroundColor: UIColor.white])
                guard let result else { continue }
                let image = index == 0 ? result.before : result.after
                let rect = CGRect(x: x, y: 119, width: CGFloat(image.width), height: CGFloat(image.height))
                for y in stride(from: 0, to: image.height, by: 12) {
                    for column in stride(from: 0, to: image.width, by: 12) {
                        let gray = (column / 12 + y / 12).isMultiple(of: 2) ? 0.52 : 0.72
                        context.setFillColor(UIColor(white: gray, alpha: 1).cgColor)
                        context.fill(CGRect(x: x + CGFloat(column), y: rect.minY + CGFloat(y),
                                            width: CGFloat(min(12, image.width - column)),
                                            height: CGFloat(min(12, image.height - y))))
                    }
                }
                UIImage(cgImage: image).draw(in: rect)
            }
        }
    }
}
