import LanguageKit
import Testing

/// Exercises custom registries through the public API only (no `@testable`):
/// the README example, and how `merging(_:)` and `restricted(to:)` interact.
@Suite struct CustomRegistryTests {
    /// Keep in step with "Registries, custom metadata, and allowlists" in README.md.
    @Test func readmeExample() throws {
        let standard = LanguageRegistry.standard

        let custom = try standard.merging([
            LanguageMetadata(id: .python, displayName: "Python",
                             fileExtensions: ["py", "pyw", "pyi"],
                             interpreters: ["python", "python3", "pypy"],
                             lspIdentifier: "python", treeSitterGrammarIdentifier: "python")
        ])
        let supported = custom.restricted(to: [.swift, .python])

        #expect(supported.language(forShebangLine: "#!/usr/bin/env pypy3.10")?.id == .python)
        #expect(supported.language(forExtension: ".PYI")?.id == .python)
        #expect(supported.language(forExtension: "rb")?.id == nil)

        #expect(custom.language(forExtension: "rb")?.id == .ruby)
        #expect(standard.language(forInterpreter: "pypy")?.id == nil)

        let mine = try LanguageRegistry(languages: [
            LanguageMetadata(id: LanguageID("nim"), displayName: "Nim", fileExtensions: ["nim"])
        ])
        #expect(mine.language(forExtension: ".NIM")?.displayName == "Nim")
    }

    /// `h` belongs to C, so another language can claim it only once C is gone.
    @Test func restrictingFirstFreesAnExtensionForMerging() throws {
        let objc = LanguageMetadata(id: LanguageID("objc"), displayName: "Objective-C", fileExtensions: ["m", "h"])
        let base = LanguageRegistry.standard.restricted(to: [.c, .swift])

        #expect(throws: LanguageRegistryError.duplicateFileExtension(
            fileExtension: "h", existing: .c, conflicting: objc.id
        )) {
            _ = try base.merging([objc])
        }

        let merged = try base.restricted(to: [.swift]).merging([objc])
        #expect(merged.language(forExtension: ".H")?.id == objc.id)
        #expect(merged.language(forExtension: "c") == nil)

        // Neither the failed merge nor the derivation touched the original.
        #expect(base.languages.map(\.id) == [.swift, .c])
        #expect(base.language(forExtension: ".H")?.id == .c)
    }

    /// Removing the language that won a shared interpreter restores the other owner.
    @Test func restrictingReindexesASharedInterpreter() throws {
        let runtime = LanguageMetadata(id: LanguageID("custom-js"), displayName: "Custom JS", interpreters: ["node"])
        let merged = try LanguageRegistry.standard.merging([runtime])
        let restricted = merged.restricted(to: [.javascript])

        #expect(merged.language(forInterpreter: "NODE")?.id == runtime.id)
        #expect(restricted.language(forInterpreter: "NODE")?.id == .javascript)
        #expect(restricted.language(forShebangLine: "#!/usr/bin/env node20")?.id == .javascript)
        #expect(merged.language(forInterpreter: "node")?.id == runtime.id)
    }
}
