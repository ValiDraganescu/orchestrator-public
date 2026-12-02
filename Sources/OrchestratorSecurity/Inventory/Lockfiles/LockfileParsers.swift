import Foundation

/// One entry point over every lockfile parser: the scanner (and tests)
/// pick the parser by `LockfileKind`. Docker files have their own entry
/// points (`DockerfileParser`, `ComposeFileParser`) because they yield
/// image references, not packages.
public enum LockfileParsers {
    /// Parses `text` as `kind`, with the manifest text beside it (for
    /// `direct`) when the scanner found one.
    public static func parse(kind: LockfileKind, text: String, manifest: String?, context: ParseContext) throws -> [InventoryItem] {
        switch kind {
        case .pnpm: return try PnpmLockParser.parse(text, manifest: manifest, context: context)
        case .npm: return try NpmLockParser.parse(text, manifest: manifest, context: context)
        case .yarn: return try YarnLockParser.parse(text, manifest: manifest, context: context)
        case .bun: return try BunLockParser.parse(text, manifest: manifest, context: context)
        case .swiftPackage: return try PackageResolvedParser.parse(text, manifest: manifest, context: context)
        case .goMod: return try GoModParser.parse(text, manifest: manifest, context: context)
        case .cargo: return try CargoLockParser.parse(text, manifest: manifest, context: context)
        case .uv: return try UVLockParser.parse(text, manifest: manifest, context: context)
        case .poetry: return try PoetryLockParser.parse(text, manifest: manifest, context: context)
        case .requirements: return try RequirementsParser.parse(text, manifest: manifest, context: context)
        case .gemfile: return try GemfileLockParser.parse(text, manifest: manifest, context: context)
        case .composer: return try ComposerLockParser.parse(text, manifest: manifest, context: context)
        case .dockerfile:
            return try DockerfileParser.parse(text).map { $0.item(context: context) }
        case .compose:
            return try ComposeFileParser.parse(text).compactMap { $0.image?.item(context: context) }
        }
    }
}
