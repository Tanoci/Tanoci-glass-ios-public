import SwiftUI
import UIKit
import AVKit
import TanosiCore
import FirebaseAuth
import CoreLocation
import ImageIO
import CoreText
import MapKit
import Intents

enum GalleryMemoryMusic: String, CaseIterable, Codable, Sendable {
    case none, serene, summer, forest

    static let soundtrackChoices: [Self] = [.serene, .summer, .forest]

    var title: String {
        switch self {
        case .none: "음악 없음"
        case .serene: "차분한 하루 · Arulo"
        case .summer: "여행의 설렘 · Ahjay Stelino"
        case .forest: "숲길 · Eugenio Mininni"
        }
    }

    var assetName: String? {
        switch self {
        case .none: nil
        case .serene: "GalleryMemoriesBGM"
        case .summer: "GalleryMemoriesSummer"
        case .forest: "GalleryMemoriesForest"
        }
    }
}

@MainActor struct GalleryMemoryPlayer: View {
    let photos: [GalleryPhoto]
    let title: String
    let repository: any LibraryRepository
    let store: ImportedCaptureStore
    @Binding var music: GalleryMemoryMusic
    let sharing: Bool
let progress: Double
    let error: String?
    let close: () -> Void
    let cancelShare: () -> Void
    let share: () -> Void
    @State private var images: [String: UIImage] = [:]
    @State private var selected = 0
    @State private var fadingPhoto: GalleryPhoto?
    @State private var fadeOpacity = 0.0
    @State private var audioPlayer: AVAudioPlayer?
@State private var ownsAudioSession = false
    @State private var failedIDs: Set<String> = []
    @State private var playerPull: CGFloat = 0
    // Set when a pull-down is released: the player shrinks and fades instead of sliding off screen.
    @State private var closing = false
    @State private var showsControls = false
    @State private var isPlaying = true
    @State private var lastManualChange = Date.distantPast

    private var safeInsets: UIEdgeInsets {
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow?.safeAreaInsets }.first ?? .zero
    }

    var body: some View {
        GeometryReader { geometry in
        ZStack {
            // Fades as the player is pulled so the album shows through, like the photo viewer.
            Color(white: 0.12).ignoresSafeArea()
                .opacity(closing ? 0 : 1 - min(playerPull / 400, 0.6))
            ZStack {
                ZStack {
                    if !photos.isEmpty {
                        slide(photos[selected])
                            .frame(width: geometry.size.width, height: geometry.size.height)
                            .clipped()
                    }
                    if let fadingPhoto {
                        slide(fadingPhoto)
                            .frame(width: geometry.size.width, height: geometry.size.height)
                            .clipped()
                            .opacity(fadeOpacity)
                            .allowsHitTesting(false)
                    }
                }
                .onTapGesture { withAnimation(.easeOut(duration: 0.2)) { showsControls.toggle() } }
                .simultaneousGesture(DragGesture(minimumDistance: 35).onEnded { drag in
                    guard abs(drag.translation.width) > abs(drag.translation.height), photos.count > 1 else { return }
                    selectPhoto((selected + (drag.translation.width < 0 ? 1 : photos.count - 1)) % photos.count)
                })
                VStack(spacing: 0) {
                    ZStack {
                        HStack {
                            Button(action: close) {
                                Image(systemName: "chevron.left")
                                    .font(.system(size: 23, weight: .bold))
                                .shadow(color: .black.opacity(0.7), radius: 4, y: 2)
                                    .frame(width: 44, height: 44)
                            }
                            .accessibilityLabel("닫기")
                            Spacer()
                            Menu {
                                ForEach(GalleryMemoryMusic.allCases, id: \.self) { option in
                                    Button(option.title) { music = option }
                                }
                            } label: {
                                Image(systemName: "music.note.list")
                                    .font(.system(size: 23, weight: .bold))
                                .shadow(color: .black.opacity(0.7), radius: 4, y: 2)
                                    .frame(width: 44, height: 44)
                            }
                        .buttonStyle(.plain)
                            .accessibilityLabel("배경 음악")
                            Menu {
                                if sharing {
                                    Button("영상 생성 취소", systemImage: "xmark", action: cancelShare)
                                } else {
                                    Button("영상 공유", systemImage: "square.and.arrow.up", action: share)
                                }
                            } label: {
                                Image(systemName: "ellipsis")
                                    .font(.system(size: 23, weight: .bold))
                                .shadow(color: .black.opacity(0.7), radius: 4, y: 2)
                                    .frame(width: 44, height: 44)
                            }
                        .buttonStyle(.plain)
                            .accessibilityLabel("추억 재생 옵션")
                        }
                .opacity(showsControls ? 1 : 0)
                .allowsHitTesting(showsControls)
                        if showsControls {
                            VStack(spacing: 2) {
                                Text(title).font(.headline).lineLimit(1)
                                if let first = photos.first {
                                    Text(first.date.formatted(.dateTime.year().month().day().locale(Locale(identifier: "ko_KR"))))
                                        .font(.subheadline)
                                }
                            }
                            .padding(.horizontal, 100)
                    .shadow(color: .black.opacity(0.7), radius: 4, y: 2)
                            .allowsHitTesting(false)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, safeInsets.top + 16)
                    Spacer()
                    if showsControls {
                        Button { isPlaying.toggle() } label: {
                            Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: 34, weight: .bold))
                            .shadow(color: .black.opacity(0.7), radius: 4, y: 2)
                                .frame(width: 64, height: 64)
                        }
                        .accessibilityLabel(isPlaying ? "추억 재생 일시정지" : "추억 재생")
                    }
                    Spacer()
                    if showsControls { memoryFilmstrip(width: geometry.size.width).padding(.bottom, 44) }
                    if showsControls || sharing {
                        HStack {
                            Spacer()
                            if sharing {
                                Button(action: cancelShare) {
                                ZStack {
                                    Circle().stroke(.white.opacity(0.3), lineWidth: 5)
                                    Circle().trim(from: 0, to: progress)
                                        .stroke(.white, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                                        .rotationEffect(.degrees(-90))
                                    Image(systemName: "xmark").font(.system(size: 15, weight: .bold))
                                }
                                .frame(width: 48, height: 48)
                                }
                                .accessibilityLabel("영상 생성 \(Int(progress * 100))퍼센트, 취소")
                            } else {
                                Button(action: share) {
                                    Image(systemName: "square.and.arrow.up")
                                        .shadow(color: .black.opacity(0.7), radius: 4, y: 2)
                                }
                                    .font(.system(size: 23, weight: .bold))
                                    .frame(width: 44, height: 44)
                                    .accessibilityLabel("영상 공유")
                            }
                        }
                        .padding(.horizontal, 20)
                        .padding(.bottom, safeInsets.bottom + 20)
                    }
                    if let error { Text(error).font(.footnote).foregroundStyle(.red).padding(.bottom, 8) }
                }
                .frame(width: geometry.size.width, height: geometry.size.height)
                .zIndex(2)
            }
            .background(Color.black.ignoresSafeArea())
            // Round before scaling so the corners follow the shrinking card, not the full screen.
            .compositingGroup()
            .clipShape(RoundedRectangle(cornerRadius: closing ? 44 : min(playerPull * 0.3, 44), style: .continuous))
            .scaleEffect(closing ? 0.6 : 1 - min(playerPull / 1_500, 0.24), anchor: .top)
            .offset(y: playerPull * 0.7)
            .opacity(closing ? 0 : 1)
            .simultaneousGesture(
                DragGesture(minimumDistance: 12)
                    .onChanged { drag in
                        guard drag.translation.height > abs(drag.translation.width) else { return }
                        playerPull = max(0, drag.translation.height)
                    }
                    .onEnded { drag in
                        guard playerPull > 0 else { return }
                        let distance = max(0, drag.translation.height)
                        if distance > 120 || (distance > 40 && drag.predictedEndTranslation.height > 220) {
                            guard !closing else { return }
                            withAnimation(.easeOut(duration: 0.28)) {
                                closing = true
                                playerPull += 80
                            }
                            Task { @MainActor in
                                try? await Task.sleep(for: .milliseconds(280))
                                // Already faded out, so skip the cover's own slide-down.
                                var transaction = Transaction()
                                transaction.disablesAnimations = true
                                withTransaction(transaction) { close() }
                            }
                        } else {
                            withAnimation(.spring(response: 0.35, dampingFraction: 0.82)) { playerPull = 0 }
                        }
                    }
            )
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .foregroundStyle(.white)
        .onAppear {
playerPull = 0
            closing = false
            fadingPhoto = nil
            fadeOpacity = 0
            for photo in photos {
                if let image = GalleryMemoryImageCache.images[photo.id] { images[photo.id] = image }
            }
            selected = photos.firstIndex { images[$0.id] != nil } ?? 0
            isPlaying = true
        }
        .task {
            await Task.yield()
            guard !Task.isCancelled else { return }
            playMusic()
        }
        .onChange(of: music) { _, _ in playMusic() }
.onChange(of: selected) { _, _ in playerPull = 0 }
.task(id: showsControls) {
    guard showsControls else { return }
    try? await Task.sleep(for: .seconds(5))
    guard !Task.isCancelled else { return }
    withAnimation(.easeOut(duration: 0.2)) { showsControls = false }
}
        .onChange(of: isPlaying) { _, playing in
            if playing { audioPlayer?.play() }
            else {
                audioPlayer?.pause()
                fadingPhoto = nil
                fadeOpacity = 0
            }
        }
.onDisappear { stopMusic() }
        .task(id: selected) {
            guard !photos.isEmpty else { return }
            // Manual selection while paused must not keep every visited photo in memory.
            defer { trimImages() }
            var readyCount = 0
            for offset in 0..<photos.count {
                let index = (selected + offset) % photos.count
                let photo = photos[index]
                if let cached = GalleryMemoryImageCache.images[photo.id] {
                    images[photo.id] = cached
                    if max(cached.size.width, cached.size.height) >= 1_000 {
                        readyCount += 1
                        if readyCount >= 2 { break }
                        continue
                    }
                }
                guard !failedIDs.contains(photo.id) else { continue }
                let data: Data?
                if let local = photo.local {
                    data = try? await repository.photoData(id: local.id)
                } else if let imported = photo.imported,
                          let file = try? await store.file(id: imported.id) {
                    data = try? await CapturePreview.shared.image(imported, file: file, pixels: 2_048)
                } else {
                    data = nil
                }
                guard !Task.isCancelled else { return }
                if let data, let image = UIImage(data: data) {
                    images[photo.id] = image
                    readyCount += 1
                    if readyCount >= 2 { break }
                }
                else { failedIDs.insert(photo.id) }
            }
        }
        .task(id: isPlaying) {
            guard isPlaying, photos.count > 1 else { return }
            var nextChange = Date().addingTimeInterval(3)
            var handledManualChange = lastManualChange
            while !Task.isCancelled {
                if handledManualChange != lastManualChange {
                    handledManualChange = lastManualChange
                    nextChange = lastManualChange.addingTimeInterval(3)
                }
                try? await Task.sleep(for: .seconds(max(0, nextChange.timeIntervalSinceNow)))
                guard !Task.isCancelled, isPlaying else { return }
                guard handledManualChange == lastManualChange else { continue }
                guard fadingPhoto == nil else {
                    nextChange = Date().addingTimeInterval(0.1)
                    continue
                }
                let currentIndex = selected
                guard let nextIndex = (1..<photos.count).map({ (currentIndex + $0) % photos.count })
                    .first(where: { images[photos[$0].id] != nil || GalleryMemoryImageCache.images[photos[$0].id] != nil }) else {
                    nextChange = Date().addingTimeInterval(0.1)
                    continue
                }
                fadingPhoto = photos[currentIndex]
                fadeOpacity = 1
                try? await Task.sleep(for: .milliseconds(50))
                guard !Task.isCancelled, selected == currentIndex, handledManualChange == lastManualChange else {
                    if handledManualChange == lastManualChange { fadingPhoto = nil }
                    nextChange = Date().addingTimeInterval(3)
                    continue
                }
                var transaction = Transaction(animation: nil)
                transaction.disablesAnimations = true
                withTransaction(transaction) { selected = nextIndex }
                withAnimation(.easeInOut(duration: 1)) { fadeOpacity = 0 }
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                if handledManualChange == lastManualChange { fadingPhoto = nil }
                nextChange = Date().addingTimeInterval(2)
                trimImages()
            }
        }
        }
        .ignoresSafeArea()
        .presentationBackground(.clear)
    }

    private func trimImages() {
        guard !photos.isEmpty, photos.indices.contains(selected) else { return }
        var keep: Set<String> = [photos[selected].id, photos[(selected + 1) % photos.count].id]
        // When the photo right after fails to load, keep the next one that did load so playback can move on.
        if let loadedNext = (1..<photos.count).lazy.map({ photos[(selected + $0) % photos.count].id })
            .first(where: { images[$0] != nil }) {
            keep.insert(loadedNext)
        }
        if let fadingPhoto { keep.insert(fadingPhoto.id) }
        images = images.filter { keep.contains($0.key) }
    }

    private func selectPhoto(_ index: Int) {
        guard photos.indices.contains(index), index != selected else { return }
        fadingPhoto = photos[selected]
        fadeOpacity = 1
        lastManualChange = Date()
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) { selected = index }
        withAnimation(.easeInOut(duration: 0.5)) { fadeOpacity = 0 }
        let change = lastManualChange
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(500))
            if lastManualChange == change, selected == index { fadingPhoto = nil }
        }
    }

    private func memoryFilmstrip(width: CGFloat) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 8) {
                    ForEach(photos.indices, id: \.self) { index in
                        let photo = photos[index]
                        Button { selectPhoto(index) } label: {
                            Group {
                                if let local = photo.local { LibraryThumbnail(photo: local, repository: repository) }
                                else if let imported = photo.imported { CaptureThumbnail(capture: imported, store: store) }
                            }
                            .frame(width: 40, height: 56)
                            .clipped()
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(selected == index ? .white : .clear, lineWidth: 2))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(index + 1)번째 사진")
                        .id(index)
                    }
                }
                .padding(.horizontal, max(16, width / 2 - 20))
            }
            .frame(height: 64)
            .scrollIndicators(.hidden)
            .onAppear { proxy.scrollTo(selected, anchor: .center) }
            .onChange(of: selected) { _, index in
                withAnimation(.easeInOut(duration: 0.4)) { proxy.scrollTo(index, anchor: .center) }
            }
        }
    }

    private func slide(_ photo: GalleryPhoto) -> some View {
        GeometryReader { geometry in
            ZStack {
                if let image = images[photo.id] ?? GalleryMemoryImageCache.images[photo.id] {
                    Image(uiImage: image).resizable().scaledToFill()
                        .frame(width: geometry.size.width, height: geometry.size.height)
                    .clipped()
                } else if failedIDs.contains(photo.id) {
                    ContentUnavailableView("사진을 불러올 수 없습니다", systemImage: "photo")
                } else {
                    ProgressView().tint(.white)
                }
                LinearGradient(colors: [.clear, .black.opacity(0.5)], startPoint: .center, endPoint: .bottom)
                VStack {
                    Spacer()
                if photo.id == photos.first?.id && !showsControls {
                    Text(title).font(.system(size: 32, weight: .bold))
                    Text(photo.date.formatted(.dateTime.year().month().day().locale(Locale(identifier: "ko_KR"))))
                        .font(.title3)
                }
                }
                .padding(.bottom, 200)
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .clipped()
        }
    }

    private func playMusic() {
        audioPlayer?.stop()
        audioPlayer = nil
        guard let name = music.assetName else {
            stopMusic()
            return
        }
        guard let data = NSDataAsset(name: name)?.data else {
            print("[GalleryMemoryPlayer] music asset unavailable: \(name)")
            return
        }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default)
            try session.setActive(true)
            ownsAudioSession = true
            let player = try AVAudioPlayer(data: data)
            player.numberOfLoops = -1
            player.volume = 0
            player.prepareToPlay()
            if isPlaying {
                guard player.play() else { throw CocoaError(.fileReadUnknown) }
                player.setVolume(0.55, fadeDuration: 0.8)
            } else {
                player.volume = 0.55
            }
            audioPlayer = player
        } catch {
            print("[GalleryMemoryPlayer] music playback failed: \(error)")
            stopMusic()
        }
    }

    private func stopMusic() {
        audioPlayer?.stop()
        audioPlayer = nil
        if ownsAudioSession {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            ownsAudioSession = false
        }
    }
}

enum GalleryMemoryMovie {
    private static let width = 1080
    private static let height = 2340
    private static let framesPerSlide = 48
    private static let framesPerSecond: Int32 = 16

    static func prepare(_ data: Data) async throws -> Data {
        try await Task.detached(priority: .utility) {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 2340
                  ] as CFDictionary),
                  let jpeg = UIImage(cgImage: thumbnail).jpegData(compressionQuality: 0.9) else {
                throw PhotoProcessingError.unsupportedImage
            }
            return jpeg
        }.value
    }

    static func make(images: [Data], title: String, date: Date, music: GalleryMemoryMusic, displaySize: CGSize,
                     progress: @escaping @MainActor (Double) -> Void) async throws -> URL {
        guard !images.isEmpty else {
            throw PhotoProcessingError.unsupportedImage
        }
        let silentURL = FileManager.default.temporaryDirectory.appendingPathComponent("memory-\(UUID()).mp4")
        let outputURL = FileManager.default.temporaryDirectory.appendingPathComponent("memory-\(UUID()).mp4")
        defer { try? FileManager.default.removeItem(at: silentURL) }
        let writer = try AVAssetWriter(outputURL: silentURL, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 8_000_000]
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height
        ])
        guard writer.canAdd(input) else { throw CocoaError(.fileWriteUnknown) }
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: .zero)
        do {
            for (index, data) in images.enumerated() {
            guard let image = UIImage(data: data)?.cgImage else { throw PhotoProcessingError.unsupportedImage }
            let next = index + 1 < images.count ? UIImage(data: images[index + 1])?.cgImage : nil
                for frameIndex in 0..<framesPerSlide {
                    while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(10)) }
                    try Task.checkCancellation()
                let transition = max(0, CGFloat(frameIndex - 36) / 12)
                let appended = autoreleasepool {
                    guard let buffer = frame(image, next: next, transition: transition,
                                             title: index == 0 ? title : nil, date: date,
                                             displaySize: displaySize) else {
                        return false
                    }
                    return adaptor.append(buffer, withPresentationTime: CMTime(
                        value: Int64(index * framesPerSlide + frameIndex), timescale: framesPerSecond))
                }
                guard appended else {
                        throw writer.error ?? CocoaError(.fileWriteUnknown)
                    }
                if frameIndex.isMultiple(of: 8) {
                    await progress(0.1 + 0.8 * Double(index * framesPerSlide + frameIndex) /
                                   Double(images.count * framesPerSlide))
                }
                }
                await Task.yield()
            }
            input.markAsFinished()
        await progress(0.9)
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                writer.finishWriting {
                    if writer.status == .completed { continuation.resume() }
                    else { continuation.resume(throwing: writer.error ?? CocoaError(.fileWriteUnknown)) }
                }
            }
            try Task.checkCancellation()
            if music == .none {
                try FileManager.default.moveItem(at: silentURL, to: outputURL)
                return outputURL
            }
            let finishedURL = try await addMusic(to: silentURL, output: outputURL, music: music)
            try Task.checkCancellation()
            return finishedURL
        } catch {
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: outputURL)
            if Task.isCancelled { throw CancellationError() }
            throw error
        }
    }

    private static func frame(_ image: CGImage, next: CGImage?, transition: CGFloat,
                              title: String?, date: Date, displaySize: CGSize) -> CVPixelBuffer? {
        var pixelBuffer: CVPixelBuffer?
        let attributes: [CFString: Any] = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true
        ]
        guard CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA,
                                  attributes as CFDictionary, &pixelBuffer) == kCVReturnSuccess,
              let pixelBuffer else { return nil }
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
        guard let context = CGContext(data: CVPixelBufferGetBaseAddress(pixelBuffer), width: width, height: height,
                                      bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer),
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue |
                                                  CGImageAlphaInfo.premultipliedFirst.rawValue) else { return nil }

        func draw(_ source: CGImage, alpha: CGFloat) {
            let imageWidth = CGFloat(source.width)
            let imageHeight = CGFloat(source.height)
            let fillScale = max(CGFloat(width) / imageWidth, CGFloat(height) / imageHeight)
            context.saveGState()
            context.setAlpha(alpha)
            let size = CGSize(width: imageWidth * fillScale, height: imageHeight * fillScale)
            context.draw(source, in: CGRect(x: (CGFloat(width) - size.width) / 2,
                                            y: (CGFloat(height) - size.height) / 2,
                                            width: size.width, height: size.height))
            context.restoreGState()
        }

        context.setFillColor(UIColor.black.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        draw(image, alpha: 1)
        if let next, transition > 0 { draw(next, alpha: min(transition, 1)) }
        if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                     colors: [UIColor.clear.cgColor,
                                              UIColor.black.withAlphaComponent(0.5).cgColor] as CFArray,
                                     locations: [0, 1]) {
            context.drawLinearGradient(gradient, start: CGPoint(x: 0, y: height),
                                       end: .zero, options: [])
        }
        if let title {
            let scale = CGFloat(height) / max(displaySize.height, 1)
            let titleFont = UIFont.systemFont(ofSize: 32, weight: .bold)
            let dateFont = UIFont.preferredFont(forTextStyle: .title3)
            func drawText(_ text: String, font: UIFont, baseline: CGFloat) {
                let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
                    .font: font,
                    .foregroundColor: UIColor.white
                ]))
                let bounds = CTLineGetBoundsWithOptions(line, [])
                context.textPosition = CGPoint(x: (CGFloat(width) - bounds.width) / 2, y: baseline)
                CTLineDraw(line, context)
            }
            drawText(title, font: UIFont.systemFont(ofSize: titleFont.pointSize * scale, weight: .bold),
                     baseline: (200 + dateFont.lineHeight - titleFont.descender) * scale)
            drawText(date.formatted(.dateTime.year().month().day().locale(Locale(identifier: "ko_KR"))),
                     font: UIFont.systemFont(ofSize: dateFont.pointSize * scale),
                     baseline: (200 - dateFont.descender) * scale)
        }
        return pixelBuffer
    }

    private static func addMusic(to silentURL: URL, output: URL, music: GalleryMemoryMusic) async throws -> URL {
        guard let name = music.assetName, let music = NSDataAsset(name: name)?.data else {
            throw CocoaError(.fileReadNoSuchFile)
        }
        let musicURL = FileManager.default.temporaryDirectory.appendingPathComponent("memory-bgm-\(UUID()).mp3")
        try music.write(to: musicURL, options: .atomic)
        defer { try? FileManager.default.removeItem(at: musicURL) }
        let video = AVURLAsset(url: silentURL)
        let audio = AVURLAsset(url: musicURL)
        guard let videoTrack = try await video.loadTracks(withMediaType: .video).first,
              let audioTrack = try await audio.loadTracks(withMediaType: .audio).first else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let composition = AVMutableComposition()
        guard let videoLane = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              let audioLane = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let videoDuration = try await video.load(.duration)
        try videoLane.insertTimeRange(CMTimeRange(start: .zero, duration: videoDuration), of: videoTrack, at: .zero)
        let musicDuration = try await audio.load(.duration)
        guard musicDuration.seconds > 0 else { throw CocoaError(.fileReadCorruptFile) }
        var position = CMTime.zero
        while position < videoDuration {
            let remaining = CMTimeSubtract(videoDuration, position)
            let segment = CMTimeMinimum(remaining, musicDuration)
            try audioLane.insertTimeRange(CMTimeRange(start: .zero, duration: segment), of: audioTrack, at: position)
            position = CMTimeAdd(position, segment)
        }
        guard let exporter = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality) else {
            throw CocoaError(.fileWriteUnknown)
        }
        exporter.outputURL = output
        exporter.outputFileType = .mp4
        let mix = AVMutableAudioMix()
        let musicParameters = AVMutableAudioMixInputParameters(track: audioLane)
        musicParameters.setVolume(0.55, at: .zero)
        mix.inputParameters = [musicParameters]
        exporter.audioMix = mix
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                exporter.exportAsynchronously {
                    if exporter.status == .completed { continuation.resume() }
                    else { continuation.resume(throwing: exporter.error ?? CocoaError(.fileWriteUnknown)) }
                }
            }
        } onCancel: {
            exporter.cancelExport()
        }
        try Task.checkCancellation()
        return output
    }
}
