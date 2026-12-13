import CryptoKit
import Foundation

/// `manifest.json` in the models directory. Describes an embedding model, a liveness
/// model and the calibration measured for that exact pair. Either model slot may be
/// absent; each is replaceable on its own (see Documentation/model-format.md).
struct ModelManifest: Codable, Equatable, Sendable {
    static let fileName = "manifest.json"
    static let currentFormatVersion = 1
    /// Manifests are tiny; refuse anything that is clearly not one.
    static let maximumBytes = 65_536

    let formatVersion: Int
    let embedding: ModelConfiguration?
    let liveness: ModelConfiguration?
    let calibration: ModelCalibration?

    enum DecodeError: Error, Equatable {
        case tooLarge, unsupportedFormatVersion(Int), malformed(String)
    }

    /// Decodes and checks the format version. Unknown versions are rejected so a
    /// newer manifest is never half-understood by an older app.
    static func decode(_ data: Data) throws -> ModelManifest {
        guard data.count <= maximumBytes else { throw DecodeError.tooLarge }
        // Read the version first so an unknown format reports as such, not as a field error.
        struct Header: Decodable { let formatVersion: Int }
        let header: Header
        do { header = try JSONDecoder().decode(Header.self, from: data) } catch {
            throw DecodeError.malformed("manifest.json is not valid JSON or has no formatVersion")
        }
        guard header.formatVersion == currentFormatVersion else {
            throw DecodeError.unsupportedFormatVersion(header.formatVersion)
        }
        do { return try JSONDecoder().decode(ModelManifest.self, from: data) } catch {
            throw DecodeError.malformed("manifest.json has missing or mistyped fields")
        }
    }
}

// MARK: - Structural validation (no file access)

enum ModelValidation {
    /// Same alphabet and length limit BiometricTemplate uses for stored model IDs.
    static func isValidIdentifier(_ value: String) -> Bool {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        return !value.isEmpty && value.utf8.count <= 96 && value.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    static func isValidSHA256(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    static let modelExtensions: Set<String> = ["mlmodelc", "mlpackage", "mlmodel"]

    /// Returns a plain-language problem, or nil when the preprocessing is sane.
    static func problem(in preprocessing: PreprocessingConfiguration) -> String? {
        let p = preprocessing
        guard (1...512).contains(p.width), (1...512).contains(p.height) else {
            return "input size must be between 1 and 512 pixels"
        }
        guard p.cropScale.isFinite, p.cropScale > 0, p.cropScale <= 4 else { return "crop scale must be between 0 and 4" }
        guard [1, 3].contains(p.mean.count), [1, 3].contains(p.scale.count) else {
            return "mean and scale must each list 1 or 3 values"
        }
        guard p.mean.allSatisfy(\.isFinite), p.scale.allSatisfy({ $0.isFinite && $0 != 0 }) else {
            return "mean and scale must be finite and scale must not be zero"
        }
        return nil
    }

    /// Returns a plain-language problem, or nil when the configuration is well formed.
    static func problem(in configuration: ModelConfiguration, expectedRole: ModelConfiguration.Role) -> String? {
        let c = configuration
        guard c.role == expectedRole else { return "the \(expectedRole.rawValue) slot holds a \(c.role.rawValue) model" }
        guard isValidIdentifier(c.version.identifier), isValidIdentifier(c.version.version) else {
            return "model identifier or version uses unsupported characters"
        }
        guard isValidSHA256(c.version.sha256) else { return "sha256 must be 64 lowercase hex characters" }
        guard relativeFileIsSafe(c.file) else { return "model file must be a .mlmodelc, .mlpackage or .mlmodel inside the models folder" }
        guard !c.inputName.isEmpty, !c.outputName.isEmpty else { return "input and output names are required" }
        guard !c.license.trimmingCharacters(in: .whitespaces).isEmpty else { return "license is required" }
        if let problem = problem(in: c.preprocessing) { return problem }
        switch expectedRole {
        case .embedding:
            // Matches BiometricTemplate's accepted dimensions.
            guard let dimension = c.embeddingDimension, (64...512).contains(dimension) else {
                return "embeddingDimension must be between 64 and 512"
            }
        case .liveness:
            guard let index = c.liveClassIndex, (0..<16).contains(index) else { return "liveClassIndex must be between 0 and 15" }
        }
        return nil
    }

    /// Returns a plain-language problem with the calibration's own values, or nil.
    static func problem(in calibration: ModelCalibration) -> String? {
        guard isValidIdentifier(calibration.calibrationID), isValidIdentifier(calibration.matcherID) else {
            return "calibration or matcher identifier uses unsupported characters"
        }
        // 0 and 1 are never measured operating points; they would accept everything or nothing.
        let sane: (Float) -> Bool = { $0.isFinite && $0 > 0 && $0 < 1 }
        guard sane(calibration.matchThreshold), sane(calibration.livenessThreshold) else {
            return "calibration thresholds must be between 0 and 1"
        }
        return nil
    }

    /// Relative, no `..`, no absolute paths, and a Core ML extension.
    static func relativeFileIsSafe(_ file: String) -> Bool {
        guard !file.isEmpty, !file.hasPrefix("/"), !file.hasPrefix("~") else { return false }
        let components = file.split(separator: "/", omittingEmptySubsequences: false)
        guard components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { return false }
        return modelExtensions.contains((file as NSString).pathExtension.lowercased())
    }
}

// MARK: - Checksums

/// SHA-256 of an installed artifact. Files hash their bytes. Directories
/// (.mlmodelc / .mlpackage) hash every regular file in byte-wise sorted relative-path
/// order as: path UTF-8, 0x00, UInt64 big-endian size, contents. Hidden entries (name
/// starting with "." or flagged hidden) are skipped; symbolic links are rejected.
enum ModelChecksum {
    enum Failure: Error, Equatable { case missing, symbolicLink, unreadable }

    static func sha256(of url: URL) throws -> String {
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard let values else { throw Failure.missing }
        guard values.isSymbolicLink != true else { throw Failure.symbolicLink }
        var hasher = SHA256()
        if values.isDirectory == true {
            for (relative, file) in try files(in: url) {
                hasher.update(data: Data(relative.utf8))
                hasher.update(data: Data([0]))
                let size = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                withUnsafeBytes(of: UInt64(size).bigEndian) { hasher.update(bufferPointer: $0) }
                try stream(file, into: &hasher)
            }
        } else {
            try stream(url, into: &hasher)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func files(in directory: URL) throws -> [(String, URL)] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey]
        guard let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: keys,
                                                              options: [.skipsHiddenFiles]) else { throw Failure.unreadable }
        let base = directory.standardizedFileURL.resolvingSymlinksInPath().pathComponents
        var result: [(String, URL)] = []
        for case let url as URL in enumerator {
            let values = try url.resourceValues(forKeys: Set(keys))
            guard values.isSymbolicLink != true else { throw Failure.symbolicLink }
            guard values.isRegularFile == true else { continue }
            let components = url.standardizedFileURL.resolvingSymlinksInPath().pathComponents
            guard components.starts(with: base) else { throw Failure.unreadable }
            result.append((components.dropFirst(base.count).joined(separator: "/"), url))
        }
        // Byte-wise UTF-8 order so the checksum does not depend on locale.
        return result.sorted { Array($0.0.utf8).lexicographicallyPrecedes(Array($1.0.utf8)) }
    }

    private static func stream(_ url: URL, into hasher: inout SHA256) throws {
        guard let handle = try? FileHandle(forReadingFrom: url) else { throw Failure.unreadable }
        defer { try? handle.close() }
        // 1 MiB chunks keep memory flat for large models.
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
    }
}
