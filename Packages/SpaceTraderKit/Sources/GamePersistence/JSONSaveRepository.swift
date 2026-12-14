import Foundation

/// A successful lookup at an explicitly injected save-file location.
///
/// A missing save is normal for a fresh installation, so it is represented as
/// a result rather than being conflated with a damaged or unreadable save.
public enum SaveLoadResult: Equatable, Sendable {
    case missing
    case loaded(SaveEnvelope)
}

/// Recoverable storage failures. Callers can offer a new game while retaining
/// the original file for support or a future migration.
public enum SaveRepositoryError: Error, Equatable, Sendable {
    case corruptData
    case unsupportedSchemaVersion(found: Int, supported: Int)
    case readFailed
    case encodingFailed
    case writeFailed
    case recoveryFailed
}

extension SaveRepositoryError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .corruptData:
            "The save file is not valid game data."
        case .unsupportedSchemaVersion(let found, let supported):
            "Save schema version \(found) is not supported; this build supports version \(supported)."
        case .readFailed:
            "The save file could not be read."
        case .encodingFailed:
            "The current game could not be encoded for saving."
        case .recoveryFailed:
            "Could not copy the previous career for recovery. The original file is protected."
        case .writeFailed:
            "The save file could not be written."
        }
    }
}

/// Synchronous JSON storage around one caller-selected file URL.
///
/// Application Support discovery and platform lifecycle policy deliberately
/// live outside this package. `Data.write(options: .atomic)` writes a temporary
/// sibling and replaces the destination only after the data is complete.
public struct JSONSaveRepository: Sendable {
    public let fileURL: URL

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    public func load() throws -> SaveLoadResult {
        let data: Data

        do {
            data = try Data(contentsOf: fileURL)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return .missing
        } catch {
            throw SaveRepositoryError.readFailed
        }

        let decoder = JSONDecoder()
        let header: SchemaHeader

        do {
            header = try decoder.decode(SchemaHeader.self, from: data)
        } catch {
            throw SaveRepositoryError.corruptData
        }

        guard header.schemaVersion == SaveEnvelope.currentSchemaVersion else {
            throw SaveRepositoryError.unsupportedSchemaVersion(
                found: header.schemaVersion,
                supported: SaveEnvelope.currentSchemaVersion
            )
        }

        do {
            return .loaded(try decoder.decode(SaveEnvelope.self, from: data))
        } catch {
            throw SaveRepositoryError.corruptData
        }
    }

    /// Preserve the exact bytes, even when the schema or JSON cannot be read.
    /// A new file name for every recovery keeps earlier copies intact.
    public func archiveRejectedSave() throws {
        let backup = fileURL.deletingPathExtension()
            .appendingPathExtension("recovery-\(UUID().uuidString).json")
        do {
            let info = try fileURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard info.isRegularFile == true, info.isSymbolicLink != true else {
                throw SaveRepositoryError.recoveryFailed
            }
            try FileManager.default.copyItem(at: fileURL, to: backup)
        } catch {
            throw SaveRepositoryError.recoveryFailed
        }
    }

    public func save(_ envelope: SaveEnvelope) throws {
        guard envelope.schemaVersion == SaveEnvelope.currentSchemaVersion else {
            throw SaveRepositoryError.unsupportedSchemaVersion(
                found: envelope.schemaVersion,
                supported: SaveEnvelope.currentSchemaVersion
            )
        }

        let data: Data
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            data = try encoder.encode(envelope)
        } catch {
            throw SaveRepositoryError.encodingFailed
        }

        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try data.write(to: fileURL, options: .atomic)
        } catch {
            throw SaveRepositoryError.writeFailed
        }
    }
}

private struct SchemaHeader: Decodable {
    let schemaVersion: Int
}
