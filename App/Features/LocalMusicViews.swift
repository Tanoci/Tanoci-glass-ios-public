import SwiftUI
import PhotosUI
import AVFoundation
import MediaPlayer
import UniformTypeIdentifiers
import FirebaseAuth
import TanosiCore

struct LocalMusicTrack: Identifiable, Equatable {
    let url: URL
    var id: URL { url }
    var title: String { url.deletingPathExtension().lastPathComponent }
}

@MainActor final class LocalMusicPlayerModel: ObservableObject {
    @Published private(set) var current: LocalMusicTrack?
    @Published private(set) var isPlaying = false
    @Published private(set) var duration: TimeInterval = 0
    /// Set when a track fails after playback started (for example an unreadable file).
    @Published var playbackError: String?
    private var itemStatusObservation: NSKeyValueObservation?
    private var itemObservers: [NSObjectProtocol] = []
private var player: AVPlayer?
private var pendingSeekTime: TimeInterval?
private var seekGeneration = 0
    private var lease: ActivityLease?
private var audioRouteReleaseTask: Task<Void, Never>?
    private let activities: ActivityCoordinator
    private var durationTask: Task<Void, Never>?
    private var accountID = Auth.auth().currentUser?.uid
    private var authHandle: AuthStateDidChangeListenerHandle?

    init(activities: ActivityCoordinator) {
        self.activities = activities
        activities.onSpeakerRequested { [weak self] in self?.pause() }
configureRemoteCommands()
        authHandle = Auth.auth().addStateDidChangeListener { [weak self] _, user in
            Task { @MainActor [weak self] in
                guard Auth.auth().currentUser?.uid == user?.uid, let self,
                      self.accountID != user?.uid else { return }
                self.accountID = user?.uid
                self.stop(clearTrack: true)
            }
        }
    }

var currentTime: TimeInterval {
if let pendingSeekTime { return pendingSeekTime }
let seconds = player?.currentTime().seconds ?? 0
return seconds.isFinite && seconds >= 0 ? seconds : 0
}

    /// #377 "랜덤 재생": songs picked at random one after another until a song is chosen by hand.
    private(set) var shuffleTracks: [LocalMusicTrack] = []
    func playShuffled(_ tracks: [LocalMusicTrack]) throws {
        // Never the song that played last when there is another one.
        let others = tracks.filter { $0.id != current?.id }
        guard let pick = (others.isEmpty ? tracks : others).randomElement() else { return }
        try play(pick)
        shuffleTracks = tracks
    }
    func play(_ track: LocalMusicTrack) throws {
        shuffleTracks = []
        if current?.id == track.id {
            try togglePlayback()
            return
        }
        stop(clearTrack: true)
audioRouteReleaseTask?.cancel()
        let lease = try activities.acquire(.music, resources: [.speaker])
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default)
            try session.setActive(true)
let next = AVPlayer(url: track.url)
next.play()
            player = next
            current = track
duration = 0
            isPlaying = true
            self.lease = lease
            observeItem(next.currentItem)
            loadDuration(for: track)
updateNowPlaying()
        } catch {
            activities.release(lease)
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            throw error
        }
    }

func togglePlayback() throws {
guard let player else { return }
if isPlaying { pause(); return }
audioRouteReleaseTask?.cancel()
        let lease = try activities.acquire(.music, resources: [.speaker])
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default)
            try session.setActive(true)
player.play()
            self.lease = lease
            isPlaying = true
updateNowPlaying()
        } catch {
            activities.release(lease)
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            throw error
        }
    }

    func pause() {
        isPlaying = false
player?.pause()
updateNowPlaying()
        releaseAudioRoute()
    }

    func stop(clearTrack: Bool = false) {
        clearItemObservers()
player?.pause()
        player = nil
pendingSeekTime = nil
seekGeneration += 1
        isPlaying = false
        durationTask?.cancel()
        durationTask = nil
        duration = 0
        if clearTrack { current = nil }
updateNowPlaying()
        releaseAudioRoute()
    }

    func seek(to time: TimeInterval) {
        let position = max(0, min(time, duration > 0 ? duration : time))
        guard let player else { return }
seekGeneration += 1
let generation = seekGeneration
pendingSeekTime = position
player.seek(to: CMTime(seconds: position, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] finished in
Task { @MainActor in
guard let self, finished, self.seekGeneration == generation else { return }
self.pendingSeekTime = nil
self.updateNowPlaying()
}
}
updateNowPlaying()
    }
private func updateNowPlaying() {
let center = MPNowPlayingInfoCenter.default()
guard let current else {
center.nowPlayingInfo = nil
center.playbackState = .stopped
return
}
center.nowPlayingInfo = [
MPMediaItemPropertyTitle: current.title,
MPMediaItemPropertyArtist: "내 음악",
MPMediaItemPropertyPlaybackDuration: duration,
MPNowPlayingInfoPropertyElapsedPlaybackTime: currentTime,
MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0
]
center.playbackState = isPlaying ? .playing : .paused
}
private func configureRemoteCommands() {
let commands = MPRemoteCommandCenter.shared()
commands.playCommand.addTarget { [weak self] _ in
Task { @MainActor in
guard let self, !self.isPlaying else { return }
try? self.togglePlayback()
}
return .success
}
commands.pauseCommand.addTarget { [weak self] _ in
Task { @MainActor in self?.pause() }
return .success
}
commands.changePlaybackPositionCommand.addTarget { [weak self] event in
guard let position = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
Task { @MainActor in self?.seek(to: position.positionTime) }
return .success
}
}

    private func releaseAudioRoute() {
        if let lease { activities.release(lease); self.lease = nil }
        audioRouteReleaseTask?.cancel()
        audioRouteReleaseTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(100))
            guard !Task.isCancelled, let self, !self.isPlaying,
                  self.activities.isAvailable(.speaker) else { return }
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    /// Watches the playing item so a failed or finished track does not stay "playing" and keep the speaker.
    private func observeItem(_ item: AVPlayerItem?) {
        clearItemObservers()
        guard let item else { return }
        let id = ObjectIdentifier(item)
        itemStatusObservation = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            guard item.status == .failed else { return }
            Task { @MainActor [weak self] in self?.playbackFailed(id) }
        }
        let center = NotificationCenter.default
        itemObservers = [
            center.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in self?.playbackEnded(id) }
            },
            center.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: item, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in self?.playbackFailed(id) }
            }
        ]
    }

    private func clearItemObservers() {
        itemStatusObservation?.invalidate()
        itemStatusObservation = nil
        itemObservers.forEach { NotificationCenter.default.removeObserver($0) }
        itemObservers = []
    }

    private func isCurrentItem(_ id: ObjectIdentifier) -> Bool {
        guard let item = player?.currentItem else { return false }
        return ObjectIdentifier(item) == id
    }

    private func playbackEnded(_ id: ObjectIdentifier) {
        guard isCurrentItem(id) else { return }
        if !shuffleTracks.isEmpty {
            let tracks = shuffleTracks
            if (try? playShuffled(tracks)) != nil { return }
        }
        pause()
        seek(to: 0)
    }

    private func playbackFailed(_ id: ObjectIdentifier) {
        guard isCurrentItem(id) else { return }
        stop(clearTrack: true)
        playbackError = "이 파일을 재생할 수 없어요. 다른 노래를 선택해 주세요."
    }

    private func loadDuration(for track: LocalMusicTrack) {
        durationTask?.cancel()
        durationTask = Task { [weak self] in
            do {
                let asset = AVURLAsset(url: track.url)
                let time = try await asset.load(.duration)
                let seconds = time.seconds
                guard !Task.isCancelled, let self, self.current?.id == track.id,
                      seconds.isFinite, seconds > 0 else { return }
                self.duration = seconds
self.updateNowPlaying()
            } catch { }
        }
    }
}

@MainActor struct LocalMusicFeatureView: View {
    @ObservedObject var playback: LocalMusicPlayerModel
    @State private var tracks: [LocalMusicTrack] = []
    @State private var accountID: String? = Auth.auth().currentUser?.uid
    @State private var authHandle: AuthStateDidChangeListenerHandle?
    @State private var searchText = ""
    @State private var importing = false
    @State private var importingAccountID: String?
    @State private var importError: String?
    @State private var alertTitle = "노래를 가져오지 못했어요"
    @State private var deletingTrack: LocalMusicTrack?
    @State private var seekPosition: TimeInterval = 0
    @State private var isSeekingPlayback = false
    @State private var observedPlaybackTime: TimeInterval = 0
    @FocusState private var searchFocused: Bool
    private var musicFolder: URL? {
        guard let accountID else { return nil }
        let root = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Music", isDirectory: true)
        return PhoneUserProfileStore.shared.accountDataDirectory(root: root, userID: accountID)
    }

    private var visibleTracks: [LocalMusicTrack] {
        guard !searchText.isEmpty else { return tracks }
        return tracks.filter { $0.title.localizedCaseInsensitiveContains(searchText) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(TanosiTheme.muted)
                TextField("곡 이름 검색", text: $searchText)
                    .textInputAutocapitalization(.never)
                    .accessibilityLabel("음악 검색")
                    .focused($searchFocused)
                if !searchText.isEmpty {
                    Button { searchText = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .accessibilityLabel("검색 지우기")
                }
            }
            .padding(.horizontal, 14).frame(height: 46)
            .background(TanosiTheme.surface, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(TanosiTheme.outline, lineWidth: 1))
            .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 18)

            HStack {
                Text("내 음악").font(.system(size: 22, weight: .bold))
                Spacer()
                Button { searchFocused = false; importingAccountID = accountID; importing = true } label: {
                    Label("노래 추가", systemImage: "plus").font(.system(size: 14, weight: .semibold))
                        .padding(.horizontal, 12).padding(.vertical, 10)
                }
                .modifier(FeatureGuideTarget(route: .music, shape: .rounded(14)))
            }
            .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 22)
            .simultaneousGesture(TapGesture().onEnded { searchFocused = false })

            if visibleTracks.isEmpty {
                ContentUnavailableView(searchText.isEmpty ? "저장된 노래가 없어요" : "검색 결과가 없어요",
                                       systemImage: searchText.isEmpty ? "music.note" : "magnifyingglass",
                                       description: Text(searchText.isEmpty ? "노래 추가를 눌러 기기에 저장된 음악을 가져오세요." : "다른 곡 이름으로 검색해 보세요."))
                    .onTapGesture { searchFocused = false }
                Spacer(minLength: 0)
            } else {
                List {
                    ForEach(Array(visibleTracks.enumerated()), id: \.element.id) { index, track in
                        Button { play(track) } label: {
                            HStack(spacing: 13) {
                                Text(String(format: "%02d", index + 1))
                                    .font(.system(size: 13, weight: .medium, design: .monospaced))
                                    .foregroundStyle(TanosiTheme.muted).frame(width: 28)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(track.title).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                                    Text(track.url.pathExtension.uppercased()).font(.system(size: 12)).foregroundStyle(TanosiTheme.muted)
                                }
                                Spacer()
                                if playback.current?.id == track.id && playback.isPlaying {
                                    MusicWaveform(isPlaying: true)
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 8).contentShape(Rectangle())
                        }.buttonStyle(.plain).listRowSeparator(.visible)
                            .contextMenu {
                                Button(role: .destructive) { deletingTrack = track } label: {
                                    Label("삭제", systemImage: "trash")
                                }
                            }
                            .modifier(FeatureGuideTarget(route: .music, step: "play"))
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .background(TanosiTheme.surface)
                .scrollDismissesKeyboard(.interactively)
                .simultaneousGesture(TapGesture().onEnded { searchFocused = false })
            }

            if let current = playback.current, !searchFocused {
                VStack(spacing: 0) {
                    Slider(value: Binding(
                        get: { isSeekingPlayback ? seekPosition : observedPlaybackTime },
                        set: { value in
                            seekPosition = value
                        }
                    ), in: 0...max(playback.duration, 1), onEditingChanged: { isEditing in
                        if isEditing {
                            isSeekingPlayback = true
                        } else {
                            playback.seek(to: seekPosition)
                            observedPlaybackTime = seekPosition
                            isSeekingPlayback = false
                        }
                    })
                    .tint(.orange)
                    .disabled(playback.duration <= 0)
                    .padding(.horizontal, 18)
                    TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                        HStack {
                            Text(playbackTime(isSeekingPlayback ? seekPosition : observedPlaybackTime))
                            Spacer()
                            Text(playback.duration > 0 ? playbackTime(playback.duration) : "길이 확인 중")
                        }
                        .font(.system(size: 10, weight: .medium, design: .rounded))
                        .foregroundStyle(TanosiTheme.muted)
                        .padding(.horizontal, 18)
                    }
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(current.title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                            Text("내 음악").font(.system(size: 12)).foregroundStyle(TanosiTheme.muted)
                        }
                        Spacer(minLength: 4)
                        Button { step(-1) } label: {
                            Image(systemName: "backward.end.fill")
                                .font(.system(size: 23, weight: .medium))
                                .frame(width: 44, height: 44)
                        }.accessibilityLabel("이전 곡")
                        Button { runPlayback { try playback.togglePlayback() } } label: {
                            Image(systemName: playback.isPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: 27, weight: .medium))
                                .frame(width: 44, height: 44)
                        }.accessibilityLabel(playback.isPlaying ? "일시정지" : "재생")
                        Button { step(1) } label: {
                            Image(systemName: "forward.end.fill")
                                .font(.system(size: 23, weight: .medium))
                                .frame(width: 44, height: 44)
                        }.accessibilityLabel("다음 곡")
                    }.buttonStyle(.plain).padding(.horizontal, 20).frame(height: 54)
                }.background(TanosiTheme.surface)
            }
        }
        .background(TanosiTheme.surface)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.audio], allowsMultipleSelection: true) { result in
            // The picker may finish after an account change; import only into the account that opened it.
            guard importingAccountID == accountID, accountID == Auth.auth().currentUser?.uid,
                  let folder = musicFolder else { return }
            let sources: [URL]
            do { sources = try result.get() } catch {
                alertTitle = "노래를 가져오지 못했어요"
                importError = error.localizedDescription
                return
            }
            Task {
                // Copy off the main actor so large files do not freeze the screen.
                let failure = await Task.detached(priority: .userInitiated) { Self.copyTracks(sources, into: folder) }.value
                // Show whatever was copied, even when some files failed.
                loadTracks()
                if let failure {
                    alertTitle = "노래를 가져오지 못했어요"
                    importError = failure
                }
            }
        }
        .confirmationDialog("노래를 삭제할까요?", isPresented: Binding(
            get: { deletingTrack != nil },
            set: { if !$0 { deletingTrack = nil } }
        ), titleVisibility: .visible, presenting: deletingTrack) { track in
            Button("삭제", role: .destructive) { delete(track) }
            Button("취소", role: .cancel) { deletingTrack = nil }
        } message: { track in
            Text("'\(track.title)'을(를) 이 기기에서 삭제합니다. 되돌릴 수 없어요.")
        }
        .alert(alertTitle, isPresented: Binding(get: { importError != nil }, set: { if !$0 { importError = nil } })) {
            Button("확인", role: .cancel) { importError = nil }
        } message: { Text(importError ?? "") }
        .onAppear {
            accountID = Auth.auth().currentUser?.uid
            loadTracks()
            authHandle = Auth.auth().addStateDidChangeListener { _, user in
                Task { @MainActor in
                    guard Auth.auth().currentUser?.uid == user?.uid, accountID != user?.uid else { return }
                    accountID = user?.uid
                    loadTracks()
                }
            }
        }
        .onDisappear {
            if let authHandle { Auth.auth().removeStateDidChangeListener(authHandle) }
            authHandle = nil
        }
        .onChange(of: playback.playbackError) { _, error in
            guard let error else { return }
            playback.playbackError = nil
            alertTitle = "노래를 재생하지 못했어요"
            importError = error
        }
        .onChange(of: playback.current?.id) { _, _ in
            observedPlaybackTime = playback.currentTime
            seekPosition = observedPlaybackTime
            isSeekingPlayback = false
        }
        .task {
            while !Task.isCancelled {
                if !isSeekingPlayback { observedPlaybackTime = playback.currentTime }
                do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
            }
        }
    }

    /// Copies each file; returns the first failure message, or nil when every file was copied.
    nonisolated private static func copyTracks(_ sources: [URL], into folder: URL) -> String? {
        var failure: String?
        for source in sources {
            let access = source.startAccessingSecurityScopedResource()
            defer { if access { source.stopAccessingSecurityScopedResource() } }
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let base = source.deletingPathExtension().lastPathComponent
                let ext = source.pathExtension
                var destination = folder.appendingPathComponent(source.lastPathComponent)
                var suffix = 2
                while FileManager.default.fileExists(atPath: destination.path) {
                    destination = folder.appendingPathComponent("\(base) (\(suffix)).\(ext)")
                    suffix += 1
                }
                try FileManager.default.copyItem(at: source, to: destination)
            } catch {
                if failure == nil { failure = error.localizedDescription }
            }
        }
        return failure
    }

    private func loadTracks() {
        guard let folder = musicFolder else {
            tracks = []
            playback.stop(clearTrack: true)
            return
        }
        tracks = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { UTType(filenameExtension: $0.pathExtension)?.conforms(to: .audio) == true }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            .map(LocalMusicTrack.init(url:))
        if let current = playback.current, !tracks.contains(where: { $0.id == current.id }) {
            playback.stop(clearTrack: true)
        }
    }

    private func delete(_ track: LocalMusicTrack) {
        deletingTrack = nil
        if playback.current?.id == track.id { playback.stop(clearTrack: true) }
        do { try FileManager.default.removeItem(at: track.url) }
        catch {
            alertTitle = "노래를 삭제하지 못했어요"
            importError = error.localizedDescription
        }
        loadTracks()
    }

    private func play(_ track: LocalMusicTrack) {
        runPlayback { try playback.play(track) }
    }

    private func runPlayback(_ action: () throws -> Void) {
        do { try action() }
        catch {
            alertTitle = "노래를 재생하지 못했어요"
            importError = error.localizedDescription
        }
    }

    private func step(_ offset: Int) {
        guard let current = playback.current,
              let index = tracks.firstIndex(where: { $0.id == current.id }), !tracks.isEmpty else { return }
        let next = tracks[(index + offset + tracks.count) % tracks.count]
        // With a single track, previous/next restarts it instead of toggling playback off.
        if next.id == current.id {
            playback.seek(to: 0)
            if !playback.isPlaying { runPlayback { try playback.togglePlayback() } }
            return
        }
        play(next)
    }

    private func playbackTime(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        return "\(Int(seconds) / 60):\(String(format: "%02d", Int(seconds) % 60))"
    }
}

struct MusicWaveform: View {
    let isPlaying: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 0.12, paused: !isPlaying)) { timeline in
            let phase = timeline.date.timeIntervalSinceReferenceDate * 7
            HStack(alignment: .center, spacing: 2) {
                ForEach(0..<5, id: \.self) { index in
                    Capsule()
                        .fill(.orange)
                        .frame(width: 2, height: isPlaying ? 5 + abs(sin(phase + Double(index))) * 14 : 4)
                }
            }
            .frame(width: 22, height: 22)
        }
        .accessibilityLabel(isPlaying ? "재생 중" : "일시 정지")
    }
}
