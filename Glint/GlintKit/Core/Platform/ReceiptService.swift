// GlintCore platform · ReceiptService: the payload listing of a package receipt through `lsbom -s -f` (files only,
// simple paths). Read-only; the receipt itself is forgotten through ToolRunning.pkgutilForget.
import Foundation

public enum ReceiptService {
    public static let lsbom = "/usr/bin/lsbom"

    /// Relative payload file paths of a BOM, at most PkgReceipt.maxLeafPaths; empty when the tool fails.
    public static func bomLister(_ bomPath: String) async -> [String] {
        let output = await ProcessRunner.run(lsbom, ["-s", "-f", bomPath], timeout: .seconds(20))
        guard output.status == 0, !output.timedOut else { return [] }
        var lines: [String] = []
        for line in String(decoding: output.stdout, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: true) {
            lines.append(String(line))
            if lines.count >= PkgReceipt.maxLeafPaths { break }
        }
        return lines
    }
}
