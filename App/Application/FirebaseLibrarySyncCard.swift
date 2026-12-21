import AVFoundation
import SwiftUI
import TanosiCore
import FirebaseAuth

@MainActor struct FirebaseLibrarySyncCard: View {
    @ObservedObject var sync: FirebaseLibrarySync

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // #417: Android "클라우드 기록"처럼 짧게. 암호화·보관 방식의 자세한 내용은 개인정보 처리방침에 있다.
            Text("기록을 암호화해 클라우드에 저장해요.")
                .font(.system(size: 14))
                .fixedSize(horizontal: false, vertical: true)
            Text("앱을 지우거나 기기를 바꾸면 기록을 되찾지 못할 수 있어요.")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if sync.enabled {
                HStack {
                    Button("지금 동기화") { sync.requestSync() }
                        .buttonStyle(AndroidSettingsButtonStyle())
                    Button("동기화 중지") { sync.stop() }
                        .buttonStyle(AndroidSettingsButtonStyle())
                }
            } else {
                Button("내용에 동의하고 클라우드 저장 시작") { sync.start() }
                    .buttonStyle(AndroidSettingsButtonStyle())
            }
            Text(sync.status)
                .font(.system(size: 13))
                .accessibilityIdentifier("firebase-library-sync-status")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
