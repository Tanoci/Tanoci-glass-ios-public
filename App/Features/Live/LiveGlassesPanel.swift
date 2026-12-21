import AVFoundation
import CoreBluetooth
import FirebaseAuth
import SwiftUI
import TanosiCore

private struct NearbyBluetoothDevice: Identifiable {
    let id: UUID
    let name: String
    let rssi: Int
}

private final class NearbyBluetoothScanner: NSObject, ObservableObject, CBCentralManagerDelegate {
    @Published private(set) var devices: [NearbyBluetoothDevice] = []
    @Published private(set) var isScanning = false
    private var central: CBCentralManager?
    private var wantsScan = false
    private var scanTicket = UUID()

    func start() {
        devices = []
        wantsScan = true
        scanTicket = UUID()
        let ticket = scanTicket
        DispatchQueue.main.asyncAfter(deadline: .now() + 12) { [weak self] in
            if self?.scanTicket == ticket { self?.stop() }
        }
        if central == nil {
            central = CBCentralManager(delegate: self, queue: .main,
                options: [CBCentralManagerOptionShowPowerAlertKey: false])
        }
        if central?.state == .poweredOn { scan() }
    }

    func stop() {
        wantsScan = false
        scanTicket = UUID()
        central?.stopScan()
        isScanning = false
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        if central.state == .poweredOn, wantsScan { scan() }
        else if central.state != .poweredOn { isScanning = false }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let name = ((advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != "이름 없는 기기", name.lowercased() != "unknown",
              (advertisementData[CBAdvertisementDataIsConnectable] as? Bool) != false,
              (-85 ... -1).contains(RSSI.intValue) else { return }
        let device = NearbyBluetoothDevice(id: peripheral.identifier, name: String(name.prefix(80)), rssi: RSSI.intValue)
        if let index = devices.firstIndex(where: { $0.id == device.id }) { devices[index] = device }
        else if devices.count < 30 { devices.append(device) }
        devices.sort { $0.rssi > $1.rssi }
        assert(Set(devices.map(\.id)).count == devices.count)
    }

    private func scan() {
        central?.stopScan()
        central?.scanForPeripherals(withServices: nil)
        isScanning = true
    }
}

private struct SavedGlasses: Codable, Identifiable {
    let id: UUID
    var advertisedName: String
    var nickname: String?

    var name: String { nickname ?? advertisedName }

    private static let legacyKey = "tanosi.saved-glasses.v1"
    private static func key(for userID: String) -> String { "tanosi.saved-glasses.v2.\(userID)" }
    static func load(userID: String?, legacyOwnerID: String?) -> [Self] {
        guard let userID else { return [] }
        let defaults = UserDefaults.standard
        let data = defaults.data(forKey: key(for: userID))
            ?? (legacyOwnerID == userID ? defaults.data(forKey: legacyKey) : nil)
        guard let data else { return [] }
        return (try? JSONDecoder().decode([Self].self, from: data)) ?? []
    }
    static func save(_ devices: [Self], userID: String?) {
        guard let userID else { return }
        guard let data = try? JSONEncoder().encode(devices) else { return }
        UserDefaults.standard.set(data, forKey: key(for: userID))
    }
}

@MainActor struct GlassesConnectionSheet: View {
    @ObservedObject var model: AppModel
    var startsGuide = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var saved: [SavedGlasses] = []
    @State private var accountID: String?
    @State private var authHandle: AuthStateDidChangeListenerHandle?
    @State private var pendingSaveID: UUID?
    @State private var renamingID: UUID?
    @State private var deletingID: UUID?
    @State private var showingDeleteConfirmation = false
    @State private var nickname = ""
    @State private var pendingAction: ConnectionAction?
    @State private var requestedSwitchAction: ConnectionAction?
    @State private var showingSwitchInstructions = false
    @State private var showingDeviceList = false
    @State private var connectionGuideStep: Int?
    @State private var audioRoute = AudioRouteStatus.current
    /// #432 이어폰 모드: 안경 기능은 그대로, 통역·대화 소리만 블루투스 이어폰으로.
    @State private var earphoneMode = EarphoneOutputPreference.isEnabled()
    @AppStorage(GlassesBatteryNotifications.routeAlertKey) private var chargingRouteAlert = true
    /// #419 안경 버튼 되돌리기: 사진 확인 중 / 남은 사진 안내 / 초기화 확인 / 결과 안내.
    @State private var restoreChecking = false
    @State private var restorePending: AppModel.GlassesMediaPending?
    @State private var showingRestoreConfirm = false
    @State private var restoreNotice: (title: String, message: String)?
    @StateObject private var bluetoothScanner = NearbyBluetoothScanner()
    private let listBoxColor = Color(red: 0.985, green: 0.985, blue: 0.99)

    private enum ConnectionAction: Equatable { case search, saved(UUID), discovered(UUID), nearby(UUID) }
    private var connectedID: UUID? {
        model.live.phase == .connected ? model.live.selected?.id : nil
    }
    /// #414: 데이터·소리·마이크가 모두 붙었을 때만 "연결됨"이라고 쓴다. 화면 구성은 데이터 연결(`connectedID`) 기준 그대로다.
    private var fullyConnected: Bool { model.live.display == .connected }
    private var heroName: String {
        if let connectedID {
            return saved.first(where: { $0.id == connectedID })?.name ?? model.live.selected?.name ?? "연결됨"
        }
        return "안경 연결 없음"
    }
    private var otherDevices: [NearbyGlasses] {
        model.live.discoveries.filter { device in !saved.contains(where: { $0.id == device.id }) }
    }
    private var generalDevices: [NearbyBluetoothDevice] {
        bluetoothScanner.devices.filter { device in
            !saved.contains(where: { $0.id == device.id }) &&
            !model.live.discoveries.contains(where: { $0.id == device.id })
        }
    }

    private var connectionScreen: some View {
        NavigationStack {
            Group {
            if connectedID != nil && !showingDeviceList {
                ViewThatFits(in: .vertical) {
                    connectedScreen
                    ScrollView { connectedScreen }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .background(TanosiTheme.background.ignoresSafeArea())
            } else {
            VStack(spacing: 0) {
                hero
                if model.live.bluetooth == .poweredOff {
                    VStack(spacing: 12) {
                        Image(systemName: "antenna.radiowaves.left.and.right")
                            .font(.system(size: 32))
                        Text("iPhone 설정에서 Bluetooth를 켜 주세요")
                            .font(.body)
                            .multilineTextAlignment(.center)
                    }
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                List {
                if pendingAction != nil && connectedID != nil {
                    Section {
                        Text("다른 안경을 연결하려면 현재 안경의 전원을 끈 뒤 연결 상태를 확인해 주세요.")
                            .font(.footnote).foregroundStyle(.secondary)
                        Button("연결 상태 확인") { model.checkGlassesConnection() }
                    }
                    .listRowBackground(listBoxColor)
                }

                Section {
                    if saved.isEmpty {
                        Text("연결한 안경이 없어요").foregroundStyle(.secondary)
                        Text("안경 전원을 켠 뒤 아래 ‘다른 기기’에서 M08I처럼 표시된 안경 모델명을 눌러 연결하세요.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    if let connectedID, !saved.contains(where: { $0.id == connectedID }), accountID != nil {
                        Button("현재 연결된 안경을 나의 기기에 추가") {
                            pendingSaveID = connectedID
                            rememberConnected()
                        }
                    }
                    ForEach(saved) { device in
                        HStack(spacing: 12) {
                            Button {
                                guard connectedID != device.id else { return }
                                begin(.saved(device.id))
                            } label: {
                                deviceLabel(name: device.name, detail: deviceDetail(device.id), connected: connectedID == device.id)
                            }
                            .buttonStyle(.plain)
                            .modifier(FeatureGuideTarget(route: .home, step: "glassesSelect"))
                            Spacer(minLength: 0)
                            Menu {
                                Button {
                                    nickname = device.name
                                    renamingID = device.id
                                } label: {
                                    Label("기기 이름 변경", systemImage: "pencil")
                                }
                                Button(role: .destructive) {
                                    deletingID = device.id
                                    showingDeleteConfirmation = true
                                } label: {
                                    Label("기기 삭제", systemImage: "trash")
                                }
                            } label: {
                                Image(systemName: "info.circle")
                                    .font(.title3).frame(width: 44, height: 44)
                            }
                            .accessibilityLabel("\(device.name) 관리")
                        }
                        .accessibilityIdentifier("saved-glasses-\(device.id.uuidString)")
                    }
                } header: {
                    Text("나의 기기")
                }
                .listRowBackground(listBoxColor)

                Section {
                    ForEach(otherDevices) { device in
                        Button { begin(.discovered(device.id)) } label: {
                            deviceLabel(name: device.name,
                                        detail: "연결 가능 · 기기 ID \(device.id.uuidString.suffix(6)) · 신호 \(signalLabel(device.rssi))",
                                        connected: false, emphasized: true)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("glasses-\(device.id.uuidString)")
                        .modifier(FeatureGuideTarget(route: .home, step: "glassesSelect"))
                    }
                    ForEach(generalDevices) { device in
                        Button {
                            guard SupportedGlassesModel.matches(device.name) else { return }
                            if connectedID == device.id {
                                pendingSaveID = device.id
                                rememberConnected()
                            } else {
                                begin(.nearby(device.id))
                            }
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: SupportedGlassesModel.matches(device.name)
                                      ? "eyeglasses" : "antenna.radiowaves.left.and.right")
                                    .frame(width: 28)
                                    .foregroundStyle(SupportedGlassesModel.matches(device.name) ? Color.blue : Color.secondary)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(device.name)
                                        .fontWeight(SupportedGlassesModel.matches(device.name) ? .semibold : .regular)
                                    Text(SupportedGlassesModel.matches(device.name)
                                         ? "안경 감지됨 · 탭하여 연결"
                                         : "Bluetooth 기기 · 안경 연결 미지원")
                                        .font(.footnote).foregroundStyle(.secondary)
                                }
                            }
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(!SupportedGlassesModel.matches(device.name))
                        .accessibilityIdentifier("nearby-glasses-\(device.id.uuidString)")
                        .modifier(FeatureGuideTarget(route: .home, step: "glassesSelect",
                                                     active: SupportedGlassesModel.matches(device.name)))
                    }
                    if otherDevices.isEmpty && generalDevices.isEmpty {
                        Text(bluetoothScanner.isScanning || model.live.phase == .scanning
                             ? "주변 기기를 찾는 중…" : "검색된 기기가 없어요")
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    HStack {
                        Text("다른 기기")
                        if bluetoothScanner.isScanning || model.live.phase == .scanning { ProgressView().controlSize(.small) }
                    }
                } footer: {
                    Text("안경이 보이지 않으면 전원을 확인하고 왼쪽 위 새로고침을 눌러 주세요. 회색 기기는 안경 연결을 지원하지 않아요.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .listRowBackground(listBoxColor)

                if connectedID != nil {
                    Button("연결 화면으로 돌아가기") { showingDeviceList = false }
                        .font(.subheadline.bold())
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: 8, leading: 20, bottom: 8, trailing: 20))
                        .accessibilityIdentifier("return-to-connected-glasses")
                }

                }
                .listStyle(.insetGrouped)
                .scrollContentBackground(.hidden)
                }
            }
            .background(Color.white)
            }
            }
            .preferredColorScheme(.light)
            .navigationTitle(connectedID != nil && !showingDeviceList ? "TANOCI" : "안경")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    if connectedID != nil && !showingDeviceList {
                        Text("TANOCI")
                            .font(.system(size: 24, weight: .bold))
                            .foregroundStyle(TanosiTheme.text)
                    }
                }
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        if connectedID != nil && !showingDeviceList { model.refreshGlasses() }
                        else { refreshDevices() }
                    } label: { Image(systemName: "arrow.clockwise") }
                        .foregroundStyle(connectedID != nil && !showingDeviceList ? TanosiTheme.muted : .primary)
                        .accessibilityLabel("안경 새로고침")
                        .accessibilityIdentifier("scan-glasses")
                }
                ToolbarItem(placement: .topBarTrailing) { Button("완료") { dismiss() } }
            }
        }
    }

    var body: some View {
        connectionScreen
        .overlayPreferenceValue(FeatureGuideTargetKey.self) { anchors in
            if let connectionGuideStep {
                GeometryReader { geometry in
                    let anchor = anchors["home.glassesSelect"]
                    connectionGuideOverlay(step: connectionGuideStep,
                                           focus: connectionGuideStep == 0 ? nil : anchor.map { geometry[$0.anchor] },
                                           shape: anchor?.shape ?? .rounded(16))
                }
                .ignoresSafeArea()
            }
        }
        .onAppear {
            if startsGuide || FeatureGuideSession.connectionGuideRequested {
                connectionGuideStep = 0
                FeatureGuideSession.connectionGuideRequested = false
            }
            accountID = Auth.auth().currentUser?.uid
            saved = SavedGlasses.load(userID: accountID,
                legacyOwnerID: PhoneUserProfileStore.shared.registeredDeviceDataOwnerID)
            audioRoute = .current
            model.restoreGlassesConnection()
            bluetoothScanner.start()
            model.searchGlasses()
            authHandle = Auth.auth().addStateDidChangeListener { _, user in
                Task { @MainActor in
                    guard accountID != user?.uid else { return }
                    accountID = user?.uid
                    pendingAction = nil; requestedSwitchAction = nil; showingSwitchInstructions = false
                    pendingSaveID = nil; renamingID = nil
                    saved = SavedGlasses.load(userID: accountID,
                        legacyOwnerID: PhoneUserProfileStore.shared.registeredDeviceDataOwnerID)
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: FeatureGuideSession.changed)) { _ in
            if FeatureGuideSession.connectionGuideRequested {
                connectionGuideStep = 0
                FeatureGuideSession.connectionGuideRequested = false
            }
        }
        .onDisappear {
            FeatureGuideSession.connectionGuideRequested = false
            bluetoothScanner.stop()
            if let authHandle { Auth.auth().removeStateDidChangeListener(authHandle) }
            authHandle = nil
        }
        .onChange(of: model.live.phase) { _, phase in
            if phase == .connected {
                rememberConnected()
                showingDeviceList = false
            }
            if let action = pendingAction, connectedID == nil,
               [.selecting, .suspended].contains(phase) {
                pendingAction = nil
                perform(action)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .featureGuideTargetTapped)) { notification in
            guard let tap = notification.object as? FeatureGuideTap, tap.route == .home else { return }
            if connectionGuideStep == 1 && tap.step == "glassesSelect" { connectionGuideStep = nil }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)) { _ in
            audioRoute = .current
        }
        .alert("다른 안경 연결", isPresented: $showingSwitchInstructions) {
            Button("연결 시도") {
                guard let action = requestedSwitchAction else { return }
                requestedSwitchAction = nil
                beginSwitch(action)
            }
            Button("취소", role: .cancel) { requestedSwitchAction = nil }
        } message: {
            Text("현재 안경의 전원을 끄고, 연결하려는 안경의 전원을 켜서 검색 가능한 상태로 두세요. 현재 Bluetooth 연결이 끊기면 선택한 안경 연결을 시도합니다.")
        }
        .alert("가져오지 않은 사진·영상이 있어요", isPresented: Binding(
            get: { restorePending != nil }, set: { if !$0 { restorePending = nil } }
        )) {
            Button("먼저 가져오기") {
                restorePending = nil
                dismiss()
                model.onImportGlassesMedia?()
            }
            Button("가져오지 않고 되돌리기", role: .destructive) {
                restorePending = nil
                showingRestoreConfirm = true
            }
            Button("취소", role: .cancel) { restorePending = nil }
        } message: {
            Text(restorePendingMessage)
        }
        .alert("안경 버튼 되돌리기", isPresented: $showingRestoreConfirm) {
            Button("되돌리기", role: .destructive) { runButtonRestore() }
            Button("취소", role: .cancel) {}
        } message: {
            Text("안경을 처음 상태로 되돌려 왼쪽 버튼을 타노시 AI로 돌려놔요. 앱의 기록과 가져온 사진은 그대로예요. 끝나면 안경을 다시 연결해야 해요.")
        }
        .alert(restoreNotice?.title ?? "", isPresented: Binding(
            get: { restoreNotice != nil }, set: { if !$0 { restoreNotice = nil } }
        )) {
            Button("확인", role: .cancel) { restoreNotice = nil }
        } message: {
            Text(restoreNotice?.message ?? "")
        }
        .alert("기기 삭제", isPresented: $showingDeleteConfirmation) {
            Button("삭제", role: .destructive) { deleteDevice() }
            Button("취소", role: .cancel) { deletingID = nil }
        } message: {
            Text("이 기기를 앱의 나의 기기 목록에서 삭제할까요? Bluetooth 페어링과 현재 연결은 유지됩니다.")
        }
        .alert("기기 이름 변경", isPresented: Binding(
            get: { renamingID != nil }, set: { if !$0 { renamingID = nil } }
        )) {
            TextField("이름", text: $nickname)
            Button("저장") { renameDevice() }
            Button("취소", role: .cancel) { renamingID = nil }
        } message: {
            Text("이 이름은 이 앱의 기기 목록에만 표시됩니다.")
        }
    }

    private func connectionGuideOverlay(step: Int, focus: CGRect?, shape: TutorialTargetShape) -> some View {
        ZStack {
            TutorialScrim(target: focus, targetShape: shape)
                .fill(.black.opacity(0.9), style: FillStyle(eoFill: true))
                .contentShape(TutorialScrim(target: focus, targetShape: shape), eoFill: true)
                .ignoresSafeArea()
            if let focus {
                switch shape {
                case .circle:
                    Circle().strokeBorder(.white, lineWidth: 2)
                        .frame(width: focus.width, height: focus.height)
                        .position(x: focus.midX, y: focus.midY)
                        .allowsHitTesting(false)
                case .rounded(let radius):
                    RoundedRectangle(cornerRadius: radius).strokeBorder(.white, lineWidth: 2)
                        .frame(width: focus.width, height: focus.height)
                        .position(x: focus.midX, y: focus.midY)
                        .allowsHitTesting(false)
                }
            }
            VStack(spacing: 14) {
                Spacer()
                emphasizedGuideText([
                    "화면 위에서 Bluetooth와 안경 연결 상태를 확인하세요. Bluetooth가 켜져 있어도 안경이 연결되지 않았다면 아래 목록에서 선택해야 해요.",
                    "처음 연결할 때는 ‘다른 기기’에서 M08I처럼 표시된 안경 모델명을 눌러 연결하세요. 이전에 연결한 안경은 ‘나의 기기’에서 다시 선택할 수 있어요."
                ][step], terms: [
                    ["Bluetooth", "안경 연결 상태"],
                    ["다른 기기", "M08I", "안경 모델명", "나의 기기"]
                ][step])
                .font(.title3)
                .foregroundStyle(.white.opacity(0.76))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                if step == 1 {
                    Text("안경이 여러 대 보이면 한 대씩 연결해 주세요.")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.7))
                        .multilineTextAlignment(.center)
                }
                if step == 0 {
                    Spacer()
                    Button("계속하기") { connectionGuideStep = 1 }
                        .font(.headline)
                        .foregroundStyle(.black)
                        .frame(maxWidth: .infinity, minHeight: 58)
                        .background(.white, in: RoundedRectangle(cornerRadius: 16))
                } else {
                    if focus != nil {
                        emphasizedGuideText("밝게 표시된 버튼을 직접 눌러 보세요.", terms: ["밝게 표시된 버튼"])
                            .font(.subheadline)
                            .foregroundStyle(.white.opacity(0.7))
                    }
                    Button("가이드 마치기") { connectionGuideStep = nil }
                    .font(.headline)
                    .foregroundStyle(.white)
                    .frame(minWidth: 44, minHeight: 44)
                    Spacer()
                }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 48)
            .overlay(alignment: .topTrailing) {
                Button("건너뛰기") { connectionGuideStep = nil }
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.7))
                    .frame(minWidth: 44, minHeight: 44)
                    .padding(24)
            }
        }
        .accessibilityIdentifier("glasses-connection-guide")
    }

    private var connectedScreen: some View {
        VStack(spacing: 12) {
            VStack(spacing: 10) {
                Image("walkon_glasses_front")
                    .resizable()
                    .scaledToFit()
                    .padding(.horizontal, 2)
                    .frame(height: 145)
                    .accessibilityLabel("TANOCI 스마트 안경")
                HStack(spacing: 7) {
                    Circle().fill(fullyConnected ? TanosiTheme.highlight : TanosiTheme.muted).frame(width: 7, height: 7)
                    Text(fullyConnected ? "연결됨" : "연결 확인 중").font(.system(size: 12, weight: .semibold))
                }
                .foregroundStyle(fullyConnected ? TanosiTheme.highlight : TanosiTheme.muted)
                .padding(.vertical, 4)
                Text(heroName)
                    .font(.system(size: 32, weight: .bold))
                    .foregroundStyle(TanosiTheme.text)
                    .multilineTextAlignment(.center)
                Text("안경 카메라와 마이크를 앱 기능에서 사용할 수 있어요")
                    .font(.system(size: 15))
                    .foregroundStyle(TanosiTheme.muted)
                    .multilineTextAlignment(.center)
            }
            .padding(.top, 8)
            connectedContent
            if !saved.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Label("나의 기기", systemImage: "eyeglasses")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(TanosiTheme.muted)
                    VStack(spacing: 0) {
                        ForEach(saved) { device in
                            HStack(spacing: 12) {
                                Button {
                                    guard connectedID != device.id else { return }
                                    begin(.saved(device.id))
                                } label: {
                                    deviceLabel(name: device.name, detail: deviceDetail(device.id), connected: connectedID == device.id)
                                }
                                .buttonStyle(.plain)
                                .modifier(FeatureGuideTarget(route: .home, step: "glassesSelect"))
                                Spacer(minLength: 0)
                                Menu {
                                    Button {
                                        nickname = device.name
                                        renamingID = device.id
                                    } label: {
                                        Label("기기 이름 변경", systemImage: "pencil")
                                    }
                                    Button(role: .destructive) {
                                        deletingID = device.id
                                        showingDeleteConfirmation = true
                                    } label: {
                                        Label("기기 삭제", systemImage: "trash")
                                    }
                                } label: {
                                    Image(systemName: "info.circle")
                                        .font(.title3).frame(width: 44, height: 44)
                                }
                                .accessibilityLabel("\(device.name) 관리")
                            }
                            .padding(.vertical, 13)
                            .accessibilityIdentifier("connected-saved-glasses-\(device.id.uuidString)")
                            if device.id != saved.last?.id { Divider() }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(listBoxColor, in: RoundedRectangle(cornerRadius: 20))
                }
            }
            Button("다른 안경 연결") { showingDeviceList = true }
                .font(.subheadline.bold())
                .frame(minHeight: 44)
                .padding(.top, 52)
            buttonRestoreSection
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 16)
    }

    /// #419: 왼쪽 버튼에 시리가 뜰 때 안경을 처음 상태로 되돌린다. 먼저 가져오지 않은 사진·영상을 확인한다.
    private var buttonRestoreSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                Task { await beginButtonRestore() }
            } label: {
                HStack {
                    Text(restoreChecking ? "안경 사진·영상 확인 중…" : "안경 버튼 되돌리기")
                    Spacer(minLength: 0)
                    if restoreChecking { ProgressView() }
                }
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(TanosiTheme.text)
                .padding(.horizontal, 16)
                .frame(minHeight: 50)
                .background(listBoxColor, in: RoundedRectangle(cornerRadius: 16))
            }
            .buttonStyle(.plain)
            .disabled(restoreChecking || !fullyConnected)
            .accessibilityIdentifier("glasses-button-restore")
            Text("왼쪽 버튼을 눌렀을 때 시리가 뜨면 사용해요.")
                .font(.system(size: 12))
                .foregroundStyle(TanosiTheme.muted)
                .padding(.horizontal, 4)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 12)
    }

    private func beginButtonRestore() async {
        restoreChecking = true
        let pending = await model.glassesMediaPendingImport()
        restoreChecking = false
        if pending == .nothing { showingRestoreConfirm = true } else { restorePending = pending }
    }

    private func runButtonRestore() {
        switch model.restoreGlassesButton() {
        case .sent:
            restoreNotice = ("안경을 처음 상태로 되돌렸어요",
                             "1. iPhone 설정 > Bluetooth에서 안경을 ‘이 기기 지우기’ 해 주세요.\n2. 앱에서 안경을 다시 연결해 주세요.\n3. 안경 소리를 연결한 뒤 왼쪽 버튼으로 확인해 주세요.")
        case .busy:
            restoreNotice = ("지금은 되돌릴 수 없어요", "촬영·녹화·전송이나 대화가 끝난 뒤 다시 시도해 주세요.")
        case .notConnected:
            restoreNotice = ("안경이 연결되어 있지 않아요", "안경을 연결한 뒤 다시 시도해 주세요.")
        }
    }

    private var restorePendingMessage: String {
        if case .found(let photos, let videos)? = restorePending {
            return "안경에 가져오지 않은 사진 \(photos)장 · 영상 \(videos)개가 있을 수 있어요. 되돌리면 지워질 수 있으니 먼저 가져와 주세요."
        }
        return "안경의 사진·영상을 확인하지 못했어요. 가져오지 않은 사진·영상이 있다면 먼저 가져와 주세요."
    }

    private var connectedContent: some View {
        VStack(spacing: 18) {
            HStack(spacing: 14) {
                metricCard(title: "배터리", symbol: "battery.100percent") {
                    if let info = model.live.information {
                        ZStack {
                            Circle().stroke(TanosiTheme.outline, lineWidth: 10)
                            Circle().trim(from: 0, to: CGFloat(info.batteryPercent) / 100)
                                .stroke(TanosiTheme.highlight, style: StrokeStyle(lineWidth: 10, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                            Text("\(info.batteryPercent)%")
                                .font(.system(size: 21, weight: .semibold))
                                .foregroundStyle(TanosiTheme.text)
                        }
                        .frame(width: 92, height: 92)
                        .frame(maxWidth: .infinity)
                        Text(info.charging ? "충전 중" : "배터리 상태 양호")
                            .font(.system(size: 12))
                            .foregroundStyle(TanosiTheme.muted)
                            .frame(maxWidth: .infinity)
                    } else {
                        ProgressView().tint(TanosiTheme.primary).frame(maxWidth: .infinity, minHeight: 92)
                        Text(model.live.readState == .failed ? "정보 확인 필요" : "배터리 확인 중")
                            .font(.system(size: 12))
                            .foregroundStyle(TanosiTheme.muted)
                            .frame(maxWidth: .infinity)
                    }
                }
                metricCard(title: "스피커", symbol: "speaker.wave.2.fill") {
                    ZStack {
                        Circle().fill(audioRoute.isBluetooth ? TanosiTheme.primarySoft : TanosiTheme.surfaceVariant)
                            .frame(width: 92, height: 92)
                        TranslationRoutePicker().frame(width: 48, height: 48)
                    }
                    .frame(maxWidth: .infinity)
                    Text(audioRoute.name)
                        .font(.system(size: 12))
                        .lineLimit(1)
                        .foregroundStyle(audioRoute.isBluetooth ? TanosiTheme.primary : TanosiTheme.muted)
                        .frame(maxWidth: .infinity)
                }
            }
            earphoneModeCard
            chargingRouteAlertCard
            if model.live.readState == .failed {
                Text("안경 정보를 읽지 못했습니다. 연결은 유지되므로 다시 시도해 주세요.")
                    .font(.footnote)
                    .foregroundStyle(TanosiTheme.muted)
            }
        }
        .onAppear { if model.live.information == nil { model.refreshGlasses() } }
    }

    /// #432: 안경 연결 화면의 "이어폰 모드로 사용" 스위치. 다음에 시작하는 통역·대화부터 적용한다.
    private var earphoneModeCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle(isOn: Binding(get: { earphoneMode }, set: { value in
                earphoneMode = value
                EarphoneOutputPreference.setEnabled(value)
                // iOS는 앱이 블루투스 출력을 직접 바꾸지 못하므로, 켜고 끄는 순간 출력 선택 창을 바로 띄운다.
                // 켜면 이어폰, 끄면 안경을 고르게 하고, 이미 맞는 출력이면 띄우지 않는다.
                audioRoute = .current
                let onGlasses = audioRoute.isBluetooth && !audioRoute.isEarphone
                if value ? !audioRoute.isEarphone : !onGlasses {
                    TranslationRoutePickerPresenter.present { audioRoute = .current }
                }
            })) {
                Label {
                    Text("이어폰 모드")
                        .foregroundStyle(TanosiTheme.text)
                } icon: {
                    Image(systemName: "earbuds")
                        .foregroundStyle(TanosiTheme.primary)
                }
                .font(.system(size: 15, weight: .semibold))
            }
            .tint(TanosiTheme.primary)
            .accessibilityIdentifier("glasses-earphone-mode")
            if earphoneMode && !audioRoute.isEarphone {
                Text("스피커 버튼에서 이어폰을 선택하세요")
                    .font(.system(size: 12))
                    .foregroundStyle(TanosiTheme.highlight)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// #434: 충전기에 꽂으면 안경이 저절로 켜져 전화가 안경으로 갈 수 있다. 켜 두면 충전 중 출력이 안경일 때 알린다.
    private var chargingRouteAlertCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle(isOn: $chargingRouteAlert) {
                Label {
                    Text("충전 중 출력 알림")
                        .foregroundStyle(TanosiTheme.text)
                } icon: {
                    Image(systemName: "powerplug")
                        .foregroundStyle(TanosiTheme.primary)
                }
                .font(.system(size: 15, weight: .semibold))
            }
            .tint(TanosiTheme.primary)
            .accessibilityIdentifier("glasses-charging-route-alert")
        }
    }

    private func metricCard<Content: View>(title: String, symbol: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(title, systemImage: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(TanosiTheme.muted)
            content()
        }
        .frame(maxWidth: .infinity, minHeight: 160, alignment: .topLeading)
    }

    private var hero: some View {
        VStack(spacing: 10) {
            Image("walkon_glasses_front")
                .resizable()
                .scaledToFit()
                .frame(maxWidth: .infinity)
                .frame(height: 145)
                .accessibilityLabel("스마트 안경")
            Text(heroName)
                .font(.title2.bold())
                .padding(.top, -8)
            statusRow
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 20)
        .padding(.top, -8)
        .padding(.bottom, 14)
        .background(Color(uiColor: .systemBackground))
        .overlay(alignment: .bottom) { Divider() }
    }

    private var statusRow: some View {
        VStack(spacing: 5) {
            switch model.live.bluetooth {
            case .ready:
                HStack(spacing: 6) {
                    Image(systemName: "circle.fill").font(.system(size: 7))
                    Text("Bluetooth 활성화됨")
                }
                .font(.caption)
                .foregroundStyle(.green)
            case .poweredOff:
                HStack(spacing: 6) {
                    Image(systemName: "circle.fill").font(.system(size: 7))
                    Text("Bluetooth 꺼짐")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            case .denied:
                Button("Bluetooth 권한 허용하기") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
            default:
                EmptyView()
            }
            if !statusText.isEmpty {
                HStack(spacing: 8) {
                    if model.live.bluetooth != .poweredOff && [.preparing, .scanning, .connecting].contains(model.live.phase) { ProgressView() }
                    Text(statusText)
                        .fontWeight(connectedID != nil ? .bold : .regular)
                        .foregroundStyle(connectedID != nil ? Color.blue : Color.secondary)
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var statusText: String {
        if model.live.bluetooth == .poweredOff { return "" }
        if model.live.preparationFailed { return "안경 연결을 시작하지 못했어요" }
        if bluetoothScanner.isScanning && model.live.phase != .connected && model.live.phase != .connecting {
            return "주변 안경 검색 중…"
        }
        switch model.live.phase {
        case .connected: return fullyConnected ? "안경 연결됨" : "안경 소리·마이크 연결 확인 중"
        case .preparing: return "저장된 안경 연결 중…"
        case .scanning: return "주변 안경 검색 중…"
        case .connecting: return "안경 연결 중…"
        case .uncertain: return "안경 전원을 껐다가 다시 켜 주세요"
        default: return ""
        }
    }

    private func deviceLabel(name: String, detail: String, connected: Bool, emphasized: Bool = false) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "eyeglasses").frame(width: 28)
                .foregroundStyle(connected ? TanosiTheme.highlight : (emphasized ? Color.blue : Color.secondary))
            VStack(alignment: .leading, spacing: 3) {
                Text(name).fontWeight(emphasized ? .semibold : .regular).foregroundStyle(.primary)
                Text(detail).font(.footnote).foregroundStyle(.secondary)
            }
            if connected { Image(systemName: "checkmark").foregroundStyle(TanosiTheme.highlight) }
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
    }

    private func deviceDetail(_ id: UUID) -> String {
        if connectedID == id { return fullyConnected ? "연결됨" : "연결 확인 중" }
        if model.live.phase == .connecting && model.live.selected?.id == id { return "연결 중…" }
        return "연결 안 됨 · 기기 ID \(id.uuidString.suffix(6))"
    }

    private func signalLabel(_ rssi: Int) -> String {
        if rssi >= -60 { return "강함" }
        if rssi >= -80 { return "보통" }
        return "약함"
    }

    private func refreshDevices() {
        bluetoothScanner.start()
        if model.live.phase == .scanning || model.live.phase == .preparing { model.stopSearch() }
        if connectedID != nil { model.refreshGlasses() }
        else if model.live.phase == .connecting { model.checkGlassesConnection() }
        else { model.searchGlasses() }
    }

    private func begin(_ action: ConnectionAction) {
        if connectedID != nil {
            requestedSwitchAction = action
            showingSwitchInstructions = true
        } else {
            beginSwitch(action)
        }
    }

    private func beginSwitch(_ action: ConnectionAction) {
        switch action {
        case .discovered(let id), .nearby(let id): pendingSaveID = id
        default: break
        }
        if connectedID != nil {
            if case .discovered(let id) = action { pendingAction = .saved(id) }
            else { pendingAction = action }
            model.checkGlassesConnection()
        } else {
            perform(action)
        }
    }

    private func perform(_ action: ConnectionAction) {
        switch action {
        case .search: model.searchGlasses()
        case .saved(let id), .nearby(let id): model.connectRememberedGlasses(id)
        case .discovered(let id): model.connectGlasses(id)
        }
    }

    private func rememberConnected() {
        guard let device = model.live.selected, model.live.phase == .connected,
              let accountID, Auth.auth().currentUser?.uid == accountID else { return }
        if let index = saved.firstIndex(where: { $0.id == device.id }) {
            var known = saved.remove(at: index)
            known.advertisedName = device.name
            saved.insert(known, at: 0)
        } else if pendingSaveID == device.id {
            saved.insert(SavedGlasses(id: device.id, advertisedName: device.name, nickname: nil), at: 0)
        } else {
            return
        }
        pendingSaveID = nil
        SavedGlasses.save(saved, userID: accountID)
    }

    private func renameDevice() {
        defer { renamingID = nil }
        guard let id = renamingID, let index = saved.firstIndex(where: { $0.id == id }) else { return }
        let value = String(nickname.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
        guard !value.isEmpty else { return }
        saved[index].nickname = value
        SavedGlasses.save(saved, userID: accountID)
    }

    private func deleteDevice() {
        defer { deletingID = nil }
        guard let id = deletingID, accountID == Auth.auth().currentUser?.uid else { return }
        saved.removeAll { $0.id == id }
        SavedGlasses.save(saved, userID: accountID)
    }
}

private struct AudioRouteStatus {
    let name: String
    let isBluetooth: Bool
    /// #432: 안경(M08)이 아닌 블루투스 출력. 이어폰 모드 경고에 쓴다.
    var isEarphone: Bool { isBluetooth && EarphoneOutputPreference.isEarphoneName(name) }

    static var current: AudioRouteStatus {
        let output = AVAudioSession.sharedInstance().currentRoute.outputs.first
        guard let output else { return AudioRouteStatus(name: "iPhone", isBluetooth: false) }
        let bluetoothPorts: Set<AVAudioSession.Port> = [.bluetoothA2DP, .bluetoothHFP, .bluetoothLE]
        return AudioRouteStatus(name: output.portName, isBluetooth: bluetoothPorts.contains(output.portType))
    }
}
