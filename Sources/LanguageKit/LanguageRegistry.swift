import Foundation

/// A validation failure raised while constructing a ``LanguageRegistry``.
///
/// Each case carries the conflicting value and the language id(s) involved so a
/// consumer can produce an actionable diagnostic. In the two-language cases,
/// `existing` is the entry earlier in the validated list and `conflicting` is the
/// later one; for ``LanguageRegistry/merging(_:)`` that is the merged order, so
/// `conflicting` is not necessarily the override.
public enum LanguageRegistryError: Error, Equatable, Sendable {
    /// Two entries share the same ``LanguageID``.
    ///
    /// Only ``LanguageRegistry/init(languages:)`` reports this;
    /// ``LanguageRegistry/merging(_:)`` treats a repeated id as a replacement.
    case duplicateLanguageID(LanguageID)

    /// A single file extension is claimed by two different languages.
    ///
    /// To hand the extension to `conflicting`, drop it from `existing` with an
    /// override, or leave `existing` out with ``LanguageRegistry/restricted(to:)``
    /// before merging.
    case duplicateFileExtension(fileExtension: String, existing: LanguageID, conflicting: LanguageID)

    /// A single whole-filename is claimed by two different languages.
    ///
    /// ``LanguageMetadata/filenames`` is unordered, so when two languages share
    /// several filenames, which one is reported is unspecified.
    case duplicateFilename(filename: String, existing: LanguageID, conflicting: LanguageID)

    /// One language's ``LanguageMetadata/fileExtensions`` array lists the same
    /// extension more than once.
    case duplicateFileExtensionWithinLanguage(fileExtension: String, language: LanguageID)
}

/// An immutable, validated set of ``LanguageMetadata`` with precomputed,
/// case-insensitive lookups — the same surface ``LanguageCatalog`` exposes, but
/// as a value a consumer can build, extend, and restrict.
///
/// Construct one from a curated list (``init(languages:)``), or start from the
/// standard catalog (``standard``) and adapt it:
///
/// - ``merging(_:)`` layers custom or overriding metadata on top (this is how a
///   consumer feeds richer interpreter aliases without forking the catalog).
/// - ``restricted(to:)`` narrows the registry to an allowlist of languages
///   (this is how a consumer exposes only the languages it actually parses).
///
/// All lookups lowercase their query; ``language(forExtension:)`` also tolerates
/// a leading dot. Supply metadata in the lowercase, dotless form
/// ``LanguageMetadata`` documents. The registry is fully `Sendable` and thread-safe
/// (immutable).
///
/// Extension, filename, and shebang lookups are independent, and the registry does
/// not rank them against each other. A caller holding several signals for one file
/// chooses the order in which to try them.
///
/// Deriving a registry never affects ``standard`` or the static
/// ``LanguageCatalog`` lookups, so pass the derived value to the code that should
/// use it.
public struct LanguageRegistry: Sendable {
    /// Every language in this registry, in the order supplied at construction.
    public let languages: [LanguageMetadata]

    private let byID: [LanguageID: LanguageMetadata]
    private let byExtension: [String: LanguageMetadata]
    private let byFilename: [String: LanguageMetadata]
    private let byInterpreter: [String: LanguageMetadata]

    // MARK: - Construction

    /// Creates a registry from `languages`, validating that it is internally
    /// consistent.
    ///
    /// Validation, in declaration order, throws the first violation it finds:
    ///
    /// - no two entries share a ``LanguageID``
    ///   (``LanguageRegistryError/duplicateLanguageID(_:)``);
    /// - no entry lists the same extension twice
    ///   (``LanguageRegistryError/duplicateFileExtensionWithinLanguage(fileExtension:language:)``);
    /// - no extension is claimed by two languages
    ///   (``LanguageRegistryError/duplicateFileExtension(fileExtension:existing:conflicting:)``);
    /// - no whole-filename is claimed by two languages
    ///   (``LanguageRegistryError/duplicateFilename(filename:existing:conflicting:)``).
    ///
    /// Extensions and filenames are compared case-insensitively, and errors report
    /// them lowercased. ``languages`` keeps the spelling supplied.
    ///
    /// Interpreters are intentionally **not** required to be unique across
    /// languages: an override may deliberately reassign one, and later entries
    /// win in the interpreter index.
    ///
    /// An empty list is valid and produces a registry whose lookups all return
    /// `nil`.
    ///
    /// - Parameter languages: The metadata to register, with extensions,
    ///   filenames, and interpreters already lowercase and extensions dotless.
    /// - Throws: ``LanguageRegistryError`` on the first inconsistency.
    public init(languages: [LanguageMetadata]) throws {
        var byID: [LanguageID: LanguageMetadata] = [:]
        var byExtension: [String: LanguageMetadata] = [:]
        var byFilename: [String: LanguageMetadata] = [:]
        var byInterpreter: [String: LanguageMetadata] = [:]

        for language in languages {
            guard byID[language.id] == nil else {
                throw LanguageRegistryError.duplicateLanguageID(language.id)
            }
            byID[language.id] = language

            var seenLocal: Set<String> = []
            for ext in language.fileExtensions.map({ $0.lowercased() }) {
                guard seenLocal.insert(ext).inserted else {
                    throw LanguageRegistryError.duplicateFileExtensionWithinLanguage(
                        fileExtension: ext, language: language.id
                    )
                }
                if let existing = byExtension[ext] {
                    throw LanguageRegistryError.duplicateFileExtension(
                        fileExtension: ext, existing: existing.id, conflicting: language.id
                    )
                }
                byExtension[ext] = language
            }

            // A set, so spellings of one language's filename that differ only by
            // case collapse instead of conflicting with themselves.
            for name in Set(language.filenames.map({ $0.lowercased() })) {
                if let existing = byFilename[name] {
                    throw LanguageRegistryError.duplicateFilename(
                        filename: name, existing: existing.id, conflicting: language.id
                    )
                }
                byFilename[name] = language
            }

            for interpreter in language.interpreters {
                byInterpreter[interpreter.lowercased()] = language
            }
        }

        self.languages = languages
        self.byID = byID
        self.byExtension = byExtension
        self.byFilename = byFilename
        self.byInterpreter = byInterpreter
    }

    /// The registry of every language ``LanguageCatalog`` knows about.
    ///
    /// Built once from ``LanguageCatalog/all``. That data is a curated constant
    /// and is covered by tests asserting it forms a valid registry, so the
    /// force-try here cannot trap in practice.
    public static let standard: LanguageRegistry = {
        do {
            return try LanguageRegistry(languages: LanguageCatalog.all)
        } catch {
            preconditionFailure("LanguageCatalog.all is not a valid LanguageRegistry: \(error)")
        }
    }()

    // MARK: - Lookups

    /// The metadata for a language id, or `nil` if the id is not registered.
    ///
    /// - Parameter id: The language identity to look up.
    public func metadata(for id: LanguageID) -> LanguageMetadata? {
        byID[id]
    }

    /// The language owning `fileExtension`, or `nil`.
    ///
    /// Matching is case-insensitive and tolerant of a leading dot, so
    /// `"SWIFT"`, `".swift"`, and `"swift"` resolve identically.
    ///
    /// - Parameter fileExtension: An extension, with or without leading dot.
    public func language(forExtension fileExtension: String) -> LanguageMetadata? {
        var normalized = fileExtension.lowercased()
        if normalized.hasPrefix(".") {
            normalized.removeFirst()
        }
        return byExtension[normalized]
    }

    /// The language indicated by a whole file name (e.g. `"Dockerfile"`,
    /// `"package.json"`, `"Makefile"`), or `nil`.
    ///
    /// Matching is case-insensitive against the exact file name; it does not
    /// fall back to extension detection. Unlike ``language(forExtension:)``, a
    /// leading dot is significant: `".gitignore"` is a whole file name.
    ///
    /// - Parameter filename: The file's name (not a full path).
    public func language(forFilename filename: String) -> LanguageMetadata? {
        byFilename[filename.lowercased()]
    }

    /// The language indicated by a shebang interpreter base name (e.g.
    /// `"python3"`, `"bash"`), or `nil`.
    ///
    /// Pass the interpreter's base name, not the whole shebang line; use
    /// ``language(forShebangLine:)`` to parse a raw `#!` line. Matching is
    /// case-insensitive.
    ///
    /// - Parameter interpreter: The interpreter executable's base name.
    public func language(forInterpreter interpreter: String) -> LanguageMetadata? {
        byInterpreter[interpreter.lowercased()]
    }

    /// The language indicated by a raw shebang line (e.g.
    /// `"#!/usr/bin/env python3"`), or `nil`.
    ///
    /// Parses the interpreter with ``Shebang/interpreter(fromLine:)`` and looks
    /// it up. If the exact interpreter has no match, it retries once against the
    /// version-stripped base name (`python3.12` → `python`, `php8` → `php`), so
    /// versioned interpreters still resolve. An exact match always wins over the
    /// fallback.
    ///
    /// The fallback removes the whole version, so `python3.12` retries `python`
    /// and not `python3`. When registering a custom interpreter, include its
    /// unversioned name if versioned spellings should resolve.
    ///
    /// - Parameter line: A shebang line (a file's first line).
    public func language(forShebangLine line: String) -> LanguageMetadata? {
        guard let interpreter = Shebang.interpreter(fromLine: line) else { return nil }
        if let match = language(forInterpreter: interpreter) {
            return match
        }
        if let base = Shebang.strippingVersionSuffix(interpreter) {
            return language(forInterpreter: base)
        }
        return nil
    }

    // MARK: - Derivation

    /// A new registry that layers `overrides` on top of this one.
    ///
    /// An override whose ``LanguageMetadata/id`` already exists **replaces** that
    /// language's metadata in place (preserving position); an override with a
    /// new id is **appended**. If `overrides` itself repeats an id, the last one
    /// wins. This is how a consumer supplies richer metadata (e.g. additional
    /// interpreter aliases) without forking ``LanguageCatalog``.
    ///
    /// Replacement covers the whole entry; fields are not combined. Restate every
    /// extension, filename, interpreter, and identifier the language should keep,
    /// since anything omitted takes its ``LanguageMetadata`` initializer default.
    ///
    /// The result is re-validated, so an override that would make two languages
    /// share an extension or filename throws. This registry is unchanged either
    /// way.
    ///
    /// Interpreters may be shared, and the language later in the *merged* order
    /// wins. Because a replacement keeps its original position, it does not
    /// automatically win an interpreter that a later language also lists. To
    /// reassign one unambiguously, also override the previous owner without it.
    ///
    /// - Parameter overrides: Replacement or additional metadata.
    /// - Returns: A new validated registry.
    /// - Throws: ``LanguageRegistryError`` if the merged set is inconsistent.
    public func merging(_ overrides: [LanguageMetadata]) throws -> LanguageRegistry {
        var result = languages
        for override in overrides {
            if let index = result.firstIndex(where: { $0.id == override.id }) {
                result[index] = override
            } else {
                result.append(override)
            }
        }
        return try LanguageRegistry(languages: result)
    }

    /// A new registry containing only the languages whose id is in `ids`.
    ///
    /// This cannot fail: a subset of a valid registry is always valid (removing
    /// languages cannot introduce a duplicate id, extension, or filename). This
    /// is how a consumer exposes only the languages it actually supports.
    ///
    /// Every lookup is rebuilt from the kept languages: a removed language's
    /// extensions and filenames become unclaimed, and an interpreter it shared
    /// resolves to a remaining language that lists it. This registry is unchanged.
    ///
    /// - Parameter ids: The languages to keep. Ids not present in this registry
    ///   are ignored; if none match, the result is empty.
    /// - Returns: A new registry restricted to `ids`, preserving order.
    public func restricted(to ids: Set<LanguageID>) -> LanguageRegistry {
        let subset = languages.filter { ids.contains($0.id) }
        // A subset of a valid registry is always valid; the throwing path here
        // is unreachable.
        do {
            return try LanguageRegistry(languages: subset)
        } catch {
            preconditionFailure("Restricting a valid registry produced an invalid one: \(error)")
        }
    }
}
