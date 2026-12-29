import Foundation
import GlintCore
import Testing

@Suite struct ModuleTests {
    @Test func rawValuesAreStable() {
        #expect(Module.allCases.map(\.rawValue) == ["checkup", "cleanup", "applications", "clutter", "spaceMap", "performance"])
    }

    @Test func storedValuesIncludeTheRetiredNames() {
        #expect(Module(stored: "checkup") == .checkup)
        #expect(Module(stored: "smartCare") == .checkup)
        #expect(Module(stored: "spaceLens") == .spaceMap)
        #expect(Module(stored: "cleanup") == .cleanup)
        #expect(Module(stored: "nonsense") == nil)
    }

    @Test func decodingAcceptsRetiredNamesAndEncodesCurrentOnes() throws {
        let decoded = try JSONDecoder().decode([Module].self, from: Data(#"["smartCare","spaceLens","cleanup"]"#.utf8))
        #expect(decoded == [.checkup, .spaceMap, .cleanup])
        let encoded = try JSONEncoder().encode(decoded)
        #expect(String(decoding: encoded, as: UTF8.self) == #"["checkup","spaceMap","cleanup"]"#)
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(Module.self, from: Data(#""nonsense""#.utf8))
        }
    }
}
