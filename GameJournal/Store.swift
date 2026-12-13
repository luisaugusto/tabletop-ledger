import Foundation
import Observation

@MainActor @Observable final class JournalStore {
    var data: JournalData
    var error: String?
    let analytics: ProductAnalytics
    let diagnostics: JournalDiagnostics
    private let url: URL
    init(url: URL = URL.documentsDirectory.appending(path: "game-journal-v1.json"),
         analytics: ProductAnalytics = .disabled, diagnostics: JournalDiagnostics = .disabled) {
        self.url = url
        self.analytics = analytics
        self.diagnostics = diagnostics
        do {
            if FileManager.default.fileExists(atPath: url.path) {
                data = try JSONDecoder().decode(JournalData.self, from: Data(contentsOf: url))
            } else { data = JournalData() }
        } catch {
            data = JournalData()
            self.error = "Your journal could not be opened. Your existing file has not been changed. \(error.localizedDescription)"
        }
    }
    var me: Player { data.players.first(where: \.isMe) ?? data.players[0] }
    func name(_ id: UUID) -> String { data.players.first { $0.id == id }?.name ?? "Unknown player" }
    func save(_ session: GameSession, players: [Player], creationSource: SessionCreationSource = .manual) throws {
        var next = data
        for player in players where !next.players.contains(where: { $0.id == player.id }) { next.players.append(player) }
        let existingIndex = next.sessions.firstIndex(where: { $0.id == session.id })
        if let index = existingIndex { next.sessions[index] = session }
        else { next.sessions.append(session) }
        try persist(next, operation: .saveSession)
        if existingIndex == nil { analytics.capture(.sessionCreated(source: creationSource)) }
    }
    func renameMe(_ name: String) throws {
        var next = data
        if let index = next.players.firstIndex(where: \.isMe) { next.players[index].name = name }
        try persist(next, operation: .renameProfile)
    }
    private func persist(_ next: JournalData, operation: JournalDiagnostics.Operation) throws {
        guard error == nil else { throw CocoaError(.fileReadCorruptFile) }
        let encoded = try JSONEncoder().encode(next)
        do {
            try encoded.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            if url.isFileURL, Self.isReportableWriteFailure(error) {
                diagnostics.captureWriteFailure(operation)
            }
            throw error
        }
        data = next
    }

    static func isReportableWriteFailure(_ error: Error) -> Bool {
        let error = error as NSError
        guard error.domain == NSCocoaErrorDomain else { return false }
        switch CocoaError.Code(rawValue: error.code) {
        case .fileNoSuchFile, .fileWriteUnknown, .fileWriteNoPermission, .fileWriteInvalidFileName,
             .fileWriteFileExists, .fileWriteOutOfSpace, .fileWriteVolumeReadOnly:
            break
        default:
            return false
        }

        let cause = error.userInfo[NSUnderlyingErrorKey] as? NSError
        switch (cause?.domain, cause?.code) {
        case (NSURLErrorDomain, _),
             (NSCocoaErrorDomain, CocoaError.Code.userCancelled.rawValue),
             (NSPOSIXErrorDomain, Int(POSIXErrorCode.ECANCELED.rawValue)):
            return false
        default:
            return true
        }
    }
}
