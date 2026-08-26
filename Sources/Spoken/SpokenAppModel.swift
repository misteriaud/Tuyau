import AVFoundation
import Foundation

@MainActor
@Observable
final class SpokenAppModel {
    let coordinator: SpokenSessionCoordinator
    private let archive: ArchiveStore
    private var player: AVAudioPlayer?

    private(set) var sessions: [SpokenSession] = []
    private(set) var searchResults: [SpokenSearchResult] = []
    private(set) var archiveError: String?

    init() {
        do {
            let archive = try ArchiveStore()
            self.archive = archive
            coordinator = SpokenSessionCoordinator(archive: archive)
            Task {
                try? await archive.recoverInterruptedSessions()
                await reloadSessions()
            }
        } catch {
            fatalError("Spoken cannot create its local archive: \(error.localizedDescription)")
        }
    }

    func reloadSessions() async {
        do { sessions = try await archive.sessions() }
        catch { archiveError = error.localizedDescription }
    }

    func search(_ query: String) async {
        do { searchResults = try await archive.search(query) }
        catch { archiveError = error.localizedDescription }
    }

    func play(_ result: SpokenSearchResult) {
        guard let audioURL = result.audioURL else { return }
        do {
            let player = try AVAudioPlayer(contentsOf: audioURL)
            player.prepareToPlay()
            player.play()
            self.player = player
        } catch { archiveError = error.localizedDescription }
    }
}
