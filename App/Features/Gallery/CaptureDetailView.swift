import SwiftUI
import AVKit
import TanosiCore

@MainActor struct CaptureDetailView: View {
    let capture: ImportedCapture
    let store: ImportedCaptureStore
@ObservedObject var gallery: GlassesGalleryModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var image: UIImage?
    @State private var file: URL?
    @State private var failure: String?
    @State private var videoAspectRatio: CGFloat = 4.0 / 3.0
@State private var confirmingDelete = false
@State private var actionBusy = false
@State private var actionMessage: String?
    @StateObject private var playback: CapturePlayback
init(capture: ImportedCapture, store: ImportedCaptureStore, gallery: GlassesGalleryModel, activities: ActivityCoordinator) {
self.capture = capture; self.store = store; self.gallery = gallery
        _playback = StateObject(wrappedValue: CapturePlayback(activities: activities))
    }
    var body: some View {
if capture.format.isVideo { videoBody } else { legacyBody }
}
private var videoBody: some View {
VStack(spacing: 0) {
HStack {
Button { dismiss() } label: {
Image(systemName: "chevron.left").font(.system(size: 22, weight: .medium)).frame(width: 44, height: 44)
}.accessibilityLabel("갤러리로 돌아가기")
Spacer()
VStack(spacing: 2) {
Text(capture.importedAt.formatted(.dateTime.weekday(.wide).locale(Locale(identifier: "ko_KR")))).font(.headline)
Text(capture.importedAt.formatted(.dateTime.hour().minute().locale(Locale(identifier: "ko_KR")))).font(.subheadline)
}
Spacer()
Color.clear.frame(width: 44, height: 44).accessibilityHidden(true)
}.padding(.horizontal, 16).padding(.top, 8)
Spacer(minLength: 0)
Group {
if let player = playback.player {
VideoPlayer(player: player).aspectRatio(videoAspectRatio, contentMode: .fit)
} else if let failure {
ContentUnavailableView(failure, systemImage: "exclamationmark.video")
} else {
ProgressView("영상을 준비하고 있어요")
}
}.frame(maxWidth: .infinity).frame(maxHeight: .infinity)
if let status = gallery.exportMessage ?? actionMessage { Text(status).font(.caption).padding(.horizontal, 16) }
HStack(spacing: 12) {
if let file { ShareLink(item: file) { videoAction("영상 공유", symbol: "square.and.arrow.up") } }
else { videoAction("영상 공유", symbol: "square.and.arrow.up").opacity(0.5) }
Button { gallery.saveSelectedVideos([capture.id]); actionMessage = "사진 앱에 저장하고 있어요." } label: {
videoAction("사진 앱에 저장", symbol: "square.and.arrow.down")
}.disabled(file == nil || gallery.busy)
videoAction("영상에는 글자 읽기를 사용할 수 없습니다", symbol: "text.viewfinder").opacity(0.5)
Button { dismiss() } label: { videoAction("갤러리로 돌아가기", symbol: "square.stack") }
Button { confirmingDelete = true } label: { videoAction("영상 삭제", symbol: "trash", destructive: true) }
.disabled(actionBusy)
}.padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 12)
}
.foregroundStyle(.black)
.background(TanosiTheme.background.ignoresSafeArea())
.task(id: capture.id) {
do {
let url = try await store.file(id: capture.id)
try Task.checkCancellation()
file = url
playback.start(url)
if let data = try? await CapturePreview.shared.image(capture, file: url, pixels: 256),
   let thumbnail = UIImage(data: data), thumbnail.size.height > 0 {
    videoAspectRatio = thumbnail.size.width / thumbnail.size.height
}
} catch is CancellationError { }
catch { failure = "영상을 열 수 없어요. 다시 시도해 주세요." }
}
.onDisappear { playback.stop() }
.onChange(of: scenePhase) { _, phase in if phase == .background { playback.stop() } }
.systemAlert("영상을 삭제할까요?", isPresented: $confirmingDelete) {
Button("삭제", role: .destructive) { deleteVideo() }
Button("취소", role: .cancel) { }
} message: { Text("앱 갤러리에 저장된 영상이 삭제됩니다.") }
}
private func videoAction(_ title: String, symbol: String, destructive: Bool = false) -> some View {
Image(systemName: symbol)
.font(.system(size: 23, weight: .regular))
.foregroundStyle(destructive ? Color.red : TanosiTheme.text)
.frame(maxWidth: .infinity, minHeight: 54)
.background(TanosiTheme.surfaceVariant, in: RoundedRectangle(cornerRadius: 16))
.accessibilityLabel(title)
}
private func deleteVideo() {
guard !actionBusy else { return }
actionBusy = true
Task {
defer { actionBusy = false }
do {
try await store.delete(id: capture.id)
await gallery.reload()
dismiss()
} catch { actionMessage = "영상을 삭제하지 못했어요. 다시 시도해 주세요." }
}
}
private var legacyBody: some View {
        ZStack {
            Color.black.opacity(0.55).ignoresSafeArea().onTapGesture { dismiss() }
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(capture.format.isPhoto ? "사진" : capture.format.isVideo ? "영상" : "녹음").font(.headline)
                    Spacer()
                    Button { dismiss() } label: { Image(systemName: "xmark").frame(width: 44, height: 44) }
                        .buttonStyle(.plain).accessibilityLabel("닫기")
                }
                if capture.format.isPhoto {
                    Group {
                        if let image { Image(uiImage: image).resizable().scaledToFit() }
                        else if failure == nil { ProgressView().frame(maxWidth: .infinity) }
                        else { MaterialIcon(icon: .gallery).frame(width: 34, height: 34).frame(maxWidth: .infinity) }
                    }.frame(minHeight: 220, maxHeight: 520).background(.black, in: RoundedRectangle(cornerRadius: 14))
                } else if let player = playback.player {
                    VideoPlayer(player: player).frame(height: capture.format.isVideo ? 320 : 120)
                        .clipShape(RoundedRectangle(cornerRadius: 14))
                } else if !capture.playbackReady {
                    FeatureCaption("녹음 원본을 보관했습니다. 이 파일의 재생 가능 여부를 확인하지 못했어요.")
                    if let file { ShareLink("녹음 파일 공유", item: file) }
                }
                if let failure { FeatureCaption(failure) }
                if let message = playback.message { FeatureCaption(message) }
                Text(capture.importedAt.formatted(.dateTime.month(.defaultDigits).day().hour().minute())).font(.system(size: 14))
                Text(ByteCountFormatter.string(fromByteCount: capture.byteCount, countStyle: .file))
                    .font(.system(size: 12, design: .monospaced)).foregroundStyle(TanosiTheme.muted)
            }.padding(14).frame(maxWidth: 600).background(TanosiTheme.surface, in: RoundedRectangle(cornerRadius: 22)).padding(12)
        }.presentationBackground(.clear)
            .task(id: capture.id) {
                do {
                    let url = try await store.file(id: capture.id); try Task.checkCancellation(); file = url
                    if capture.format.isPhoto {
                        if let data = try await CapturePreview.shared.image(capture, file: url, pixels: 1_280) {
                            try Task.checkCancellation(); image = UIImage(data: data)
                        }
                    } else if capture.playbackReady { playback.start(url) }
                } catch is CancellationError {} catch { failure = "파일을 열지 못했어요. 원본 상태를 확인해 주세요." }
            }
            .onDisappear { playback.stop() }
            .onChange(of: scenePhase) { _, phase in if phase == .background { playback.stop() } }
    }
}

@MainActor final class CapturePlayback: ObservableObject {
    @Published private(set) var player: AVQueuePlayer?
    @Published private(set) var message: String?
    private let activities: ActivityCoordinator
    private var lease: ActivityLease?
    private var looper: AVPlayerLooper?
    private var ownsAudio = false
    private var cleanup: Task<Void, Never>?
    private var interruption: NSObjectProtocol?
    private var routeChange: NSObjectProtocol?
    private var playerObservation: NSKeyValueObservation?
    private var loopObservation: NSKeyValueObservation?
    private var generation = UUID()
    init(activities: ActivityCoordinator) { self.activities = activities }
    func start(_ file: URL) {
        guard lease == nil else { return }
        generation = UUID(); let ticket = generation
        do {
            // AVAudioSession category changes affect recording as well as output.
            lease = try activities.acquire(.gallery, resources: [.microphone, .speaker])
            let audio = AVAudioSession.sharedInstance()
            try audio.setCategory(.playback, mode: .moviePlayback); try audio.setActive(true); ownsAudio = true
            let queue = AVQueuePlayer(); player = queue
            looper = AVPlayerLooper(player: queue, templateItem: AVPlayerItem(url: file))
            playerObservation = queue.observe(\.status, options: [.initial, .new]) { [weak self] value, _ in
                let failed = value.status == .failed
                Task { @MainActor in
                    guard let self, self.generation == ticket, failed else { return }
                    self.message = "이 파일을 재생하지 못했어요."; self.stop()
                }
            }
            loopObservation = looper?.observe(\.status, options: [.initial, .new]) { [weak self] value, _ in
                let failed = value.status == .failed
                Task { @MainActor in
                    guard let self, self.generation == ticket, failed else { return }
                    self.message = "이 파일을 재생하지 못했어요."; self.stop()
                }
            }
            interruption = NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in if self?.generation == ticket { self?.stop() } }
            }
            routeChange = NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
                let removed = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt) == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue
                Task { @MainActor in if self?.generation == ticket, removed { self?.stop() } }
            }
            queue.play()
        } catch {
            message = "다른 소리 재생을 종료한 뒤 파일을 다시 열어 주세요."; stop()
        }
    }
    func stop() {
        generation = UUID(); playerObservation?.invalidate(); playerObservation = nil
        loopObservation?.invalidate(); loopObservation = nil
        player?.pause(); looper?.disableLooping(); looper = nil
        player?.removeAllItems(); player = nil
        if let interruption { NotificationCenter.default.removeObserver(interruption); self.interruption = nil }
        if let routeChange { NotificationCenter.default.removeObserver(routeChange); self.routeChange = nil }
        guard let lease, cleanup == nil else { return }
        cleanup = Task { [self] in
            while ownsAudio {
                do { try AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation); ownsAudio = false }
                catch { try? await Task.sleep(nanoseconds: 100_000_000) }
            }
            activities.release(lease); self.lease = nil; cleanup = nil
        }
    }
    func stopAndWait() async {
        stop()
        if let cleanup { await cleanup.value }
    }
}
