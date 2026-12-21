from pathlib import Path
import sys
import json
import hashlib
import plistlib
import re
import xml.etree.ElementTree as ET
from datetime import datetime, timezone

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent / 'outputs' / 'TanosiIOS'
sys.path.insert(0, str(HERE / 'qa-deps-20261009'))
from tree_sitter import Language, Parser
import tree_sitter_swift
from openstep_parser import OpenStepDecoder

parser = Parser(Language(tree_sitter_swift.language()))
checks = []

def check(name, condition, detail=None):
    checks.append(dict(name=name, passed=bool(condition), detail=detail))

syntax = []
for path in sorted([ROOT/'Package.swift', *(ROOT/'App').rglob('*.swift'), *(ROOT/'Sources').rglob('*.swift'), *(ROOT/'Tests').rglob('*.swift'), *(ROOT/'ClockShared').glob('*.swift'), *(ROOT/'ClockWidget').glob('*.swift')]):
    data = path.read_bytes()
    tree = parser.parse(data)
    errors = []
    def visit(node):
        if node.type == 'ERROR' or node.is_missing:
            errors.append(dict(type=node.type, row=node.start_point.row + 1, column=node.start_point.column + 1))
        for child in node.children:
            visit(child)
    visit(tree.root_node)
    syntax.append(dict(file=path.relative_to(ROOT).as_posix(), errors=errors))
check('Swift syntax via tree-sitter (not typecheck)', all(not row['errors'] for row in syntax), syntax)

with (ROOT / 'Tanosi.xcodeproj/project.pbxproj').open(encoding='utf-8') as f:
    project = OpenStepDecoder.ParseFromFile(f)
objects = project['objects']
ref_keys = {'buildConfigurationList','mainGroup','productRefGroup','fileRef','productRef','productReference','baseConfigurationReference','package'}
array_keys = {'buildPhases','buildConfigurations','children','targets','packageReferences','packageProductDependencies','files'}
missing_refs = []
for key, obj in objects.items():
    for field, value in obj.items():
        refs = [value] if field in ref_keys else value if field in array_keys else []
        missing_refs.extend(ref for ref in refs if ref not in objects)
check('OpenStep project parses and object references resolve', not missing_refs, missing_refs)
check('Project root is PBXProject', objects[project['rootObject']]['isa'] == 'PBXProject')

app_sources = set()
for obj in objects.values():
    if obj['isa'] == 'PBXSourcesBuildPhase':
        for ref in obj['files']:
            app_sources.add(objects[objects[ref]['fileRef']]['path'])
expected_app_files = {p.relative_to(ROOT).as_posix() for folder in ['App','ClockShared'] for p in (ROOT/folder).rglob('*.swift')}
expected_sources = {x.relative_to(ROOT/'App').as_posix() for x in (ROOT/'App').rglob('*.swift')} | {p.name for p in (ROOT/'ClockShared').glob('*.swift')}
per_target_sources = {}
for obj in objects.values():
    if obj['isa'] == 'PBXNativeTarget':
        per_target_sources[obj['name']] = {objects[objects[b]['fileRef']]['path']
            for phase_id in obj['buildPhases'] if objects[phase_id]['isa']=='PBXSourcesBuildPhase'
            for b in objects[phase_id]['files']}
check('Every app target includes all nested Swift sources', all(per_target_sources.get(name)==expected_sources for name in ['Tanosi','TanosiDevice']))
remote_packages={x['repositoryURL']:x['requirement'] for x in objects.values() if x['isa']=='XCRemoteSwiftPackageReference'}
check('RTMPS and local image libraries have exact version pins on both app targets',
    remote_packages=={'https://github.com/HaishinKit/HaishinKit.swift':{'kind':'exactVersion','version':'2.2.5'},
                     'https://github.com/shogo4405/Logboard.git':{'kind':'exactVersion','version':'2.6.0'},
                     'https://github.com/google-ai-edge/LiteRT-LM':{'kind':'exactVersion','version':'0.18.0'}}
    and all({objects[r]['productName'] for r in x['packageProductDependencies']}=={'TanosiCore','HaishinKit','RTMPHaishinKit','Logboard','LiteRTLM'}
            for x in objects.values() if x['isa']=='PBXNativeTarget' and x['productType']=='com.apple.product-type.application'))
check('Local package path exists', all((ROOT/x['relativePath']/'Package.swift').is_file() for x in objects.values() if x['isa'] == 'XCLocalSwiftPackageReference'))

plist = plistlib.loads((ROOT/'App/Info.plist').read_bytes())
check('Korean display name', plist['CFBundleDisplayName'] == '타노시')
check('Explicit usage permissions, navigation location/audio background modes and private IPv4-only ATS exceptions',
    {k for k in plist if 'UsageDescription' in k} == {'NSBluetoothAlwaysUsageDescription','NSMicrophoneUsageDescription','NSCameraUsageDescription','NSPhotoLibraryAddUsageDescription','NSPhotoLibraryUsageDescription','NSLocationWhenInUseUsageDescription','NSLocationAlwaysAndWhenInUseUsageDescription','NSLocationTemporaryUsageDescriptionDictionary','NSLocalNetworkUsageDescription','NSCalendarsFullAccessUsageDescription','NSSpeechRecognitionUsageDescription','NSContactsUsageDescription','NSAlarmKitUsageDescription'}
    and set(plist.get('UIBackgroundModes', [])) == {'location','audio','processing','bluetooth-central'}
    and plist.get('BGTaskSchedulerPermittedIdentifiers') == ['$(PRODUCT_BUNDLE_IDENTIFIER).capture-export','$(PRODUCT_BUNDLE_IDENTIFIER).weather-prefetch']
    and plist.get('NSAppTransportSecurity') == {'NSExceptionDomains': {cidr: {'NSExceptionAllowsInsecureHTTPLoads': True} for cidr in ['10.0.0.0/8','172.16.0.0/12','192.168.0.0/16']}})
scheme = ET.parse(ROOT/'Tanosi.xcodeproj/xcshareddata/xcschemes/Tanosi.xcscheme')
check('Scheme resolves app target', all(objects[ref.attrib['BlueprintIdentifier']]['isa'] == 'PBXNativeTarget' for ref in scheme.findall('.//BuildableReference')))
manifest = (ROOT/'Package.swift').read_text(encoding='utf-8')
check('Core and test targets declared', '.target(name: "TanosiCore")' in manifest and '.testTarget(name: "TanosiCoreTests"' in manifest)
check('No remote Swift dependencies', '.package(url:' not in manifest)

test_names = []
for path in sorted((ROOT/'Tests').rglob('*.swift')):
    test_names.extend(re.findall(r'func (test\w+)\(', path.read_text(encoding='utf-8')))
check('2534 distinct XCTest functions authored', len(test_names) == 2534 and len(set(test_names)) == 2534, test_names)
config = (ROOT/'Config/Base.xcconfig').read_text(encoding='utf-8')
check('Packaged voice configuration defaults disabled and uses explicit build variables',
    'TANOSI_IOS_BROKER_APPROVED = NO' in config and 'TANOSI_IOS_BROKER_VERSION = 0' in config
    and plist['TanosiIOSBrokerApproved'] == '$(TANOSI_IOS_BROKER_APPROVED)'
    and plist['TanosiIOSBrokerVersion'] == '$(TANOSI_IOS_BROKER_VERSION)'
    and not (ROOT/'Config/Local.xcconfig').exists())

targets = {o['name']:o for o in objects.values() if o['isa']=='PBXNativeTarget'}
check('Separate simulator and device apps plus clock extension', set(targets)=={'Tanosi','TanosiDevice','TanosiClockWidget'})
def framework_paths(target_name):
    refs=[]
    for phase_id in targets[target_name]['buildPhases']:
        phase=objects[phase_id]
        if phase['isa']=='PBXFrameworksBuildPhase':
            refs += [objects[objects[b]['fileRef']]['path'] for b in phase['files'] if 'fileRef' in objects[b]]
    return refs
check('Simulator does not link vendor binaries', not framework_paths('Tanosi'))
check('Device links all seven frameworks', len(framework_paths('TanosiDevice')) == 7 and
    all((ROOT/'Vendor/Frameworks'/p).is_dir() for p in framework_paths('TanosiDevice')))
embedded=[]
for phase_id in targets['TanosiDevice']['buildPhases']:
    phase=objects[phase_id]
    if phase['isa']=='PBXCopyFilesBuildPhase' and int(phase['dstSubfolderSpec'])==10:
        embedded += [objects[objects[b]['fileRef']]['path'] for b in phase['files']]
check('Only two dynamic vendor frameworks embedded; static archives excluded', set(embedded)=={'CRPSmartGlasses.framework','SpeexKit.framework'})
device_scheme=ET.parse(ROOT/'Tanosi.xcodeproj/xcshareddata/xcschemes/TanosiDevice.xcscheme')
check('Device scheme resolves correct target', all(objects[r.attrib['BlueprintIdentifier']]['name']=='TanosiDevice' for r in device_scheme.findall('.//BuildableReference')))
vendor_manifest=json.loads((ROOT/'Vendor/IMPORT-MANIFEST.json').read_text(encoding='utf-8'))
check('Imported vendor file hashes retained', all(hashlib.sha256((ROOT/r['path']).read_bytes()).hexdigest()==r['sha256'] for r in vendor_manifest['preservedFiles']))
audio_evidence=json.loads((ROOT/'Verification/sdk-audio-static-20261007.json').read_text(encoding='utf-8'))
check('SDK static audio inference references exact preserved binaries and excerpts', all(hashlib.sha256((ROOT/r['path']).read_bytes()).hexdigest()==r['sha256'] for r in audio_evidence['binaries']+audio_evidence['selectedDisassembly']) and audio_evidence['realDeviceVerified'] is False and audio_evidence['captureCommandMappingVerified'] is False)

driver=(ROOT/'App/VendorGlassesDriver.swift').read_text(encoding='utf-8')
check('Adapter confines audio to DNS and camera to owned normal/AI photos; never unbind/reset/OTA',
      not re.search(r'\bsdk\.(remove|reset|clearPairInfo|startJLOTA|setOTAModeEnter)\(',driver)
      and driver.count('sdk.setTakePhoto(')==2 and driver.count('sdk.setVideoRecord(')==3
      and 'CRPTakePhoto(mode: .modeNormal, param: Data())' in driver
      and 'CRPTakePhoto(mode:.modeAirecognition,param:Data())' in driver and '.modeContinuous' not in driver
      and 'visualRelay.arm(owner:request.id,lifetime:photoLifetime)' in driver
      and 'blockedVisualLink != linkEpoch' in driver
      and 'func visualPhoto(target: GlassesControlTarget) async throws -> Data' in driver
      and 'request.cancellation.isCancelled' in driver and 'controlSnapshot().target == request.target' in driver
      and driver.count('sdk.setAudioCtrl(')==1
      and 'func sendCapture(_ command: GlassesCaptureCommand, owner: UUID)' in driver
      and 'captureOwner == owner' in driver
      and 'CRPAudioAction(rawValue: command.rawValue)' in driver
      and 'case start = 3, stop = 5' in (ROOT/'Sources/TanosiCore/GlassesCapturePolicy.swift').read_text())
check('Adapter uses actual SDK names and no payload logging', 'sdk.getBattery' in driver and 'sdk.getJLSoftver' in driver and 'sdk.getQZSoftver' in driver and not re.search(r'\b(print|NSLog|debugPrint)\(',driver))
check('Vendor conditional compilation requires explicit device flag', '#if TANOSI_VENDOR_SDK && !targetEnvironment(simulator)' in driver)

prohibited = [p.relative_to(ROOT).as_posix() for p in ROOT.rglob('*') if p.is_file() and (p.suffix in ['.p8','.p12','.key','.keystore','.mobileprovision','.aar','.apk','.aab'] or p.name.startswith('.env'))]
check('No credential, Android binary or signing files', not prohibited, prohibited)
secret_patterns = [r'-----BEGIN (?:RSA |OPENSSH |EC )?PRIVATE KEY-----', r'\bsk-[A-Za-z0-9]{20,}', r'AKIA[A-Z0-9]{16}']
matches = []
for path in ROOT.rglob('*'):
    if path.is_file() and 'Vendor' not in path.parts and path.suffix in ['.swift','.plist','.xcconfig','.pbxproj']:
        text = path.read_text(encoding='utf-8')
        if any(re.search(pattern, text) for pattern in secret_patterns):
            matches.append(path.relative_to(ROOT).as_posix())
check('Limited source credential-pattern scan', not matches, matches)

design=json.loads((ROOT/'Verification/android-design-reference.json').read_text(encoding='utf-8'))
android=Path(design['sourceRoot'])
check('Android UI references match reviewed source snapshot', all(hashlib.sha256((android/'java/com/keione/smartglasses'/r['path']).read_bytes()).hexdigest()==r['sha256'] for r in design['sourceFiles']))
translation=json.loads((ROOT/'Verification/android-translation-reference-20261007.json').read_text(encoding='utf-8'))
check('Android translation references match reviewed source snapshot', all(hashlib.sha256((Path(translation['sourceRoot'])/r['path']).read_bytes()).hexdigest()==r['sha256'] for r in translation['sourceFiles']))
navigation=json.loads((ROOT/'Verification/android-navigation-reference-20261007.json').read_text(encoding='utf-8'))
check('Android navigation references match reviewed source snapshot', all(hashlib.sha256((Path(navigation['sourceRoot'])/r['path']).read_bytes()).hexdigest()==r['sha256'] for r in navigation['sourceFiles']))
workspace=(ROOT/'App/Features/FeatureWorkspace.swift').read_text(encoding='utf-8')
location=(ROOT/'App/Services/NavigationLocation.swift').read_text(encoding='utf-8')
navigation_view=(ROOT/'App/Features/Navigation/NavigationFeatureView.swift').read_text(encoding='utf-8')
check('Route preview source uses separate coordinate consent, real location and provider adapters',
      'NavigationRoutePlanner(location: NavigationLocation(), provider: KakaoRouteService(consent: routeConsent), consent: routeConsent)' in workspace
      and 'tanoci.navigation-route-consent.v1' in workspace and 'routePlanner.preview(place, mode: preferences.travelMode)' in workspace
      and 'workspace.previewRoute(place)' in navigation_view and 'workspace.revokeNavigationRoutes()' in navigation_view
      and 'source.startUpdatingLocation()' in location and 'source.requestWhenInUseAuthorization()' in location
      and 'source.accuracyAuthorization == .fullAccuracy' in location and 'manager?.stopUpdatingLocation()' in location
      and 'WalkingRouteOverview(route: route)' in navigation_view
      and 'requestAlwaysAuthorization' not in location and 'allowsBackgroundLocationUpdates = true' not in location)
walking_location=(ROOT/'App/Services/WalkingLocation.swift').read_text(encoding='utf-8')
walking_speech=(ROOT/'App/Services/WalkingSpeech.swift').read_text(encoding='utf-8')
walking_panel=(ROOT/'App/Features/Navigation/WalkingGuidancePanel.swift').read_text(encoding='utf-8')
check('Walking customer source connects fresh routes, GPS, Korean TTS and lifecycle controls',
      'workspace.pending(.navigation)' not in navigation_view and 'workspace.startWalking(place)' in navigation_view
      and 'await previous?.waitUntilStopped()' in workspace and 'routePlanner.preview(place, mode: .walk)' in workspace
      and 'location: WalkingLocation(), speaker: WalkingSpeech(gate: walkingAudio)' in workspace
      and 'routePlanner.cancel(); if stopGuidance { walking?.stop() }' in workspace
      and 'next.startUpdatingLocation()' in walking_location and 'manager?.stopUpdatingLocation()' in walking_location
      and 'accuracyAuthorization == .fullAccuracy' in walking_location
      and 'AVSpeechSynthesisVoice(language: "ko-KR")' in walking_speech and 'mode: .voicePrompt' in walking_speech
      and 'lease = gate.reserve()' in walking_speech
      and 'gate.release(lease)' in walking_speech
      and 'session.repeatInstruction()' in walking_panel and 'session.setMuted(!session.muted)' in walking_panel)
walking_notifications=(ROOT/'App/Services/WalkingNotifications.swift').read_text(encoding='utf-8')
app_lifecycle=(ROOT/'App/TanosiApp.swift').read_text(encoding='utf-8')
check('Walking background source retains existing session and scopes notification controls',
      'next.allowsBackgroundLocationUpdates = true' in walking_location
      and 'next.showsBackgroundLocationIndicator = true' in walking_location
      and 'manager?.allowsBackgroundLocationUpdates = false' in walking_location
      and 'ContinuousClock.now' in walking_location and 'now: { WalkingClock.milliseconds }' in workspace
      and 'cancelRoute(stopGuidance: false)' in workspace and 'walkingNotifications.setBackground(true)' in workspace
      and 'walkingNotifications.setBackground(false)' in workspace
      and '@UIApplicationDelegateAdaptor(TanosiApplicationDelegate.self)' in app_lifecycle
      and 'WalkingNotifications.shared.install()' in walking_notifications
      and 'requestID == identifier(session.id)' in walking_notifications
      and 'session.handleControl(action, sessionID: session.id)' in walking_notifications
      and 'content.body = "안내가 진행 중이에요.' in walking_notifications
      and 'requestAlwaysAuthorization' not in walking_location)
map_view=(ROOT/'App/Features/Navigation/KakaoWalkingMap.swift').read_text(encoding='utf-8')
map_client=(ROOT/'App/Services/KakaoStaticMapClient.swift').read_text(encoding='utf-8')
map_settings=(ROOT/'App/Services/KakaoMapSettings.swift').read_text(encoding='utf-8')
check('Kakao map source uses provider image, fit attribution, foreground lifecycle and private Keychain',
      'KakaoWalkingMap(route: route' in navigation_view and 'KakaoWalkingMap(route: session.route' in walking_panel
      and 'Image(uiImage: image).resizable().scaledToFit()' in map_view
      and 'controller.setVisible(appeared && phase == .active)' in map_view
      and 'controller.center(on: current)' in map_view
      and 'NoRedirectSessionDelegate()' in map_client and 'KakaoAK ' in map_client
      and 'validateImageHeader(data)' in map_client and 'CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete' in map_client
      and 'try await settings.require(credential.revision)' in map_client
      and 'kSecAttrAccessibleWhenUnlockedThisDeviceOnly' in map_settings
      and 'kSecAttrSynchronizable as String: false' in map_settings and 'SecItemUpdate' in map_settings)
landmark_client=(ROOT/'App/Services/KakaoLandmarkClient.swift').read_text(encoding='utf-8')
walking_session=(ROOT/'Sources/TanosiCore/WalkingGuidanceSession.swift').read_text(encoding='utf-8')
check('Optional landmark source connects local-key-only bounded queries to future walking cues',
      'landmarkSearch: KakaoLandmarkClient(settings: .shared)' in workspace
      and 'landmarks: session.landmarks' in walking_panel and 'session.landmarkStatus' in walking_panel
      and 'NavigationLandmarks.url(anchor: anchor, category: category)' in landmark_client
      and 'settings.credential(foregroundOnly: false)' in landmark_client
      and '128 * 1_024' in landmark_client and 'NoRedirectSessionDelegate()' in landmark_client
      and 'ServiceContract.kakaoURL' not in landmark_client
      and 'engine.updateLandmarks(landmarks)' in walking_session
      and 'revision == ticket, phase == .running' in walking_session
      and 'enrichment?.cancel(); landmarkStatus = nil' in walking_session)
voice_source=(ROOT/'App/Services/LiveVoiceConversation.swift').read_text(encoding='utf-8')
voice_audio=(ROOT/'App/Platform/PhoneConversationAudio.swift').read_text(encoding='utf-8')
check('Walking and conversation source share idle-only audio gate and defer physical retirement',
      'walkingAudio: workspace.walkingAudio' in app_lifecycle
      and 'self.walkingAudio = WalkingAudioGate(activities: owner)' in workspace
      and 'walkingAudio.attach(owner: ticket, lease: lease' in voice_source
      and 'turnInProgress: self.machine.turnInProgress, playing: self.audio.isPlaying' in voice_source
      and 'self.writer == nil, self.outbound.first == nil' in voice_source
      and 'if navigationHeld && machine.turnInProgress' in voice_source
      and 'self.generation == ticket, self.phase == .active' in voice_source
      and 'if navigationHeld { audio.stopDevicesKeepingSession() } else { retireAudio() }' in voice_source
      and 'if audio.stop(), buttonRetirement == nil { releaseAudioLease(); return }' in voice_source
      and 'if !lease.usesConversationSession' in walking_speech
      and '250_000_000' in walking_speech and 'gate.release(lease)' in walking_speech
      and 'capturedAt: captureTicket' in voice_audio and 'sessionEpoch == sessionTicket' in voice_audio)
check('Main conversation source wires bounded response, heartbeat and idle-only empty reconnect',
      'liveness.observe(action, now: WalkingClock.milliseconds)' in voice_source
      and 'guard checkConnectionDeadline(), checkResponseDeadline()' in voice_source
      and 'connectionDeadline = WalkingClock.milliseconds + 28_000' in voice_source
      and 'socket.sendPing' in voice_source and 'heartbeat?.pong(id: id' in voice_source
      and 'case .idleConnectionExpired:' in voice_source
      and 'liveness.beginIdleRecovery(now: WalkingClock.milliseconds' in voice_source
      and 'cueBusy: navigationHeld || walkingAudio.busy' in voice_source
      and 'transport = UUID(); let nextTransport = transport' in voice_source
      and 'machine = OmniProtocol(tools: toolExecutor?.configuration); outbound = VoiceSendQueue()' in voice_source
      and 'toolWork?.cancel(); toolWork = nil; toolExecutor?.reset()' in voice_source
      and 'self.generation == ticket, self.transport == transportID' in voice_source
      and 'liveness.recovered(); phase = .active' in voice_source
      and 'transportID.uuidString + "-assistant-"' in voice_source
      and 'supervisor?.cancel(); supervisor = nil; heartbeat?.close(); heartbeat = nil' in voice_source)
check('Main conversation source watches successful current-capture sends and bounds input recovery',
      'let captureID = self.outbound.firstCaptureID' in voice_source
      and 'try await socket.send(.string(next))' in voice_source
      and 'self.inputWatch?.sentFrame(captureID: captureID)' in voice_source
      and 'self.generation == ticket, self.transport == transportID, !Task.isCancelled' in voice_source
      and 'self.inputWatch?.captureID == captureID' in voice_source
      and 'liveness.expectsMicrophoneFrames' in voice_source
      and '!navigationHeld && !walkingAudio.busy && !audio.isPlaying' in voice_source
      and 'inputWatch?.poll(now: WalkingClock.milliseconds, enabled: enabled)' in voice_source
      and 'try await self.startCapture(ticket:ticket)' in voice_source
      and 'scheduleCapture(ticket:ticket,resumed:false)' in voice_source
      and 'guard captureWork == nil, WalkingClock.milliseconds >= captureRecheckAfter' in voice_source
      and 'self.captureRecheckAfter = WalkingClock.milliseconds + 8_000' in voice_source
      and 'case .microphoneMissing:' in voice_source
      and 'inputWatch?.close(); inputWatch = nil' in voice_source)
media_card=(ROOT/'App/Features/Settings/MediaSettingsCard.swift').read_text(encoding='utf-8')
media_driver=(ROOT/'App/VendorGlassesDriver.swift').read_text(encoding='utf-8')
media_model=(ROOT/'App/AppModel.swift').read_text(encoding='utf-8')
media_ref=json.loads((ROOT/'Verification/media-settings-reference.json').read_text(encoding='utf-8'))
check('Media settings source matches reviewed Android choices and SDK readback workflow',
      'MediaSettingsCard(model: model)' in (ROOT/'App/RootView.swift').read_text(encoding='utf-8')
      and 'GlassesVideoSettings.durations' in media_card and 'GlassesVideoSettings.frameRates' in media_card
      and '안경 기본값 · 크기 변경 미지원' in media_card and 'model.live.mediaBusy != true' in media_card
      and 'AppModel(activities: workspace.activities)' in app_lifecycle
      and 'GlassesMediaSettingsController(port: driver, activities: activities' in media_model
      and 'sdk.readRunningStatus()' in media_driver and 'sdk.setVideoConfig(videoConfig:' in media_driver
      and 'sdk.getVideoConfig {' in media_driver and 'current.link == self.linkEpoch' in media_driver
      and 'blockedMediaLink = pending.link' in media_driver and 'observedAt >= pending.started' in media_driver
      and all(hashlib.sha256(Path(r['path']).read_bytes()).hexdigest()==r['sha256'] for r in media_ref['referenceFiles']))
media_http=(ROOT/'App/Services/GlassesMediaHTTP.swift').read_text(encoding='utf-8')
index_ref=json.loads((ROOT/'Verification/media-index-reference.json').read_text(encoding='utf-8'))
check('Glasses read-only HTTP foundation uses bounded streams and restricted transport',
      'GlassesMediaByteBudget' in media_http and 'session.bytes(for:' in media_http
      and 'NoRedirectSessionDelegate()' in media_http and 'config.allowsCellularAccess = false' in media_http
      and 'http.statusCode == 200' in media_http and 'FileProtectionType.complete' in media_http
      and 'sdk.deleteFile' not in media_http and index_ref['customerFlowConnected']
      and all(hashlib.sha256(Path(r['path']).read_bytes()).hexdigest()==r['sha256'] for r in index_ref['referenceFiles']))
link_ref=json.loads((ROOT/'Verification/media-link-reference.json').read_text(encoding='utf-8'))
hotspot=(ROOT/'App/Platform/GlassesHotspot.swift').read_text(encoding='utf-8')
media_connection=(ROOT/'App/Services/GlassesMediaConnection.swift').read_text(encoding='utf-8')
check('Owned SDK FILE mode has status barriers, scoped exit and failed-stop link latch',
      'GlassesFileLinkPolicy' in media_driver and 'fileRequest?.id == request.id' in media_driver
      and 'sdk.setFileSyncModeEnter(wifiCtrl:' in media_driver and 'sdk.setFileSyncModeExit()' in media_driver
      and 'blockedFileLink = request.link' in media_driver and 'request.link == linkEpoch' in media_driver
      and 'func receiveFileBaseUrl(fileUrlBase:' in media_driver and 'self.interruptFileLink(sendExit: false)' in media_driver
      and all(hashlib.sha256(Path(r['path']).read_bytes()).hexdigest()==r['sha256'] for r in link_ref['referenceFiles']))
check('Temporary hotspot source and device-only signing entitlement are explicit',
      plistlib.loads((ROOT/'App/TanosiDevice.entitlements').read_bytes()) == {
          'com.apple.developer.networking.HotspotConfiguration':True,'com.apple.developer.networking.wifi-info':True}
      and all('CODE_SIGN_ENTITLEMENTS = App/TanosiDevice.entitlements' in (ROOT/('Config/Device-'+variant+'.xcconfig')).read_text() for variant in ['Debug','Release'])
      and 'CODE_SIGN_ENTITLEMENTS' not in config
      and 'configuration.joinOnce = true' in hotspot and 'NEHotspotNetwork.fetchCurrent' in hotspot
      and 'manager.getConfiguredSSIDs' in hotspot and 'removeConfiguration(forSSID: operation.ssid)' in hotspot
      and 'await client?.close(); client = nil' in media_connection and 'await cleanupTask?.value' in media_connection
      and link_ref['customerFlowConnected'])
harness=json.loads((ROOT/'Verification/media-connection-harness.json').read_text(encoding='utf-8'))
check('Exact connection owner source passes eight Windows mock-adapter tests',
      harness['testsExecuted']==8 and harness['failures']==0
      and all(hashlib.sha256((ROOT/r['path']).read_bytes()).hexdigest()==r['sha256'] for r in harness['sourceFiles']))
gallery_source=(ROOT/'App/Features/Gallery/GlassesGalleryModel.swift').read_text(encoding='utf-8')
gallery_view=(ROOT/'App/Features/Gallery/GalleryFeatureView.swift').read_text(encoding='utf-8')
capture_store=(ROOT/'Sources/TanosiCore/ImportedCaptureStore.swift').read_text(encoding='utf-8')
capture_photo=(ROOT/'App/Platform/PhonePhotoLibrary.swift').read_text(encoding='utf-8')
capture_export=(ROOT/'Sources/TanosiCore/CaptureExportCoordinator.swift').read_text(encoding='utf-8')
gallery_ref=json.loads((ROOT/'Verification/gallery-import-reference.json').read_text(encoding='utf-8'))
check('Customer gallery imports original files and journals real Photos receipts',
      'workspace.pending(.glassesImport)' not in gallery_view and 'gallery.importFromGlasses()' in gallery_view
      and 'workspace.gallery.configure(currentDevice:' in app_lifecycle and 'await workspace.gallery.stopHardware()' in app_lifecycle
      and 'await link.open(device: device)' in gallery_source and 'await http.download(name: name)' in gallery_source
      and 'await store.accept(' in gallery_source and 'await exporter.run(mode: mode)' in gallery_source
      and 'await store.beginExport(' in capture_export and 'outcome: .saved(receipt.localIdentifier)' in capture_export and 'capture.exportState == .pending' in capture_export
      and 'options.shouldMoveFile = false' in capture_photo and 'fileURL: file' in capture_photo
      and 'try digest(destination) == hash' in capture_store and 'case .unknown: return' in capture_store
      and all(hashlib.sha256(Path(r['path']).read_bytes()).hexdigest()==r['sha256'] for r in gallery_ref['referenceFiles']))
photos_harness=json.loads((ROOT/'Verification/photos-harness.json').read_text(encoding='utf-8'))
album_ref=json.loads((ROOT/'Verification/capture-album-reference.json').read_text(encoding='utf-8'))
check('Exact Photos writer passes twenty-nine permission, album and receipt-recovery mock tests',
      photos_harness['testsExecuted']==29 and photos_harness['failures']==0 and not album_ref['nativeRuntimeVerified']
      and 'NSPhotoLibraryUsageDescription' in plist
      and all(hashlib.sha256((ROOT/row['path']).read_bytes()).hexdigest()==row['sha256'] for row in photos_harness['sourceFiles'])
      and all(hashlib.sha256((ROOT/row['path']).read_bytes()).hexdigest()==row['sha256'] for row in album_ref['sourceFiles'])
      and all(hashlib.sha256(Path(row['path']).read_bytes()).hexdigest()==row['sha256'] for row in album_ref['referenceFiles']))

gallery_typecheck=json.loads((ROOT/'Verification/gallery-model-stub-typecheck.json').read_text(encoding='utf-8'))
check('Gallery model exact source passes Windows mock-platform typecheck (not Apple SDK validation)',
      gallery_typecheck['exitCode']==0 and hashlib.sha256((ROOT/gallery_typecheck['source']).read_bytes()).hexdigest()==gallery_typecheck['sha256'])
gallery_harness=json.loads((ROOT/'Verification/gallery-integration-harness.json').read_text(encoding='utf-8'))
check('Exact gallery model passes eighteen mock integration, lifecycle and progress tests',
      gallery_harness['testsExecuted']==18 and gallery_harness['failures']==0
      and all(hashlib.sha256((ROOT/r['path']).read_bytes()).hexdigest()==r['sha256'] for r in gallery_harness['sourceFiles']))
background=(ROOT/'App/Platform/CaptureExportBackground.swift').read_text(encoding='utf-8')
capture_library=(ROOT/'App/Services/CaptureLibrary.swift').read_text(encoding='utf-8')
delegate=(ROOT/'App/Services/WalkingNotifications.swift').read_text(encoding='utf-8')
check('Durable shared export worker registers before launch ends and uses permission-free automatic background mode',
      'CaptureExportBackground.shared.register()' in delegate and 'static let exporter = CaptureExportCoordinator' in capture_library
      and 'self.store = store ?? CaptureLibrary.store' in gallery_source and '?? CaptureLibrary.exporter' in gallery_source
      and 'CaptureLibrary.exporter.run(mode: .automatic)' in background and 'contains(where: \\.canAutomaticallyExport)' in background
      and 'request.requiresNetworkConnectivity = false' in background and 'current.work.cancel()' in background
      and 'current.system.setTaskCompleted(success: false)' in background and 'self.end(); expiration()' in background
      and 'try await store.prepareForBackgroundExport()' in capture_export
      and '.completeFileProtectionUntilFirstUserAuthentication' in capture_store
      and 'allowAuthorizationPrompt' in capture_photo and 'UIApplication.shared.applicationState == .active' in capture_photo)
background_harness=json.loads((ROOT/'Verification/capture-background-harness.json').read_text(encoding='utf-8'))
check('Exact background task owner passes eight mock assertion and scheduling tests',
      background_harness['testsExecuted']==8 and background_harness['failures']==0
      and all(hashlib.sha256((ROOT/r['path']).read_bytes()).hexdigest()==r['sha256'] for r in background_harness['sourceFiles']))
scratch=(ROOT/'Sources/TanosiCore/CaptureScratchSpace.swift').read_text(encoding='utf-8')
inspector=(ROOT/'App/Platform/CaptureMediaInspector.swift').read_text(encoding='utf-8')
transfer_ref=json.loads((ROOT/'Verification/gallery-transfer-reference.json').read_text(encoding='utf-8'))
check('Capture temp recovery is a shared once-per-process barrier and validates actual inspection hard links',
      'static let scratch = CaptureScratchSpace' in capture_library and 'CaptureLibrary.scratch.prepare()' in delegate
      and 'CaptureLibrary.scratch.downloadURL()' in media_http and 'CaptureLibrary.scratch.inspectionLink(source: file, format: format)' in inspector
      and 'if let recovery { return recovery }' in scratch and 'Self.isGeneratedName(url.lastPathComponent)' in scratch
      and 'destinationOfSymbolicLink' in scratch and 'sourceNumber == targetNumber' in scratch and 'count.intValue >= 2' in scratch)
check('Gallery uses scoped current-file byte progress and Android percentage/speed presentation',
      'await onProgress(sample)' in media_http and 'GlassesTransferMeter()' in media_http
      and 'transferFile == file' in gallery_source and 'generation == ticket' in gallery_source
      and 'gallery.downloadProgress?.percent' in gallery_view and 'gallery.downloadProgress?.label' in gallery_view
      and all(hashlib.sha256(Path(r['path']).read_bytes()).hexdigest()==r['sha256'] for r in transfer_ref['referenceFiles']))
stream_ref=json.loads((ROOT/'Verification/timemachine-reference.json').read_text(encoding='utf-8'))
check('TimeMachine reference scope and RTSP wire foundation remain distinct from device runtime',
      stream_ref['rtspWireTests']==16 and stream_ref['rtpH264Tests']==18 and stream_ref['rollingBufferTests']==12
      and not stream_ref['androidCaptureControlsVisible'] and stream_ref['androidLegacyGalleryVisible']
      and not stream_ref['customerFlowConnected'] and not stream_ref['runtimeVerified']
      and all(hashlib.sha256(Path(r['path']).read_bytes()).hexdigest()==r['sha256'] for r in stream_ref['referenceFiles']))
photo_ref=json.loads((ROOT/'Verification/photo-analysis-reference.json').read_text(encoding='utf-8'))
check('Local photo analysis wiring and Android reference remain distinct from native/image-model verification',
      photo_ref['coreTests']==18 and not photo_ref['imageModelImplemented'] and not photo_ref['appleRuntimeVerified']
      and 'workspace.analyzePhoto()' in (ROOT/'App/Features/Camera/CameraFeatureView.swift').read_text(encoding='utf-8')
      and 'NSCalendarsFullAccessUsageDescription' in (ROOT/'App/Info.plist').read_text(encoding='utf-8')
      and all(hashlib.sha256(Path(r['path']).read_bytes()).hexdigest()==r['sha256'] for r in photo_ref['referenceFiles']))
check('Independent photo records, local digest injection and Android records references are represented',
      photo_ref['independentPhotoRecordSourceImplemented'] and photo_ref['photoRecordTests']==10
      and photo_ref['localLibraryTests']==11 and not photo_ref['appleRuntimeVerified']
      and 'digest: CaptureFileDigest.photoSHA256' in workspace
      and 'otherFilter' in (ROOT/'App/Features/Records/RecordsFeatureView.swift').read_text(encoding='utf-8'))
speech_harness=json.loads((ROOT/'Verification/photo-speech-harness.json').read_text(encoding='utf-8'))
check('Photo speech exact adapter mock evidence matches current source',
      speech_harness['testsExecuted']==10 and speech_harness['failures']==0
      and all(hashlib.sha256((ROOT/row['path']).read_bytes()).hexdigest()==row['sha256'] for row in speech_harness['sourceFiles']))
check('Automatic photo answer speech is connected with lifecycle cancellation, distinct from native verification',
      photo_ref['automaticSpeechConnected'] and photo_ref['speechCoreTests']==13 and not photo_ref['appleRuntimeVerified']
      and 'self.photoAnalysis.onAnswer =' in workspace and 'photoSpeech.speak(answer.answer.text)' in workspace
      and 'func stopPhotoAnalysis() { photoAnalysis.stop(); photoSpeech.stop() }' in workspace
      and 'workspace.stopPhotoAnalysis()' in (ROOT/'App/Features/Camera/CameraFeatureView.swift').read_text(encoding='utf-8'))
library_crash=json.loads((ROOT/'Verification/library-crash-harness.json').read_text(encoding='utf-8'))
check('Library actual subprocess termination recovery evidence matches current Core source',
      library_crash['casesExecuted']==4 and library_crash['failures']==0
      and all(row['passed'] and row['processKilled'] and not row['gracefulCleanup'] for row in library_crash['runs'])
      and photo_ref['libraryRecoveryTests']==16 and not photo_ref['libraryAppleTerminationVerified']
      and all(hashlib.sha256((ROOT/row['path']).read_bytes()).hexdigest()==row['sha256'] for row in library_crash['sourceFiles']))
memo_harness=json.loads((ROOT/'Verification/voice-memo-model-harness.json').read_text(encoding='utf-8'))
check('Voice memo exact App model mock evidence matches current source',
      memo_harness['testsExecuted']==25 and memo_harness['failures']==0
      and all(hashlib.sha256((ROOT/row['path']).read_bytes()).hexdigest()==row['sha256'] for row in memo_harness['sourceFiles']))
memo_ref=json.loads((ROOT/'Verification/voice-memo-reference.json').read_text(encoding='utf-8'))
check('Voice memo customer source wiring matches Android reference, without native runtime claim',
      memo_ref['storagePolicyTests']==24 and memo_ref['customerFlowSourceConnected'] and not memo_ref['aacRuntimeVerified']
      and not memo_ref['speechRuntimeVerified'] and memo_ref['languageModelImplemented'] and not memo_ref['languageModelRuntimeVerified']
      and 'summarizer: imageModels' in workspace
      and 'memo.start(title: workspace.memoTitle)' in (ROOT/'App/Features/Records/RecordsFeatureView.swift').read_text(encoding='utf-8')
      and 'voiceMemos.suspend(title: memoTitle)' in workspace
      and 'NSSpeechRecognitionUsageDescription' in (ROOT/'App/Info.plist').read_text(encoding='utf-8')
      and all(hashlib.sha256(Path(row['path']).read_bytes()).hexdigest()==row['sha256'] for row in memo_ref['referenceFiles']))
check('Voice memo background recording and finite save ownership are source-connected without native runtime claim',
      memo_ref['backgroundContinuationSourceImplemented'] and not memo_ref['backgroundContinuationRuntimeVerified']
      and memo_ref['finiteSavingWindowSourceImplemented']
      and 'voiceMemos.resume()' in workspace
      and '.completeFileProtectionUntilFirstUserAuthentication' in (ROOT/'Sources/TanosiCore/VoiceMemoStore.swift').read_text(encoding='utf-8')
      and 'FileProtectionType.completeUntilFirstUserAuthentication' in (ROOT/'App/Platform/PhoneVoiceMemoAudio.swift').read_text(encoding='utf-8')
      and all(hashlib.sha256((ROOT/row['path']).read_bytes()).hexdigest()==row['sha256'] for row in memo_ref['sourceFiles']))
from PIL import Image
original=Image.open(design['asset']['source']).convert('RGBA')
converted=Image.open(ROOT/design['asset']['converted']).convert('RGBA')
check('Product image preserves every decoded RGBA pixel', original.size==converted.size and original.tobytes()==converted.tobytes())
check('Imported Android icon paths retained', hashlib.sha256((ROOT/design['icons']['generated']).read_bytes()).hexdigest()==design['icons']['generatedSHA256'])
resource_catalogs=[]
for target in [targets['Tanosi'], targets['TanosiDevice']]:
    paths=[]
    for phase_id in target['buildPhases']:
        phase=objects[phase_id]
        if phase['isa']=='PBXResourcesBuildPhase':
            paths += [objects[objects[b]['fileRef']]['path'] for b in phase['files']]
    resource_catalogs.append(paths)
check('Both targets compile the product asset catalog and bundle one first-party privacy manifest', all(paths==['Assets.xcassets', 'PrivacyInfo.xcprivacy'] for paths in resource_catalogs) and
      json.loads((ROOT/'App/Assets.xcassets/tanoci_glasses_front.imageset/Contents.json').read_text())['images'][0]['filename']=='tanoci_glasses_front.png')

notices=json.loads((ROOT/'Verification/translation-notice-assets.json').read_text(encoding='utf-8'))
check('Bundled translation notices exactly preserve Android PCM and asset catalog references',
      len(notices['assets'])==2 and all(
          hashlib.sha256((ROOT/r['path']).read_bytes()).hexdigest()==r['sha256']
          and (ROOT/r['path']).read_bytes()==Path(r['source']).read_bytes()
          and (ROOT/r['path']).stat().st_size==r['bytes']
          and json.loads((ROOT/r['path']).parent.joinpath('Contents.json').read_text())['data'][0]['filename']==Path(r['path']).name
          for r in notices['assets']))

translation_view=(ROOT/'App/Features/Translation/TranslationFeatureView.swift').read_text(encoding='utf-8')
translation_model=(ROOT/'App/Services/LiveTranslationModel.swift').read_text(encoding='utf-8')
check('Customer translation source starts actual dual-lane session with confirmed output and SDK input',
      'workspace.pending(.translation)' not in translation_view
      and 'translation.begin(language:' in translation_view
      and 'translation.stop(drain:' in translation_view
      and 'translation.confirmOutput(candidate.id)' in translation_view
      and 'try LiveTranslationSession(' in translation_model
      and 'glasses: makeCapture()' in translation_model
      and 'LiveTranslationSocket(configuration: configuration)' in translation_model
      and 'LiveTranslationRun(initialTurns: turns' in translation_model
      and 'consumption: consumption' in translation_model
      and 'case .reconnecting:' in translation_view
      and 'confirmation.consume(glassesID:' in translation_model)

broadcast_harness=json.loads((ROOT/'Verification/live-broadcast-harness.json').read_text(encoding='utf-8'))
check('Actual broadcast model passes fifty-five mock source/audio/transport ownership tests',
      broadcast_harness['testsExecuted']==55 and broadcast_harness['failures']==0
      and all(hashlib.sha256((ROOT/row['path']).read_bytes()).hexdigest()==row['sha256'] for row in broadcast_harness['sourceFiles']))
broadcast_view=(ROOT/'App/Features/Live/LiveFeatureView.swift').read_text(encoding='utf-8')
broadcast_model=(ROOT/'App/Services/LiveBroadcastModel.swift').read_text(encoding='utf-8')
broadcast_root=(ROOT/'App/TanosiApp.swift').read_text(encoding='utf-8')
broadcast_ref=json.loads((ROOT/'Verification/live-customer-reference.json').read_text(encoding='utf-8'))
check('Live customer buttons bind actual session with protected preview and background SDK ownership',
      all(hashlib.sha256(Path(row['path']).read_bytes()).hexdigest()==row['sha256'] for row in broadcast_ref['referenceFiles'])
      and 'workspace.pending(.liveBroadcast)' not in broadcast_view
      and 'broadcast.begin(mode:' in broadcast_view and 'await broadcast.stop()' in broadcast_view
      and 'broadcast.setPreview(false)' in broadcast_view and 'Image(decorative: frame.image' in broadcast_view
      and 'gate.tick(now:' in broadcast_model and 'guard self.publishing || self.networkRecovery != nil' in broadcast_model
      and 'workspace.broadcast.configure' in broadcast_root and '!workspace.broadcast.maintainsBroadcast { model.stopAll() }' in broadcast_root)

network_recovery=json.loads((ROOT/'Verification/live-network-recovery-reference.json').read_text(encoding='utf-8'))
check('Live network recovery has bounded attempts, privacy refresh and current source provenance',
      'networkRetryNanoseconds: UInt64 = 2_000_000_000' in broadcast_model
      and 'self.networkAttempts < 8' in broadcast_model and 'self.now() - started >= 20' in broadcast_model
      and 'publisherGeneration == publisherTicket' in broadcast_model
      and 'source?.refreshPrivacy()' in broadcast_model
      and not network_recovery['nativeRuntimeVerified']
      and all(hashlib.sha256((ROOT/row['path']).read_bytes()).hexdigest()==row['sha256'] for row in network_recovery['sourceFiles'])
      and all(hashlib.sha256(Path(row['path']).read_bytes()).hexdigest()==row['sha256'] for row in network_recovery['referenceFiles']))

video_recovery=json.loads((ROOT/'Verification/live-video-recovery-reference.json').read_text(encoding='utf-8'))
check('Live video recovery has bounded replacements, retirement barriers and presenter reselection provenance',
      video_recovery['modelMockTests']==55 and not video_recovery['nativeRuntimeVerified']
      and video_recovery['maximumReplacementAttempts']==3 and video_recovery['incidentDeadlineSeconds']==120
      and 'videoGeneration == videoTicket' in broadcast_model and 'presenterReselectionRequired' in broadcast_model
      and 'guard retired else { self.failVideoRetirement(ticket); return }' in broadcast_model
      and all(hashlib.sha256((ROOT/row['path']).read_bytes()).hexdigest()==row['sha256'] for row in video_recovery['sourceFiles'])
      and all(hashlib.sha256(Path(row['path']).read_bytes()).hexdigest()==row['sha256'] for row in video_recovery['referenceFiles']))

rtmps_ref=json.loads((ROOT/'Verification/rtmps-reference.json').read_text(encoding='utf-8'))
check('Live coexistence preflight has current Android source provenance',
      rtmps_ref['preflightCoreTests']==8 and rtmps_ref['rtmpsRequestsSent']==0
      and all(hashlib.sha256(Path(row['path']).read_bytes()).hexdigest()==row['sha256'] for row in rtmps_ref['referenceFiles']))
check('Pinned RTMPS libraries retain complete license texts and source provenance',
      rtmps_ref['haishinVersion']=='2.2.5' and rtmps_ref['logboardVersion']=='2.6.0'
      and len(rtmps_ref['haishinCommit'])==40 and len(rtmps_ref['logboardCommit'])==40
      and all(hashlib.sha256((ROOT/row['path']).read_bytes()).hexdigest()==row['sha256'] for row in rtmps_ref['licenses']))
publisher=(ROOT/'App/Platform/LiveRTMPSPublisher.swift').read_text(encoding='utf-8')
check('RTMPS adapter source admits protected frames, black fallback, key separation and muted logs',
      'func video(_ frame: ProtectedLiveFrame)' in publisher and 'latest = frame.plan.blockFrame ? nil : frame' in publisher
      and 'pixels.sample(frame?.image, at: time)' in publisher
      and 'connection.connect(target.ingest)' in publisher and 'stream.publish(target.streamKey)' in publisher
      and 'logger.appender = NullAppender.shared' in publisher
      and 'setVideoInputBufferCounts(1)' in publisher and 'audio.count < 25' in publisher)

hfp_ref=json.loads((ROOT/'Verification/live-hfp-reference.json').read_text(encoding='utf-8'))
check('Live HFP selection and PCM policy references Android source',
      hfp_ref['coreTests']==17 and hfp_ref['appMockTests']==10
      and all(hashlib.sha256(Path(row['path']).read_bytes()).hexdigest()==row['sha256'] for row in hfp_ref['referenceFiles']))
hfp_harness=json.loads((ROOT/'Verification/live-hfp-harness.json').read_text(encoding='utf-8'))
check('Exact live HFP adapter passes first PCM and retirement ownership mock tests',
      hfp_harness['testsExecuted']==10 and hfp_harness['failures']==0
      and all(hashlib.sha256((ROOT/row['path']).read_bytes()).hexdigest()==row['sha256'] for row in hfp_harness['sourceFiles']))

live_settings_ref=json.loads((ROOT/'Verification/live-settings-reference.json').read_text(encoding='utf-8'))
check('Live target policy references current Android endpoint and separate key rules',
      live_settings_ref['corePolicyAndStoreTests']==14
      and all(hashlib.sha256(Path(row['path']).read_bytes()).hexdigest()==row['sha256'] for row in live_settings_ref['referenceFiles']))
live_settings=(ROOT/'App/Services/LiveStreamSettings.swift').read_text(encoding='utf-8')
live_view=(ROOT/'App/Features/Live/LiveFeatureView.swift').read_text(encoding='utf-8')
check('Customer live settings use separate Keychain and actual save/delete bindings',
      'settings.save(ingest: ingest, enteredKey: enteredKey)' in live_view and 'settings.clearKey()' in live_view
      and 'text: $enteredKey' in live_view and 'text: $ingest' in live_view
      and 'LiveStreamTargetStore(endpoints: LiveEndpointPreferences(), keys: LiveKeychain())' in live_settings
      and 'kSecAttrAccessibleWhenUnlockedThisDeviceOnly' in live_settings
      and 'kSecAttrSynchronizable as String: false' in live_settings
      and 'kSecUseAuthenticationUIFail' in live_settings)

privacy_ref=json.loads((ROOT/'Verification/live-privacy-reference.json').read_text(encoding='utf-8'))
check('Live face privacy policy reference covers current Android ownership and padding rules',
      privacy_ref['corePrivacyTests']==22
      and all(hashlib.sha256(Path(row['path']).read_bytes()).hexdigest()==row['sha256'] for row in privacy_ref['referenceFiles']))
privacy_source=(ROOT/'App/Platform/LivePrivacyProcessor.swift').read_text(encoding='utf-8')
protected_source=(ROOT/'App/Services/GlassesProtectedLiveSource.swift').read_text(encoding='utf-8')
check('Live public source emits privacy-materialized images and invalidates stale work',
      'case frame(ProtectedLiveFrame)' in protected_source and 'self.processor?.submit(frame)' in protected_source
      and 'if ticket == self.generation' in privacy_source and 'LivePrivacyRaster.render(raster.bytes' in privacy_source
      and 'LiveCPUBitmap.image(Data(protected)' in privacy_source and 'VNDetectFaceRectanglesRequest()' in privacy_source
      and 'request.usesCPUOnly = true' in privacy_source and 'tracking.usesCPUOnly = true' in privacy_source)

rtmps_harness=json.loads((ROOT/'Verification/rtmps-harness.json').read_text(encoding='utf-8'))
check('Exact RTMPS adapter passes connection deadline and publication lifecycle mock tests',
      rtmps_harness['testsExecuted']==28 and rtmps_harness['failures']==0
      and all(hashlib.sha256((ROOT/row['path']).read_bytes()).hexdigest()==row['sha256'] for row in rtmps_harness['sourceFiles'])
      and 'openingTimeout: TimeInterval = 30' in publisher
      and 'await openingWatch?.value' in publisher)

check('Published HFP recovery preserves transport and explicitly paces silence',
      'func setAudioRecovery(_ enabled: Bool)' in publisher
      and 'audioMode == .awaitingFresh' in publisher and 'outputSampleIndex += 320' in publisher
      and 'await silencePump?.value' in publisher
      and 'audioRetryNanoseconds: UInt64 = 1_500_000_000' in broadcast_model
      and 'audioGeneration == audioTicket' in broadcast_model
      and 'await previous?.close()' in broadcast_model
      and 'failure == .permissionDenied' in broadcast_model)

check('Live failure classification preserves terminal server rejection and initial retry boundaries',
      'Self.classify(error)' in publisher and 'RTMPConnection.Code.connectRejected.rawValue' in publisher
      and 'RTMPStream.Code.publishBadName.rawValue' in publisher and 'case .unsupportedCodec: return .media' in publisher
      and 'status.description' not in publisher
      and 'failure.retryable' in broadcast_model and '!failure.retryable' in broadcast_model
      and 'self.phase == .reconnecting, self.networkRecovery != nil' in broadcast_model)

bitmap_source=(ROOT/'App/Platform/LiveCPUBitmap.swift').read_text(encoding='utf-8')
publish_source=(ROOT/'App/Platform/LiveRTMPSPublisher.swift').read_text(encoding='utf-8')
raster_benchmark=json.loads((ROOT/'Verification/live-raster-benchmark.json').read_text(encoding='utf-8'))
raster_ref=json.loads((ROOT/'Verification/live-raster-reference.json').read_text(encoding='utf-8'))
check('Live privacy and publication use bounded CPU raster sources with matching evidence',
      'CIContext' not in privacy_source and 'CIContext' not in publish_source
      and 'CVPixelBufferLockBaseAddress(pixel, .readOnly)' in bitmap_source
      and 'try LiveCPUBitmap.draw(image, into: pixel)' in publish_source
      and raster_benchmark['measuredFrames']==10 and not raster_benchmark['iPhonePerformanceVerified']
      and all(hashlib.sha256((ROOT/row['path']).read_bytes()).hexdigest()==row['sha256'] for row in raster_benchmark['sourceFiles'])
      and hashlib.sha256((ROOT/'Verification/live-raster-benchmark.swift').read_bytes()).hexdigest()==raster_benchmark['fixtureSHA256']
      and raster_ref['corePixelTests']==13 and not raster_ref['appleRuntimeVerified']
      and all(hashlib.sha256((ROOT/row['path']).read_bytes()).hexdigest()==row['sha256'] for row in raster_ref['sourceFiles']))

decoder_harness=json.loads((ROOT/'Verification/h264-decoder-harness.json').read_text(encoding='utf-8'))
check('Exact H264 decoder App source passes mock codec lifecycle tests',
      decoder_harness['testsExecuted']==10 and decoder_harness['failures']==0
      and all(hashlib.sha256((ROOT/row['path']).read_bytes()).hexdigest()==row['sha256'] for row in decoder_harness['sourceFiles']))
video_source_harness=json.loads((ROOT/'Verification/live-video-source-harness.json').read_text(encoding='utf-8'))
check('Exact live video source passes first decoded frame and shutdown mock tests',
      video_source_harness['testsExecuted']==6 and video_source_harness['failures']==0
      and all(hashlib.sha256((ROOT/row['path']).read_bytes()).hexdigest()==row['sha256'] for row in video_source_harness['sourceFiles']))

live_owner=json.loads((ROOT/'Verification/live-connection-harness.json').read_text(encoding='utf-8'))
check('LIVE connection owner mock tests match exact App source',
      live_owner['testsExecuted']==12 and live_owner['failures']==0
      and all(hashlib.sha256((ROOT/row['path']).read_bytes()).hexdigest()==row['sha256'] for row in live_owner['sourceFiles']))
live_ref=json.loads((ROOT/'Verification/live-link-reference.json').read_text(encoding='utf-8'))
check('SDK LIVE mapping has exclusive owner and unconfirmed-stop latch with source provenance',
      'sdk.setLiveStreamEnter(wifiCtrl:' in media_driver and 'sdk.setLiveStreamExit()' in media_driver
      and 'blockedLiveLink = request.link' in media_driver and 'liveRequest?.id == request.id' in media_driver
      and 'owner?.liveStatus(livingMode: livingMode' in media_driver
      and live_ref['liveLinkPolicyTests']==14
      and all(hashlib.sha256(Path(row['path']).read_bytes()).hexdigest()==row['sha256'] for row in live_ref['referenceFiles']))

rtsp_harness=json.loads((ROOT/'Verification/rtsp-receiver-harness.json').read_text(encoding='utf-8'))
check('RTSP receiver exact App mock lifecycle tests match current sources',
      rtsp_harness['testsExecuted']==9 and rtsp_harness['failures']==0
      and all(hashlib.sha256((ROOT/row['path']).read_bytes()).hexdigest()==row['sha256'] for row in rtsp_harness['sourceFiles']))

gemma_harness=json.loads((ROOT/'Verification/gemma-runtime-harness.json').read_text(encoding='utf-8'))
gemma_reference=json.loads((ROOT/'Verification/gemma-runtime-reference.json').read_text(encoding='utf-8'))
check('Gemma image, warm-up and memo runtime exact sources pass 31 isolated mock lifecycle tests with pinned upstream evidence',
      gemma_harness['testsExecuted']==38 and gemma_harness['failures']==0
      and not gemma_reference['nativeRuntimeVerified'] and not gemma_reference['modelWeightsDownloaded']
      and gemma_reference['sdkVersion']=='0.18.0'
      and all(hashlib.sha256((ROOT/row['path']).read_bytes()).hexdigest()==row['sha256']
              for row in gemma_harness['sourceFiles']+gemma_reference['sourceFiles'])
      and all(hashlib.sha256(Path(row['path']).read_bytes()).hexdigest()==row['sha256']
              for row in gemma_reference['referenceFiles']))
gemma_store=json.loads((ROOT/'Verification/gemma-store-harness.json').read_text(encoding='utf-8'))
check('Gemma installer exact sources pass 18 isolated file and response lifecycle tests',
      gemma_store['testsExecuted']==18 and gemma_store['failures']==0
      and all(hashlib.sha256((ROOT/row['path']).read_bytes()).hexdigest()==row['sha256'] for row in gemma_store['sourceFiles']))
gemma_controller=json.loads((ROOT/'Verification/gemma-controller-harness.json').read_text(encoding='utf-8'))
gemma_root=(ROOT/'App/RootView.swift').read_text(encoding='utf-8')
check('Gemma controller exact source passes 19 lifecycle tests and model settings require developer opt-in',
      gemma_controller['testsExecuted']==19 and gemma_controller['failures']==0
      and all(hashlib.sha256((ROOT/row['path']).read_bytes()).hexdigest()==row['sha256'] for row in gemma_controller['sourceFiles'])
      and re.search(r'#if DEBUG && TANOSI_DEVELOPER_TOOLS(?:(?!#endif).)*GemmaModelSettingsCard\(model: gemmaModels\)', gemma_root, re.S) is not None
      and 'TANOSI_DEVELOPER_TOOLS' not in (ROOT/'Config/Base.xcconfig').read_text(encoding='utf-8')
      and not gemma_reference['installerControllerPending'])

omni_tools=json.loads((ROOT/'Verification/omni-tools-reference.json').read_text(encoding='utf-8'))
check('Omni protocol and 20 base tools retain prior regression evidence; persistent conversation source connected',
      omni_tools['protocolCoreTests']==23 and omni_tools['navigationToolCoreTests']==19 and omni_tools['customerToolsAdvertised']
      and omni_tools['executionAdaptersConnected'] and omni_tools['baseToolNames']==['navigation_state','stop_navigation','device_location_state','read_memory','clarify_device_request','open_feature','open_app_screen','read_today_schedule','save_note','read_recent_notes','create_calendar_event','find_contacts','phone_action','control_glasses','current_location','current_weather','public_search','navigate_place','inspect_view','set_clock']
      and omni_tools['deviceIntentAndClarificationCoreTests']==18 and omni_tools['featureToolAndHandoffCoreTests']==15
      and omni_tools['deviceConfirmationAndAppScreenCoreTests']==18 and not omni_tools['deviceConfirmationNativeUIVerified']
      and omni_tools['partiallyConnectedToolNames']==['public_search'] and omni_tools['contextToolAndRouterCoreTests']==23
      and omni_tools['conversationMemoryPersistenceImplemented']
      and omni_tools['memoToolAndStoreCoreTests']==22 and omni_tools['memoGraphSubsetSourceImplemented']
      and not omni_tools['memoToolNativeRuntimeVerified'] and not omni_tools['memoCryptoKitKeychainRuntimeVerified']
      and not omni_tools['fullPersonalContextGraphImplemented']
      and omni_tools['contactSearchCoreTests']==15 and omni_tools['contactSearchSourceImplemented']
      and not omni_tools['contactSearchNativeRuntimeVerified'] and omni_tools['phoneActionSourceImplemented']
      and omni_tools['communicationSlotsCoreTests']==29 and omni_tools['communicationSlotsCoreImplemented']
      and omni_tools['communicationNativeHandoffConnected'] and omni_tools['communicationRouterCoreTests']==8
      and not omni_tools['communicationUIRuntimeVerified'] and not omni_tools['communicationAudioRetirementRuntimeVerified']
      and omni_tools['communicationMissingToolRepairImplemented'] and omni_tools['communicationEvidenceCoreTests']==23
      and omni_tools['communicationProtocolWrongToolAutoRejection'] and omni_tools['communicationToolIdleDeadlineMS']==110000
      and omni_tools['lateASRCanOnlyStopRemainingPlayback']
      and omni_tools['currentLocationCoreTests']==20 and omni_tools['currentLocationSourceConnected'] and not omni_tools['currentLocationNativeRuntimeVerified']
      and omni_tools['deviceEvidenceCoreTests']==19 and omni_tools['deviceMissingToolRepairImplemented']
      and omni_tools['lateASRWrongToolInputAuthorityBlocked'] and omni_tools['evidenceRepairRequiresDeclaredAdapter']
      and omni_tools['glassesControlCoreTests']==24 and omni_tools['glassesControlToolCoreImplemented']
      and omni_tools['glassesControlNativeAdapterConnected'] and omni_tools['glassesStoredMediaPolicyCoreTests']==25
      and omni_tools['glassesStoredMediaDriverMockTests']==32 and omni_tools['deviceToolIdleDeadlineMS']==65000 and not omni_tools['glassesControlNativeRuntimeVerified']
      and omni_tools['communicationConfirmationCoreTests']==18 and omni_tools['communicationConfirmationSourceImplemented']
      and omni_tools['contactSelectionRevalidationSourceImplemented']
      and omni_tools['calendarCreationCoreTests']==16 and omni_tools['calendarCreationSourceImplemented']
      and not omni_tools['calendarCreationNativeRuntimeVerified']
      and omni_tools['calendarToolCoreTests']==15 and not omni_tools['calendarToolNativeRuntimeVerified']
      and omni_tools['deviceReceiptCoreTests']==21 and omni_tools['deviceReceiptSpeechVerificationImplemented']
      and not omni_tools['deviceReceiptNativePlaybackVerified'] and not omni_tools['deviceReceiptAcousticsVerified']
      and not omni_tools['fullAndroidToolParity'] and not omni_tools['nativeRuntimeVerified']
      and all(hashlib.sha256((ROOT/row['path']).read_bytes()).hexdigest()==row['sha256'] for row in omni_tools['sourceFiles'])
      and all(hashlib.sha256(Path(row['path']).read_bytes()).hexdigest()==row['sha256'] for row in omni_tools['referenceFiles']))

stored_driver=json.loads((ROOT/'Verification/stored-media-driver-harness.json').read_text(encoding='utf-8'))
check('Stored photo/video and AI-photo actual driver source passes 32 mock SDK tests',
      stored_driver['testsExecuted']==41 and stored_driver['failures']==0 and not stored_driver['nativeRuntimeVerified']
      and 'MainGlassesTools(confirmation:' in app_lifecycle and 'singleCallTools.insert("control_glasses")' in app_lifecycle
      and 'CRPTakePhoto(mode: .modeNormal, param: Data())' in media_driver
      and 'GlassesStoredMediaPolicy' in media_driver and 'blockedStoredLink != linkEpoch' in media_driver
      and all(hashlib.sha256((ROOT/row['path']).read_bytes()).hexdigest()==row['sha256'] for row in stored_driver['sourceFiles']))

research=json.loads((ROOT/'Verification/public-research-reference.json').read_text(encoding='utf-8'))
research_app=(ROOT/'App/Services/PhonePublicResearch.swift').read_text(encoding='utf-8')
check('Public research protocol has 31 Core fixture tests; initial provider component record; current App registration has separate evidence',
      research['coreTests']==31 and research['coreFailures']==0 and research['nativeProviderSourceImplemented']
      and not research['customerToolConnected'] and research['coordinatorImplemented'] and not research['nativeSocketRuntimeVerified']
      and not research['liveBrokerSearchVerified'] and 'public_search' in omni_tools['connectedToolNames']
      and 'PublicResearchExchange.run' in research_app and '22_000_000_000' in research_app
      and all(hashlib.sha256((ROOT/row['path']).read_bytes()).hexdigest()==row['sha256'] for row in research['sourceFiles']))

search_policy=json.loads((ROOT/'Verification/public-search-policy-reference.json').read_text(encoding='utf-8'))
check('Public search routing/context and coverage have 73 exact Core tests; customer wiring and native execution remain pending',
      search_policy['routingContextCoreTests']==47 and search_policy['coverageCoreTests']==26 and search_policy['coreFailures']==0
      and search_policy['routingContextSourceImplemented'] and search_policy['coverageReviewSourceImplemented']
      and not search_policy['customerToolConnected'] and not search_policy['conversationHistoryConnected']
      and not search_policy['playbackRepairConnected'] and search_policy['coordinatorImplemented']
      and search_policy['licensedSourceMergeImplemented'] and not search_policy['nativeRuntimeVerified']
      and all(hashlib.sha256((ROOT/row['path']).read_bytes()).hexdigest()==row['sha256'] for row in search_policy['sourceFiles']))

search_evidence=json.loads((ROOT/'Verification/search-evidence-reference.json').read_text(encoding='utf-8'))
check('Search source attribution and complete output budget have 41 Core tests; 83 reviewed URLs imported without claiming corpus or native completion',
      search_evidence['sourceEvidenceCoreTests']==22 and search_evidence['outputBudgetCoreTests']==19 and search_evidence['coreFailures']==0
      and search_evidence['reviewedRegistryURLs']==83 and search_evidence['registryImportedDeterministically']
      and search_evidence['licensedSourceMergeSourceImplemented'] and search_evidence['completeOutputBudgetSourceImplemented']
      and not search_evidence['customerToolConnected'] and search_evidence['coordinatorImplemented']
      and search_evidence['corpusAdmissionImplemented'] and not search_evidence['nativeRuntimeVerified']
      and all(hashlib.sha256((ROOT/row['path']).read_bytes()).hexdigest()==row['sha256'] for row in search_evidence['sourceFiles']))

corpus_contract=json.loads((ROOT/'Verification/corpus-contract-reference.json').read_text(encoding='utf-8'))
check('Corpus admission, original-query relevance and lease contract have 24 Core tests with separately verified client source and no customer search claim',
      corpus_contract['coreTests']==24 and corpus_contract['coreFailures']==0 and corpus_contract['corpusAdmissionImplemented']
      and corpus_contract['corpusQueryRelevanceImplemented'] and corpus_contract['leaseContractImplemented']
      and corpus_contract['nodeNoticeMatchesAndroid'] and corpus_contract['transportImplemented']
      and corpus_contract['leaseClientImplemented'] and not corpus_contract['customerToolConnected']
      and not corpus_contract['nativeRuntimeVerified'] and not corpus_contract['liveCorpusVerified']
      and all(hashlib.sha256((ROOT/row['path']).read_bytes()).hexdigest()==row['sha256'] for row in corpus_contract['sourceFiles']))

corpus_client=json.loads((ROOT/'Verification/corpus-client-reference.json').read_text(encoding='utf-8'))
corpus_http=json.loads((ROOT/'Verification/corpus-http-harness.json').read_text(encoding='utf-8'))
check('Corpus client lifecycle and HTTP source have 16 Core and 12 URLProtocol fixture tests without Apple/live/customer claims',
      corpus_client['coreTests']==16 and corpus_client['coreFailures']==0 and corpus_client['httpFixtureTests']==12
      and corpus_client['transportImplemented'] and corpus_client['leaseClientImplemented']
      and not corpus_client['customerToolConnected'] and not corpus_client['nativeRuntimeVerified'] and not corpus_client['liveCorpusVerified']
      and corpus_http['testsExecuted']==12 and corpus_http['failures']==0 and not corpus_http['nativeRuntimeVerified'] and not corpus_http['liveHTTPVerified']
      and all(hashlib.sha256((ROOT/row['path']).read_bytes()).hexdigest()==row['sha256'] for v in [corpus_client,corpus_http] for row in v['sourceFiles']))

search_coordinator=json.loads((ROOT/'Verification/search-coordinator-reference.json').read_text(encoding='utf-8'))
check('Search scheduling, receipts and local workflow have 24+5 Core tests without customer or live provider claims',
      search_coordinator['coordinatorCoreTests']==24 and search_coordinator['workflowCoreTests']==5 and search_coordinator['coreFailures']==0
      and search_coordinator['coordinatorImplemented'] and search_coordinator['workflowPlanImplemented']
      and not search_coordinator['customerToolConnected'] and not search_coordinator['nativeRuntimeVerified'] and not search_coordinator['liveProvidersVerified']
      and all(hashlib.sha256((ROOT/row['path']).read_bytes()).hexdigest()==row['sha256'] for row in search_coordinator['sourceFiles']))

github_search=json.loads((ROOT/'Verification/github-search-reference.json').read_text(encoding='utf-8'))
github_http=json.loads((ROOT/'Verification/github-http-harness.json').read_text(encoding='utf-8'))
check('Public GitHub client and anonymous HTTP source have 18 Core and 8 fixture tests without live/native/customer claims',
      github_search['coreTests']==18 and github_search['coreFailures']==0 and github_search['httpFixtureTests']==8
      and github_search['clientImplemented'] and github_search['transportImplemented'] and github_search['coordinatorFixtureConnected']
      and not github_search['customerToolConnected'] and not github_search['nativeRuntimeVerified'] and not github_search['liveGithubVerified']
      and github_http['testsExecuted']==8 and github_http['failures']==0 and not github_http['nativeRuntimeVerified'] and not github_http['liveHTTPVerified']
      and all(hashlib.sha256((ROOT/row['path']).read_bytes()).hexdigest()==row['sha256'] for v in [github_search,github_http] for row in v['sourceFiles']))

regional_search=json.loads((ROOT/'Verification/regional-search-reference.json').read_text(encoding='utf-8'))
check('Regional routing and coordinator local deadline have 19 Core tests without native provider/customer claims',
      regional_search['coreTests']==19 and regional_search['coreFailures']==0 and regional_search['regionalRoutingImplemented']
      and regional_search['typedCurrentRegionBoundary'] and regional_search['coordinatorLocalBudgetCorrected']
      and not regional_search['customerToolConnected'] and not regional_search['localProvidersConnected'] and not regional_search['nativeRuntimeVerified']
      and all(hashlib.sha256((ROOT/row['path']).read_bytes()).hexdigest()==row['sha256'] for row in regional_search['sourceFiles']))

kakao_evidence=json.loads((ROOT/'Verification/kakao-evidence-reference.json').read_text(encoding='utf-8'))
kakao_http=json.loads((ROOT/'Verification/kakao-http-harness.json').read_text(encoding='utf-8'))
check('Kakao request/evidence/broker source has 16 web Core and 19 HTTP fixture tests without customer/live claims',
      kakao_evidence['coreTests']==16 and kakao_evidence['coreFailures']==0 and kakao_evidence['httpFixtureTests']==19
      and kakao_evidence['brokerTransportImplemented'] and kakao_evidence['requestContractImplemented'] and kakao_evidence['webEvidenceParserImplemented'] and kakao_evidence['webEvidenceClientImplemented']
      and kakao_evidence['stableSourceHashVerified'] and not kakao_evidence['legacyDirectKeyTransportImplemented']
      and not kakao_evidence['customerToolConnected'] and not kakao_evidence['nearbyRecommendationConnected'] and not kakao_evidence['nativeRuntimeVerified'] and not kakao_evidence['liveKakaoVerified']
      and kakao_http['testsExecuted']==19 and kakao_http['failures']==0 and not kakao_http['nativeRuntimeVerified'] and not kakao_http['liveHTTPVerified']
      and all(hashlib.sha256((ROOT/row['path']).read_bytes()).hexdigest()==row['sha256'] for v in [kakao_evidence,kakao_http] for row in v['sourceFiles']))

local_places=json.loads((ROOT/'Verification/local-place-evidence-reference.json').read_text(encoding='utf-8'))
check('Registered place/local client/request store has 27 Core and 19 HTTP fixtures without restaurant/customer/native claims',
      local_places['coreTests']==27 and local_places['coreFailures']==0 and local_places['httpFixtureTests']==19
      and local_places['registeredPlacePolicyImplemented'] and local_places['localEvidenceParserImplemented']
      and local_places['localEvidenceClientImplemented'] and local_places['namedAnchorLookupImplemented'] and local_places['requestScopedStoreImplemented']
      and not local_places['restaurantRecommendationImplemented'] and not local_places['customerToolConnected']
      and not local_places['navigationToolConnected'] and not local_places['nativeRuntimeVerified'] and not local_places['liveKakaoVerified']
      and all(hashlib.sha256((ROOT/row['path']).read_bytes()).hexdigest()==row['sha256'] for row in local_places['sourceFiles']))

place_query=json.loads((ROOT/'Verification/place-query-reference.json').read_text(encoding='utf-8'))
check('Place query/nearby/spacing policy has 17 Core tests and dependent HTTP regressions without customer/native claims',
      place_query['coreTests']==17 and place_query['coreFailures']==0 and place_query['placeQueryFormattingImplemented']
      and place_query['currentPlaceIntentImplemented'] and place_query['namedAnchorSplitImplemented'] and place_query['knownWhitespaceRepairImplemented']
      and place_query['generalQueryRegressionVerified'] and not place_query['customerToolConnected'] and not place_query['nativeRuntimeVerified']
      and all(hashlib.sha256((ROOT/row['path']).read_bytes()).hexdigest()==row['sha256'] for row in place_query['sourceFiles']))

restaurant_candidates=json.loads((ROOT/'Verification/restaurant-candidates-reference.json').read_text(encoding='utf-8'))
check('Restaurant candidate scope/branch/parser/client/shortlist has 20 Core and 19 HTTP fixtures with explicit incomplete recommendation scope',
      restaurant_candidates['coreTests']==20 and restaurant_candidates['coreFailures']==0 and restaurant_candidates['kakaoHTTPFixtureTests']==19
      and restaurant_candidates['regionAddressMatchingImplemented'] and restaurant_candidates['reviewBranchMatchingImplemented']
      and restaurant_candidates['restaurantCandidateParserImplemented'] and restaurant_candidates['restaurantClientImplemented']
      and restaurant_candidates['nearestBeforeRankingImplemented'] and restaurant_candidates['sharedRepresentationOrderImplemented']
      and restaurant_candidates['personalizedRankerImplemented'] and not restaurant_candidates['naverProviderParserImplemented']
      and restaurant_candidates['menuExtractionImplemented'] and not restaurant_candidates['customerToolConnected']
      and not restaurant_candidates['nativeRuntimeVerified'] and not restaurant_candidates['liveKakaoVerified']
      and all(hashlib.sha256((ROOT/row['path']).read_bytes()).hexdigest()==row['sha256'] for row in restaurant_candidates['sourceFiles']))

menu_evidence=json.loads((ROOT/'Verification/place-menu-evidence-reference.json').read_text(encoding='utf-8'))
check('Literal menu extraction/branch admission has 28 Core and 19 HTTP fixtures without customer/native/live truth claims',
      menu_evidence['coreTests']==28 and menu_evidence['coreFailures']==0 and menu_evidence['kakaoHTTPFixtureTests']==19
      and menu_evidence['literalMenuExtractionImplemented'] and menu_evidence['branchAdmissionRecomputesMenus'] and menu_evidence['titleMentionRemainsAttributed']
      and not menu_evidence['customerToolConnected'] and not menu_evidence['nativeRuntimeVerified'] and not menu_evidence['liveReviewVerified']
      and all(hashlib.sha256((ROOT/row['path']).read_bytes()).hexdigest()==row['sha256'] for row in menu_evidence['sourceFiles']))

food_evidence=json.loads((ROOT/'Verification/restaurant-food-evidence-reference.json').read_text(encoding='utf-8'))
check('Food reasons/grouped Kakao enrichment: 23 Core and 19 HTTP fixtures without customer/native/live claims',
      food_evidence['coreTests']==23 and food_evidence['coreFailures']==0 and food_evidence['kakaoHTTPFixtureTests']==19
      and food_evidence['foodReasonExtractionImplemented'] and food_evidence['groupedKakaoEnrichmentImplemented'] and food_evidence['actualWebClientIntegrationFixtureVerified']
      and not food_evidence['customerToolConnected'] and not food_evidence['nativeRuntimeVerified'] and not food_evidence['liveReviewVerified']
      and all(hashlib.sha256((ROOT/row['path']).read_bytes()).hexdigest()==row['sha256'] for row in food_evidence['sourceFiles']))

personalized_ranking=json.loads((ROOT/'Verification/personalized-place-ranking-reference.json').read_text(encoding='utf-8'))
check('Anonymous conditions and observed registration ranking: 29 Core tests plus query-policy follow-up; no customer/native claims',
      personalized_ranking['coreTests']==29 and personalized_ranking['coreFailures']==0
      and personalized_ranking['anonymousConstraintBoundaryImplemented'] and personalized_ranking['typedConstraintFormattingImplemented']
      and personalized_ranking['observedFoodScoringImplemented'] and personalized_ranking['registeredBundlePermutationImplemented']
      and personalized_ranking['nearestPoolRankingIntegrationTested'] and personalized_ranking['categoryDisclosurePolicyImplemented']
      and personalized_ranking['originalRequestPreferenceGateImplemented'] and personalized_ranking['preferredQuerySpecializationImplemented']
      and personalized_ranking['explicitFoodQueryFilterImplemented'] and not personalized_ranking['personalGraphConnected']
      and not personalized_ranking['customerToolConnected'] and not personalized_ranking['nativeRuntimeVerified']
      and all(hashlib.sha256((ROOT/row['path']).read_bytes()).hexdigest()==row['sha256'] for row in personalized_ranking['sourceFiles']))

place_context=json.loads((ROOT/'Verification/conversation-place-context-reference.json').read_text(encoding='utf-8'))
check('Place scope, verified selection, query preference and travel policy: 52 Core; customer/native still pending',
      place_context['coreTests']==52 and place_context['contextCoreTests']==34 and place_context['queryAndTravelCoreTests']==18 and place_context['coreFailures']==0
      and all(place_context[key] for key in ['userScopeHistoryPolicyImplemented','verifiedPlaceReferencePolicyImplemented','selectionContinuationImplemented','recentSessionEvidencePolicyImplemented','literalWordingGuardsImplemented','japanTravelIntentImplemented','originalRequestPreferenceGateImplemented','preferredQuerySpecializationImplemented','explicitFoodQueryFilterImplemented'])
      and not any(place_context[key] for key in ['customerHistoryCompositionImplemented','phoneticTranscriptRepairImplemented','travelProviderImplemented','customerToolConnected','nativeRuntimeVerified'])
      and all(hashlib.sha256((ROOT/row['path']).read_bytes()).hexdigest()==row['sha256'] for row in place_context['sourceFiles']))

restaurant_lookup=json.loads((ROOT/'Verification/restaurant-lookup-reference.json').read_text(encoding='utf-8'))
check('Domestic restaurant client pipeline/provider planning/publication: 26 Core and 19 HTTP; customer/native pending',
      restaurant_lookup['coreTests']==26 and restaurant_lookup['coreFailures']==0 and restaurant_lookup['kakaoHTTPFixtureTests']==19
      and all(restaurant_lookup[key] for key in ['locationAwarePlanningImplemented','publicRegionPlanningImplemented','kakaoRestaurantPipelineImplemented','preferenceFallbackImplemented','typedAttemptFailureImplemented','restaurantTicketPublicationImplemented','actualBrokerPipelineFixtureVerified'])
      and not any(restaurant_lookup[key] for key in ['customerToolConnected','nativeRuntimeVerified','liveKakaoVerified','naverProviderParserImplemented','overseasProviderCompositionImplemented'])
      and all(hashlib.sha256((ROOT/row['path']).read_bytes()).hexdigest()==row['sha256'] for row in restaurant_lookup['sourceFiles']))

generic_place=json.loads((ROOT/'Verification/generic-place-lookup-reference.json').read_text(encoding='utf-8'))
check('Generic and named-anchor place continuation: 22 Core and 19 HTTP; customer/document/native pending',
      generic_place['coreTests']==22 and generic_place['coreFailures']==0 and generic_place['kakaoHTTPFixtureTests']==19
      and restaurant_lookup['genericPlaceCompositionImplemented']
      and all(generic_place[key] for key in ['genericLocalContinuationImplemented','namedAnchorContinuationImplemented','sameScopeFallbackImplemented','alignedRegistrationRankingImplemented','ticketPublicationImplemented','actualBrokerContinuationFixtureVerified'])
      and not any(generic_place[key] for key in ['customerToolConnected','nativeRuntimeVerified','liveKakaoVerified','documentCompositionImplemented'])
      and all(hashlib.sha256((ROOT/row['path']).read_bytes()).hexdigest()==row['sha256'] for row in generic_place['sourceFiles']))

public_search_tool=json.loads((ROOT/'Verification/public-search-tool-reference.json').read_text(encoding='utf-8'))
check('Public search executor and confirmed context: 20 Core; native execution unverified',
      public_search_tool['coreTests']==20 and public_search_tool['coreFailures']==0 and public_search_tool['publicSearchIdleDeadlineMS']==39000
      and all(public_search_tool[key] for key in ['publicSearchExecutorImplemented','confirmedUserHistoryImplemented','nearbyOriginalScopePreserved','postLookupExecutionUnknownPreserved','lateResultFencingImplemented','outputBudgetApplied'])
      and public_search_tool['customerHistoryConnected']
      and public_search_tool['customerToolConnected'] and not any(public_search_tool[key] for key in ['nativeRuntimeVerified','liveSearchVerified'])
      and all(hashlib.sha256((ROOT/row['path']).read_bytes()).hexdigest()==row['sha256'] for row in public_search_tool['sourceFiles']))

for search_harness,count in [('search-location-harness',16),('main-public-search-harness',42)]:
    search_adapter=json.loads((ROOT/('Verification/'+search_harness+'.json')).read_text(encoding='utf-8'))
    check(search_harness+': exact App source mock/integration checks; Apple/UI execution unverified',
          search_adapter['testsExecuted']==count and search_adapter['failures']==0
          and not search_adapter['nativeRuntimeVerified'] and search_adapter['customerSearchConnected']==(search_harness=='main-public-search-harness')
          and all(hashlib.sha256((ROOT/row['path']).read_bytes()).hexdigest()==row['sha256'] for row in search_adapter['sourceFiles']))

search_playback=json.loads((ROOT/'Verification/search-playback-reference.json').read_text(encoding='utf-8'))
check('Public search App registration, source UI and search/weather playback guard: 8 Core; native unverified',
      search_playback['coreTests']==8 and search_playback['coreFailures']==0 and search_playback['connectedToolCount']==17
      and all(search_playback[key] for key in ['publicSearchCustomerSourceConnected','searchAndWeatherPlaybackGuardConnected','confirmedHistoryGuardConnected','answerSourcesSourceConnected','nearbyLocationButtonSourceConnected'])
      and not any(search_playback[key] for key in ['nativeRuntimeVerified','liveSearchVerified','UIRendered'])
      and all(hashlib.sha256((ROOT/row['path']).read_bytes()).hexdigest()==row['sha256'] for row in search_playback['sourceFiles']))

conversation_navigation=json.loads((ROOT/'Verification/conversation-navigation-reference.json').read_text(encoding='utf-8'))
check('Conversation navigate_place: 20 Core cases, 18 connected tools; native unverified',
      conversation_navigation['coreTests']==20 and conversation_navigation['coreFailures']==0
      and conversation_navigation['customerNavigationSourceConnected'] and conversation_navigation['connectedToolCount']==18
      and not any(conversation_navigation[key] for key in ['nativeRuntimeVerified','liveNavigationVerified','UIRendered'])
      and all(hashlib.sha256((ROOT/row['path']).read_bytes()).hexdigest()==row['sha256'] for row in conversation_navigation['sourceFiles']))
conversation_walking=json.loads((ROOT/'Verification/conversation-walking-harness.json').read_text(encoding='utf-8'))
check('Actual conversation walking and no-prompt location sources: 14 mock cases',
      conversation_walking['testsExecuted']==14 and conversation_walking['failures']==0 and not conversation_walking['nativeRuntimeVerified']
      and all(hashlib.sha256((ROOT/row['path']).read_bytes()).hexdigest()==row['sha256'] for row in conversation_walking['sourceFiles']))

visual_protocol=json.loads((ROOT/'Verification/visual-analysis-protocol-reference.json').read_text(encoding='utf-8'))
check('Isolated visual protocol: 15 Core tests with async owner checks; native network unverified',
      visual_protocol['coreTests']==15 and visual_protocol['coreFailures']==0
      and visual_protocol['visualProtocolSourceImplemented'] and visual_protocol['isolatedNetworkAdapterSourceImplemented']
      and visual_protocol['customerInspectViewConnected'] and visual_protocol['glassesCaptureConnected']
      and not any(visual_protocol[key] for key in ['nativeRuntimeVerified','liveVisualAnalysisVerified'])
      and all(hashlib.sha256((ROOT/row['path']).read_bytes()).hexdigest()==row['sha256'] for row in visual_protocol['sourceFiles']))

inspect_view=json.loads((ROOT/'Verification/inspect-view-reference.json').read_text(encoding='utf-8'))
check('Customer inspect_view: 31 Core cases, fresh photo and 19 connected tools; native unverified',
      inspect_view['coreTests']==31 and inspect_view['coreFailures']==0 and inspect_view['customerInspectViewConnected']
      and inspect_view['connectedToolCount']==19 and omni_tools['inspectViewToolIdleDeadlineMS']==100000
      and 'MainInspectViewTools(' in app_lifecycle and 'singleCallTools.insert("inspect_view")' in app_lifecycle
      and 'CRPTakePhoto(mode:.modeAirecognition,param:Data())' in media_driver
      and not any(inspect_view[key] for key in ['nativeRuntimeVerified','liveVisualAnalysisVerified','imageIOVerified','UIRendered'])
      and all(hashlib.sha256((ROOT/row['path']).read_bytes()).hexdigest()==row['sha256'] for row in inspect_view['sourceFiles']))
inspect_facade=json.loads((ROOT/'Verification/inspect-view-harness.json').read_text(encoding='utf-8'))
check('Actual capture/normalize/analyze facade: 14 injected-port revocation and retirement cases',
      inspect_facade['testsExecuted']==14 and inspect_facade['failures']==0 and not inspect_facade['nativeRuntimeVerified']
      and all(hashlib.sha256((ROOT/row['path']).read_bytes()).hexdigest()==row['sha256'] for row in inspect_facade['sourceFiles']))

hermes=json.loads((ROOT/'Verification/hermes-contract-reference.json').read_text(encoding='utf-8'))
check('Personalization wire/intent contract: 20 Core cases with exact Android source references',
      hermes['contractTests']==20 and hermes['failures']==0 and hermes['fullCoreTests']==1959
      and all(hashlib.sha256((ROOT/x['path']).read_bytes()).hexdigest()==x['sha256'] for x in hermes['sourceFiles'])
      and all(hashlib.sha256(Path(x['path']).read_bytes()).hexdigest()==x['sha256'] for x in hermes['referenceFiles']))
check('Initial personalization contract checkpoint preserves its original unconnected scope',
      not any(hermes[k] for k in ['customerPersonalizationConnected','transportImplemented','enrollmentPerformed','nativeRuntimeVerified'])
      and hermes['serverRequests']==0 and 'hermes-voice-reference.json' in hermes['followupImplementation'])

hermes_client=json.loads((ROOT/'Verification/hermes-client-reference.json').read_text(encoding='utf-8'))
check('Personalization controller: 24 lifecycle/race/persistence Core cases; settings connected, native unverified',
      hermes_client['coreTests']==24 and hermes_client['coreFailures']==0 and hermes_client['fullCoreTests']==1983
      and hermes_client['settingsSourceConnected'] and hermes_client['transportImplemented']
      and not any(hermes_client[k] for k in ['customerPersonalizationToolsConnected','nativeKeychainVerified','nativeRuntimeVerified','liveServerVerified','UIRendered'])
      and hermes_client['liveServerRequests']==0
      and all(hashlib.sha256((ROOT/x['path']).read_bytes()).hexdigest()==x['sha256'] for x in hermes_client['sourceFiles']))
hermes_http=json.loads((ROOT/'Verification/hermes-http-harness.json').read_text(encoding='utf-8'))
check('Actual private Hermes HTTP/controller sources: 13 bounded URLProtocol fixtures, no live service',
      hermes_http['testsExecuted']==13 and hermes_http['failures']==0 and not hermes_http['liveHTTPVerified']
      and not hermes_http['nativeRuntimeVerified']
      and all(hashlib.sha256((ROOT/x['path']).read_bytes()).hexdigest()==x['sha256'] for x in hermes_http['sourceFiles']))
hermes_card=(ROOT/'App/Features/Settings/HermesPersonalizationCard.swift').read_text(encoding='utf-8')
hermes_credentials=(ROOT/'App/Services/PhoneHermesCredentials.swift').read_text(encoding='utf-8')
check('Personalization settings use existing Android theme and per-device non-syncing Keychain source',
      'HermesPersonalizationCard(model:personalization)' in (ROOT/'App/RootView.swift').read_text(encoding='utf-8')
      and 'self.personalization = personalization ?? PhoneHermesPersonalization()' in (ROOT/'App/Features/FeatureWorkspace.swift').read_text(encoding='utf-8')
      and 'TanosiRaisedSurface()' in hermes_card and '서버 개인화 · 기기별 선택' in hermes_card
      and 'kSecAttrAccessibleWhenUnlockedThisDeviceOnly' in hermes_credentials and 'kSecAttrSynchronizable as String:false' in hermes_credentials
      and all(hashlib.sha256(Path(x['path']).read_bytes()).hexdigest()==x['sha256'] for x in hermes_client['referenceFiles']))

hermes_voice=json.loads((ROOT/'Verification/hermes-voice-reference.json').read_text(encoding='utf-8'))
check('Personalization voice: 15 Core plus delete regression, fresh conditional three-tool registration',
      hermes_voice['coreTests']==15 and hermes_voice['controllerRegressionTestsAdded']==1 and hermes_voice['fullCoreTests']==1999
      and hermes_voice['coreFailures']==0 and hermes_voice['customerPersonalizationToolsConnected']
      and len(omni_tools['connectedToolNames'])==23 and len(omni_tools['baseToolNames'])==20
      and set(omni_tools['conditionalToolNames'])=={'read_personalization','remember_interest','prepare_personalized_sources'}
      and set(omni_tools['connectedToolNames'])==set(omni_tools['baseToolNames']+omni_tools['conditionalToolNames'])
      and all(hashlib.sha256((ROOT/x['path']).read_bytes()).hexdigest()==x['sha256'] for x in hermes_voice['sourceFiles']))
hermes_voice_app=json.loads((ROOT/'Verification/hermes-voice-harness.json').read_text(encoding='utf-8'))
check('Actual App models: original 19 lifecycle/consent/memory/preview plus 60 audio/router/socket-loop mock cases',
      hermes_voice_app['testsExecuted']==134 and hermes_voice_app['failures']==0 and not hermes_voice_app['nativeRuntimeVerified']
      and not hermes_voice_app['liveHTTPVerified']
      and all(hashlib.sha256((ROOT/x['path']).read_bytes()).hexdigest()==x['sha256'] for x in hermes_voice_app['sourceFiles']))
check('Personalization voice preserves Android references and distinguishes unfinished event/onboarding/live scope',
      hermes_voice['readinessSourceConnected'] and hermes_voice['consentRevocationStopsVoiceSourceConnected']
      and not any(hermes_voice[k] for k in ['featureEventsConnected','onboardingConsentConnected','preparedSourcesUsedBySearch','nativeRuntimeVerified','nativeKeychainVerified','liveServerVerified','UIRendered'])
      and hermes_voice['liveServerRequests']==0
      and all(hashlib.sha256(Path(x['path']).read_bytes()).hexdigest()==x['sha256'] for x in hermes_voice['referenceFiles']))

hermes_transient=json.loads((ROOT/'Verification/hermes-transient-reference.json').read_text(encoding='utf-8'))
check('Android worker outages preserve verified consent; invalid receipts/auth still revoke; 4 new Core, 13 HTTP and 9 App cases',
      hermes_transient['addedCoreTests']==4 and hermes_transient['fullCoreTests']==2003 and hermes_transient['failures']==0
      and hermes_transient['workerTransientFailuresPreserveConsent'] and not hermes_transient['mutationFailuresPreserveConsent']
      and hermes_transient['authConflictAndMalformedResponsesInvalidate'] and not hermes_transient['nativeRuntimeVerified']
      and not hermes_transient['liveServerVerified'] and hermes_transient['liveServerRequests']==0
      and all(hashlib.sha256((ROOT/x['path']).read_bytes()).hexdigest()==x['sha256'] for x in hermes_transient['sourceFiles'])
      and all(hashlib.sha256(Path(x['path']).read_bytes()).hexdigest()==x['sha256'] for x in hermes_transient['referenceFiles']))

hermes_events=json.loads((ROOT/'Verification/hermes-events-reference.json').read_text(encoding='utf-8'))
check('Android feature/search-domain metadata: 18 Core cases, bounded nonblocking queue, original consent and foreground priority',
      hermes_events['coreTests']==18 and hermes_events['fullCoreTests']==2021 and hermes_events['failures']==0
      and all(hermes_events[k] for k in ['featureEventsConnected','searchDomainEventsConnected','voiceNeverWaitsForEventWrite','eventsSurviveAcceptedAudioHandoff','searchDomainsRequireSeparateConsent','foregroundToolsWaitForPhysicalEventRetirement','foregroundToolsUseFreshDataEpoch','foregroundToolsPrecedeQueuedEvents'])
      and hermes_events['maximumPendingEvents']==64 and not hermes_events['rawQuestionsUploaded'] and not hermes_events['argumentsUploaded']
      and all(hashlib.sha256((ROOT/x['path']).read_bytes()).hexdigest()==x['sha256'] for x in hermes_events['sourceFiles']))
check('Event composition wraps phone-flow routing and uses shared app metadata owner; native/onboarding/source-use still unverified',
      'events:workspace.personalization.events' in (ROOT/'App/TanosiApp.swift').read_text(encoding='utf-8')
      and 'personalization.tracking(MainCommunicationRouter(base:combined,communication:communicationTools))' in (ROOT/'App/TanosiApp.swift').read_text(encoding='utf-8')
      and 'events = HermesFeatureEvents(service:service)' in (ROOT/'App/Services/PhoneHermesPersonalization.swift').read_text(encoding='utf-8')
      and not any(hermes_events[k] for k in ['nativeRuntimeVerified','liveServerVerified','UIRendered','onboardingConsentConnected','preparedSourcesUsedBySearch'])
      and hermes_events['liveServerRequests']==0
      and all(hashlib.sha256(Path(x['path']).read_bytes()).hexdigest()==x['sha256'] for x in hermes_events['referenceFiles']))

consent=json.loads((ROOT/'Verification/personalization-onboarding-reference.json').read_text(encoding='utf-8'))
check('First-use consent: 18 Core cases, 2 actual App model mocks, durable decline and no render-time enrollment',
      consent['coreTests']==18 and consent['fullCoreTests']==2039 and consent['failures']==0 and consent['onboardingAppModelMockTests']==2
      and consent['declineRequiresDurableLocalOff'] and not consent['renderingStartsNetwork']
      and all(hashlib.sha256((ROOT/x['path']).read_bytes()).hexdigest()==x['sha256'] for x in consent['sourceFiles']))
check('Consent follows guide and shares settings/voice owner; workspace begins only after resolved choice',
      consent['afterFirstUseGuide'] and consent['onboardingConsentConnected'] and consent['sharedPersonalizationOwner']
      and not consent['workspaceCreatedBeforeDecision']
      and 'FirstUseGate { PersonalizationConsentGate' in (ROOT/'App/TanosiApp.swift').read_text(encoding='utf-8')
      and 'FeatureWorkspace(personalization:personalization)' in (ROOT/'App/TanosiApp.swift').read_text(encoding='utf-8'))
check('Android consent disclosure and design tokens source-matched; native screen/backup/Keychain still unverified',
      len(consent['matchedParagraphs'])==6 and consent['headlineSize']==26 and consent['horizontalPadding']==24
      and consent['verticalPadding']==28 and consent['sectionSpacing']==16 and consent['buttonMinimumHeight']==52
      and not any(consent[k] for k in ['nativeRuntimeVerified','UIRendered','liveServerVerified','backupExclusionRuntimeVerified','preparedSourcesUsedBySearch'])
      and consent['liveServerRequests']==0
      and all(hashlib.sha256(Path(x['path']).read_bytes()).hexdigest()==x['sha256'] for x in consent['referenceFiles']))

hermes_search=json.loads((ROOT/'Verification/hermes-search-reference.json').read_text(encoding='utf-8'))
check('Prepared search: 18 Core cases, 12 actual App search mocks and current source/reference hashes',
      hermes_search['coreTests']==18 and hermes_search['fullCoreTests']==2057 and hermes_search['failures']==0 and hermes_search['publicSearchAppMockTests']==12
      and all(hashlib.sha256((ROOT/x['path']).read_bytes()).hexdigest()==x['sha256'] for x in hermes_search['sourceFiles'])
      and all(hashlib.sha256(Path(x['path']).read_bytes()).hexdigest()==x['sha256'] for x in hermes_search['referenceFiles']))
check('Prepared corpus preserves primary public search and anonymous fallback under the captured consent session',
      all(hermes_search[k] for k in ['preparedSourcesUsedBySearch','primaryPublicSearchPreserved','anonymousCorpusFallbackPreserved','requiresCapturedConsentSession'])
      and 'PhoneMainPublicSearch.live(installationID:LiveVoiceConversation.installationID(),personalization:personalization,publicSearchConsent:deviceConfirmation.publicSearchConsent,access:publicReadAccess)' in re.sub(r'\s+','',(ROOT/'App/TanosiApp.swift').read_text(encoding='utf-8')))
check('Concurrent actual worker context is bounded to 1.5 seconds and retains physical ownership; native remains unverified',
      hermes_search['contextDeadlineMS']==1500 and all(hermes_search[k] for k in ['workerReadConcurrentWithPublicSearch','requiresActualVerifiedWorkerReceipt','physicalOwnerRetainedAfterDeadline'])
      and not hermes_search['nativeRuntimeVerified'] and not hermes_search['liveServerVerified'] and hermes_search['liveServerRequests']==0)

guide_type=json.loads((ROOT/'Verification/guide-typography-reference.json').read_text(encoding='utf-8'))
check('First-use guide six Android typography roles and flow spacing source-matched; text/state preserved, rendering pending',
      len(guide_type['roles'])==6 and guide_type['textAndStatePreserved'] and guide_type['dynamicTypePerRole'] and guide_type['pageDotPadding']==4
      and not any(guide_type[k] for k in ['nativeRuntimeVerified','UIRendered','pixelParityVerified','lineHeightParityVerified'])
      and all(hashlib.sha256((ROOT/x['path']).read_bytes()).hexdigest()==x['sha256'] for x in guide_type['sourceFiles'])
      and all(hashlib.sha256(Path(x['path']).read_bytes()).hexdigest()==x['sha256'] for x in guide_type['referenceFiles']))

memory_ref=json.loads((ROOT/'Verification/conversation-memory-reference.json').read_text(encoding='utf-8'))
check('Conversation memory: 23 Core and 3 new voice App cases; exact current source and Android reference hashes',
      memory_ref['coreTests']==23 and memory_ref['fullCoreTests']==2080 and memory_ref['failures']==0 and memory_ref['newVoiceMemoryMockTests']==3
      and all(hashlib.sha256((ROOT/x['path']).read_bytes()).hexdigest()==x['sha256'] for x in memory_ref['sourceFiles'])
      and all(hashlib.sha256(Path(x['path']).read_bytes()).hexdigest()==x['sha256'] for x in memory_ref['referenceFiles']))
check('Shared stored conversation projection restores 4 pairs, 12 older topics, 6000-unit session reference; customer list hidden',
      memory_ref['recordsReadLimit']==24 and memory_ref['recentPairs']==4 and memory_ref['olderTopicLimit']==12 and memory_ref['referenceUTF16Limit']==6000
      and all(memory_ref[k] for k in ['sharedLibraryStorage','restoresTimeline','readMemoryConnected','customerHistoryListHidden']))
check('Completed/drained memory writes survive stop, exclude preview/phone/Google; native and wider context remain unverified',
      all(memory_ref[k] for k in ['waitsForPlaybackDrain','acceptedWritesSurviveVoiceStop','previewRestoreAndWriteExcluded','previewToolReadExcluded','phoneAndGooglePlacesExcluded'])
      and not any(memory_ref[k] for k in ['nativeRuntimeVerified','liveVoiceVerified','rollingStateSummarizerImplemented','fullPersonalContextGraphImplemented']))

weather_search=json.loads((ROOT/'Verification/weather-search-fallback-reference.json').read_text(encoding='utf-8'))
check('Weather search fallback: 23 new Core and 4 App cases; source and Android reference hashes current',
      weather_search['coreTests']==23 and weather_search['fullCoreTests']==2103 and weather_search['newAppMockTests']==4 and weather_search['failures']==0
      and all(hashlib.sha256((ROOT/x['path']).read_bytes()).hexdigest()==x['sha256'] for x in weather_search['sourceFiles'])
      and all(hashlib.sha256(Path(x['path']).read_bytes()).hexdigest()==x['sha256'] for x in weather_search['referenceFiles']))
check('Weather fallback preserves failure/access/ownership and scoped exact-message protection',
      all(weather_search[k] for k in ['sourceConnected','primarySuccessSkipsSearch','permissionAndFixFailureExcluded','namedAndFutureDatesExcluded','explicitTodayIncluded','primaryFailurePreserved','finalAccessRechecked','physicalOwnershipPreserved','regionalQueryOnly','protectedReceiptExceptionScoped']))
check('Weather uses Android 50-second budget; current/today search bounded; native and prefetch pending',
      weather_search['toolDeadlineMS']==50000 and weather_search['currentSearchBudgetMS']==37000 and weather_search['todaySearchBudgetMS']==20000
      and not any(weather_search[k] for k in ['periodicPrefetchConnected','nativeRuntimeVerified','liveSearchVerified']))

prefetch=json.loads((ROOT/'Verification/weather-prefetch-reference.json').read_text(encoding='utf-8'))
prefetch_app=json.loads((ROOT/'Verification/weather-prefetch-harness.json').read_text(encoding='utf-8'))
check('Weather prefetch: 16 Core and 23 exact App mock cases, current source and Android reference hashes',
      prefetch['coreTests']==16 and prefetch['fullCoreTests']==2119 and prefetch['appMockTests']==23 and prefetch_app['testsExecuted']==23 and prefetch_app['failures']==0
      and all(hashlib.sha256((ROOT/x['path']).read_bytes()).hexdigest()==x['sha256'] for x in prefetch['sourceFiles']+prefetch_app['sourceFiles'])
      and all(hashlib.sha256(Path(x['path']).read_bytes()).hexdigest()==x['sha256'] for x in prefetch['referenceFiles']))
check('Weather prefetch uses five passive location sources and granted in-memory precision with shared cache and late-write fencing',
      len(prefetch['locationSources'])==5 and all(prefetch[k] for k in ['sourceConnected','usesExistingLocationsOnly','grantedPrecisionInMemory','coldLaunchWithoutFixSkipped','forceProviderRefresh','sharedForegroundCache','cacheReplacementChecked','permissionRecheckedAfterFetch','expirationCompletesOnce','physicalOwnerRetainedAfterExpiry','lateWritesFenced'])
      and not prefetch['preciseLocationPersisted'])
check('OS weather scheduling preserves pending requests and one-hour minimum; network/power gates; native execution unverified',
      prefetch['refreshIntervalSeconds']==3600 and prefetch['retryEarliestSeconds']==30
      and all(prefetch[k] for k in ['registeredAtLaunch','uniquePendingRequestKept','requiresNetwork','lowPowerSkipped','knownLowBatterySkipped'])
      and not any(prefetch[k] for k in ['requiresExternalPower','nativeRuntimeVerified','liveHTTPVerified','exactHourlyExecutionGuaranteed'])
      and 'WeatherPrefetchBackground.shared.register()' in (ROOT/'App/Services/WalkingNotifications.swift').read_text(encoding='utf-8'))

rolling=json.loads((ROOT/'Verification/rolling-conversation-state-reference.json').read_text(encoding='utf-8'))
check('Rolling conversation state: 22 Core and 7 new runtime mocks; current sources and Android reference hashes',
      rolling['coreTests']==22 and rolling['fullCoreTests']==2141 and rolling['runtimeAppMockTests']==38 and rolling['newRuntimeMockTests']==7 and rolling['failures']==0
      and all(hashlib.sha256((ROOT/x['path']).read_bytes()).hexdigest()==x['sha256'] for x in rolling['sourceFiles'])
      and all(hashlib.sha256(Path(x['path']).read_bytes()).hexdigest()==x['sha256'] for x in rolling['referenceFiles']))
check('Rolling state keeps Android 120/200 UTF16 bounds, 4-second quiet delay, 24h origin gate and completed/drained exclusions',
      rolling['summaryUTF16Limit']==120 and rolling['turnUTF16Limit']==200 and rolling['quietDelayMS']==4000 and rolling['stateTTLSeconds']==86400
      and all(rolling[k] for k in ['sourceConnected','e2bOnly','noModelDownloadOrNetworkFallback','previousStatePreservedOnFailure','completedDrainedPairsOnly','previewAndCommunicationExcluded','liveAndEvaluationOriginsSeparated','invalidStoredBytesRetainedButIgnored']))
check('Rolling inference cancellation is request-scoped and physically owned; online prompt unchanged; local/native completion remains pending',
      all(rolling[k] for k in ['newSpeechCancels','newSessionCancels','screenAndBackgroundCancel','requestScopedNativeCancellation','physicalOwnerRetained','lateSaveFenced','mainOnlinePromptUnchanged','localVoiceMergePolicyImplemented'])
      and not any(rolling[k] for k in ['localVoiceConsumerConnected','nativeRuntimeVerified','realModelInferenceVerified','fullPersonalContextGraphImplemented']))

voice_preview=json.loads((ROOT/'Verification/voice-preview-reference.json').read_text(encoding='utf-8'))
check('Preview actual App protocol declares zero tools, freezes before permission and preserves normal registration: 19 mocks',
      voice_preview['appMockTests']==19 and voice_preview['additionalAppMockTests']==5 and voice_preview['failures']==0
      and all(voice_preview[k] for k in ['previewDeclaresZeroTools','previewSkipsProfileAndConversationIO','previewFrozenBeforePermission','previewResnapshottedPerStart','normalBaseToolsPreserved','stoppedProtocolHasNoTools','unexpectedToolCallRejected','customerDemoRemainsOffline']))
check('Preview review and unchanged Core are current; no native/WSS success claim',
      not any(voice_preview[k] for k in ['coreChanged','nativeRuntimeVerified','liveWSSVerified']) and voice_preview['fullCoreTests']==2141
      and all(hashlib.sha256((ROOT/x['path']).read_bytes()).hexdigest()==x['sha256'] for x in voice_preview['sourceFiles'])
      and all(hashlib.sha256(Path(x['path']).read_bytes()).hexdigest()==x['sha256'] for x in voice_preview['referenceFiles']))

translation_audio=json.loads((ROOT/'Verification/translation-audio-harness.json').read_text(encoding='utf-8'))
translation_retirement=json.loads((ROOT/'Verification/translation-audio-retirement-reference.json').read_text(encoding='utf-8'))
check('Actual complete translation audio adapter: 10 mocks include two real Core coordinator lease barriers',
      translation_audio['testsExecuted']==10 and translation_audio['failures']==0 and not translation_audio['nativeRuntimeVerified']
      and translation_retirement['coordinatorIntegrationCases']==2 and translation_retirement['adapterCases']==8
      and all(hashlib.sha256((ROOT/x['path']).read_bytes()).hexdigest()==x['sha256'] for x in translation_audio['sourceFiles']))
check('Translation deactivation failure/cancel/start failure retain ownership until physical retirement; native execution unverified',
      all(translation_retirement[k] for k in ['nativeDeactivationFailureRetainsOwnership','cancelledStopStillRetires','concurrentStopSharesBarrier','inputStopsBeforeDeactivation','playerReleaseBeforeDeactivation','failedStartRetainsOwner','failedActivationDoesNotDeactivate','latePermissionFenced','realCoordinatorLeaseTested'])
      and not any(translation_retirement[k] for k in ['coreChanged','nativeRuntimeVerified','realA2DPVerified'])
      and all(hashlib.sha256((ROOT/x['path']).read_bytes()).hexdigest()==x['sha256'] for x in translation_retirement['sourceFiles']))

main_audio=json.loads((ROOT/'Verification/main-audio-ports-reference.json').read_text(encoding='utf-8'))
glasses_output=json.loads((ROOT/'Verification/glasses-output-harness.json').read_text(encoding='utf-8'))
check('Main glasses input: 23 Core cases, exact SDK factory and Android reference source hashes',
      main_audio['coreTests']==23 and main_audio['fullCoreTests']==2164 and main_audio['failures']==0
      and all(hashlib.sha256((ROOT/x['path']).read_bytes()).hexdigest()==x['sha256'] for x in main_audio['sourceFiles'])
      and all(hashlib.sha256(Path(x['path']).read_bytes()).hexdigest()==x['sha256'] for x in main_audio['referenceFiles']))
check('Main capture preserves pending-link no-fallback, exact target, bounded PCM and tool suspension retirement',
      main_audio['inputPendingPolls']==30 and main_audio['inputPendingPollMS']==200 and main_audio['startPCMByteLimit']==32000
      and all(main_audio[k] for k in ['failedConnectionDoesNotSelectPhone','exactTargetFenced','mediaLeaseUntilStopAndStartRetire','toolSuspensionAndFreshResumeImplemented','suppressionDropsRatherThanReplays','realDNSCaptureCorePipelineTested','appSDKFactorySourceImplemented']))
check('Actual glasses output: 13 mocks, exact A2DP route, no phone capture, bounded queue and retained deactivation ownership',
      glasses_output['testsExecuted']==18 and glasses_output['failures']==0 and not glasses_output['nativeRuntimeVerified']
      and main_audio['outputQueueByteLimit']==192000
      and all(main_audio[k] for k in ['exactA2DPOutputUIDRequired','outputHasNoPhoneMicrophone','outputRouteLossSealsQueue','outputDeactivationFailureRetainsOwnership'])
      and all(hashlib.sha256((ROOT/x['path']).read_bytes()).hexdigest()==x['sha256'] for x in glasses_output['sourceFiles']))
check('Main audio ports do not claim customer/socket/button/native completion',
      not any(main_audio[k] for k in ['customerMainVoiceConnected','mainOutputChoiceUIConnected','hardwareButtonConnected','nativeRuntimeVerified','realA2DPAcousticsVerified','vendorDecoderDrainVerified']))

main_audio_integration=json.loads((ROOT/'Verification/main-audio-integration-reference.json').read_text(encoding='utf-8'))
check('Main voice customer source wiring: SDK factory, output selection and current reviewed source/reference hashes',
      all(main_audio_integration[k] for k in ['customerMainVoiceSourceConnected','outputChoiceUISourceConnected','actualSDKFactoryConnected','phonePermissionSkippedForGlasses','exactA2DPUserAttribution','noAutomaticPhoneFallback'])
      and all(hashlib.sha256((ROOT/x['path']).read_bytes()).hexdigest()==x['sha256'] for x in main_audio_integration['sourceFiles'])
      and all(hashlib.sha256(Path(x['path']).read_bytes()).hexdigest()==x['sha256'] for x in main_audio_integration['referenceFiles']))
check('Actual main audio loop: 40 App mock cases, 13 output mocks and 32 SDK driver mocks; unchanged full Core',
      main_audio_integration['voiceAppMockTests']==40 and main_audio_integration['addedAudioIntegrationMockTests']==21
      and main_audio_integration['glassesOutputMockTests']==13 and main_audio_integration['vendorDriverMockTests']==32
      and not main_audio_integration['coreChanged'] and main_audio_integration['fullCoreTests']==2164 and main_audio_integration['coreSourceHashes']==292
      and main_audio_integration['failures']==0 and main_audio_integration['physicalPlaybackTailMS']==200)
check('Main audio input/ownership: first PCM, response echo gate, async restart/heartbeat, media handoff and scoped retirement',
      all(main_audio_integration[k] for k in ['firstSDKPCMForwarded','inputResponseEchoGate','asyncCaptureRestartKeepsHeartbeat','onePhoneWatchdogRetryTested','idleReconnectPreservesCapture','toolSuspendBeforeMediaAcquisition','resumeOnlyAfterAnswerAndDeviceAvailable','storedMediaAvailabilityProjectionChecked','stopWaitsForNativeRetirement','borrowedCueRetainsSession','cancelledChoiceCannotRetireNewSession']))
check('Main voice source integration does not claim native/live/socket/button/background/independent-output completion',
      main_audio_integration['testOnlyInMemorySocket'] and main_audio_integration['syntheticCredentialsOnly'] and main_audio_integration['liveNetworkRequests']==0
      and not any(main_audio_integration[k] for k in ['independentPhoneInputGlassesOutputConnected','hardwareButtonConnected','mainVoiceBackgroundParity','packagedVoiceEnabled','nativeRuntimeVerified','liveWSSVerified','UIRendered','realA2DPAcousticsVerified']))

independent_output=json.loads((ROOT/'Verification/main-independent-output-reference.json').read_text(encoding='utf-8'))
phone_audio_mock=json.loads((ROOT/'Verification/phone-conversation-audio-harness.json').read_text(encoding='utf-8'))
check('Independent initial routing review remains covered by current 56 App and 30 phone adapter mocks',
      independent_output['voiceAppMockTests']==48 and independent_output['additionalVoiceMockTests']==8
      and independent_output['phoneAudioAppMockTests']==21 and phone_audio_mock['testsExecuted']==33
      and independent_output['failures']==0 and phone_audio_mock['failures']==0 and not phone_audio_mock['nativeRuntimeVerified']
      and all(hashlib.sha256((ROOT/x['path']).read_bytes()).hexdigest()==x['sha256'] for v in [independent_output,phone_audio_mock] for x in v['sourceFiles'])
      and all(hashlib.sha256(Path(x['path']).read_bytes()).hexdigest()==x['sha256'] for x in independent_output['referenceFiles']))
check('Independent output attribution preserves frozen phone input, explicit phone choice and exact built-in/A2DP IDs',
      all(independent_output[k] for k in ['independentPhoneInputGlassesOutputSourceConnected','initialOutputChoiceUISourceConnected','phoneInputFrozenAcrossBLEChange','glassesAttributionRequiresExactCurrentUID','phoneSpeakerChoiceExplicit','glassesInputCannotFallBackToPhoneOutput','builtInMicrophoneWithA2DP','phoneSpeakerRetainsVoiceChat','a2dpModeUsesDefault','uniqueInputAndOutputRequired']))
check('Independent output enforces playback/input route validation, actual completion tail and retained native ownership',
      independent_output['playbackQueueBudgetBytes']==192000 and independent_output['physicalPlaybackTailMS']==200
      and all(independent_output[k] for k in ['inputMailboxExactSourceTested','phoneA2DPEchoAdmissionConnected','failedRouteStopsBeforeNextEnqueue','routeNotificationSealsCaptureAndPlayback','deactivationFailureRetainsOwnership','staleStartCannotDeactivateNewSession','borrowedCueRetainsSession']))
check('Independent output is initial routing only; no response-boundary/native/button/background/live completion claim',
      independent_output['initialIndependentRoutingImplemented'] and not independent_output['coreChanged'] and independent_output['fullCoreTests']==2164
      and independent_output['coreSourceHashes']==292 and independent_output['liveNetworkRequests']==0
      and not any(independent_output[k] for k in ['responseBoundaryOutputPromotionImplemented','hardwareButtonConnected','mainVoiceBackgroundParity','packagedVoiceEnabled','nativeRuntimeVerified','realMicrophoneCaptureVerified','realA2DPAcousticsVerified','liveWSSVerified','UIRendered']))

response_output=json.loads((ROOT/'Verification/main-response-output-reference.json').read_text(encoding='utf-8'))
check('Response-boundary output promotion: actual App56/phone30, unchanged Core and current review/reference hashes',
      response_output['voiceAppMockTests']==56 and response_output['additionalVoiceMockTests']==8
      and response_output['phoneAudioAppMockTests']==30 and response_output['additionalPhoneAudioMockTests']==9 and response_output['failures']==0
      and response_output['fullCoreTests']==2164 and response_output['coreSourceHashes']==292 and not response_output['coreChanged']
      and all(hashlib.sha256((ROOT/x['path']).read_bytes()).hexdigest()==x['sha256'] for x in response_output['sourceFiles'])
      and all(hashlib.sha256(Path(x['path']).read_bytes()).hexdigest()==x['sha256'] for x in response_output['referenceFiles']))
check('New response latches glasses output, preserves phone input and retires previous playback without late completion corruption',
      all(response_output[k] for k in ['responseBoundaryOutputPromotionSourceConnected','connectingBLEAndReadyBLETrigger','OSSelectedA2DPCandidateTrigger','phoneInputTypePreserved','glassesExpectationLatched','noPhoneChoiceAfterPromotionLatch','previousResponseQueueRetiredAtEveryBoundary','previousPlaybackCompletionFenced','playingAnswerNeverPromotedMidstream']))
check('Output attribution is bounded and supervised; pending output preserves input but forbids borrowed cue',
      response_output['responseAttributionDeadlineMS']==15000
      and all(response_output[k] for k in ['replyAudioWaitsForAttribution','heartbeatDuringPromotionTested','cancelledPromotionDropsQueuedTransportReply','inFlightCaptureRestartAwaited','failedPromotionClosesReadyGate','quietUnattributedOutputKeepsPhoneInput','microphoneContinuityRemainsEnabled','borrowedNavigationOutputBlockedWhileUnattributed','oldPhoneTapRetiredBeforeRebuild','nativeOwnershipKeptAcrossPromotion']))
check('Response routing makes no native transport/acoustic/live/button/background/startup-notice completion claim',
      response_output['syntheticCredentialsOnly'] and response_output['inMemorySocketOnly'] and response_output['liveNetworkRequests']==0
      and not any(response_output[k] for k in ['nativeRuntimeVerified','realBLEVerified','realA2DPAcousticsVerified','nativeTransportBufferingVerified','liveWSSVerified','UIRendered','hardwareButtonConnected','mainVoiceBackgroundParity','mainStartupNoticeConnected','packagedVoiceEnabled']))

recovered_speech=json.loads((ROOT/'Verification/recovered-speech-reference.json').read_text(encoding='utf-8'))
check('Recovered speech: App67 exact-source tests, unchanged Core2164 and reviewed source/reference hashes',
      recovered_speech['voiceAppMockTests']==67 and recovered_speech['additionalVoiceMockTests']==11 and recovered_speech['failures']==0
      and recovered_speech['fullCoreTests']==2164 and recovered_speech['coreSourceHashes']==292 and not recovered_speech['coreChanged']
      and all(hashlib.sha256((ROOT/x['path']).read_bytes()).hexdigest()==x['sha256'] for x in recovered_speech['sourceFiles'])
      and all(hashlib.sha256(Path(x['path']).read_bytes()).hexdigest()==x['sha256'] for x in recovered_speech['referenceFiles']))
check('Recovered speech gates protocol consumers on actual current PCM and fresh VAD',
      all(recovered_speech[k] for k in ['recoveredTransportRequiresSuccessfulPCM','recoveredTransportRequiresNewVAD','admissionBeforeProtocolAndConsumers','oldTransportSendCannotProveNewPCM','queuedControlAndCapturedPCMNotProof']))
check('Recovered onset grace is bounded to actual PCM in flight; stop/recovery/errors remain handled',
      recovered_speech['inFlightGraceMS']==100 and all(recovered_speech[k] for k in ['onlyActualPCMInFlightWaited','expiredOnsetNotReplayed','stopAndRepeatedRecoveryResetProof','readyAndProviderFailureStillHandled','initialConversationUnchanged']))
check('Recovered speech verification makes no native/socket/acoustic/render completion claim',
      recovered_speech['syntheticCredentialsOnly'] and recovered_speech['inMemorySocketOnly'] and recovered_speech['liveNetworkRequests']==0
      and not any(recovered_speech[k] for k in ['nativeRuntimeVerified','liveWSSVerified','realBLEVerified','realA2DPAcousticsVerified','UIRendered','packagedVoiceEnabled']))

main_notice=json.loads((ROOT/'Verification/main-startup-notice-reference.json').read_text(encoding='utf-8'))
check('Main startup notice assets exactly match Android originals and reviewed App79/phone31 source hashes',
      main_notice['voiceAppMockTests']==79 and main_notice['additionalVoiceMockTests']==12 and main_notice['phoneAudioAppMockTests']==31 and main_notice['additionalPhoneAudioMockTests']==1 and main_notice['failures']==0
      and len(main_notice['assets'])==2 and all((ROOT/x['path']).stat().st_size==x['bytes'] and hashlib.sha256((ROOT/x['path']).read_bytes()).hexdigest()==x['sha256']==hashlib.sha256(Path(x['source']).read_bytes()).hexdigest() for x in main_notice['assets'])
      and all(hashlib.sha256((ROOT/x['path']).read_bytes()).hexdigest()==x['sha256'] for x in main_notice['sourceFiles'])
      and all(hashlib.sha256(Path(x['path']).read_bytes()).hexdigest()==x['sha256'] for x in main_notice['referenceFiles']))
check('Main notices precede broker/capture, skip preview/recovery and never substitute phone output',
      all(main_notice[k] for k in ['preparingBeforeBrokerConnected','greetingBeforeCaptureConnected','previewSkipsNotices','idleRecoveryDoesNotReplay','exactAttributedA2DPOnly','noPhoneNoticeFallback','noNoticeCaptureTap','missingAssetSkipped','heartbeatDuringGreetingTested']) and main_notice['initialConnectionDeadlineMS']==28000)
check('Main notice bounded PCM waits for actual completion, native release and cancellation-independent physical tail',
      all(main_notice[k] for k in ['actualPlaybackCompletionAwaited','nativeDeactivationRetryRetainsLease','cancelledNoticeSerialRetirement','staleCompletionFenced'])
      and main_notice['physicalTailMS']==250 and main_notice['maximumPCMBytes']==336000 and main_notice['chunkPCMBytes']==9600 and main_notice['queueBudgetPCMBytes']==192000 and main_notice['playbackDeadlineMS']==7000)
check('Main startup notices do not claim Apple/device/live/remaining button/background completion',
      main_notice['syntheticCredentialsOnly'] and main_notice['inMemorySocketOnly'] and main_notice['liveNetworkRequests']==0
      and not any(main_notice[k] for k in ['nativeRuntimeVerified','realBLEVerified','realA2DPAcousticsVerified','liveWSSVerified','UIRendered','packagedVoiceEnabled','hardwareButtonConnected','mainVoiceBackgroundParity']))

button_upload=json.loads((ROOT/'Verification/button-upload-reference.json').read_text(encoding='utf-8'))
button_harness=json.loads((ROOT/'Verification/button-upload-harness.json').read_text(encoding='utf-8'))
check('Completed button upload exact source passes14 mocked clock/send tests with reviewed project/source hashes',
      button_harness['testsExecuted']==14 and button_harness['failures']==0 and button_upload['testsExecuted']==14 and button_upload['failures']==0
      and all(hashlib.sha256((ROOT/x['path']).read_bytes()).hexdigest()==x['sha256'] for v in [button_upload,button_harness] for x in v['sourceFiles'])
      and all(hashlib.sha256(Path(x['path']).read_bytes()).hexdigest()==x['sha256'] for x in button_upload['referenceFiles']))
check('Completed button upload follows45s PCM bounds,32767 conversion,100ms chunks andten trailing silent packets',
      button_upload['maxUtteranceSeconds']==45 and button_upload['sampleRate']==16000 and button_upload['pcmChunkBytes']==3200
      and button_upload['chunkIntervalMS']==100 and button_upload['trailingSilencePackets']==10 and button_upload['floatScale']==32767
      and button_upload['clippedTruncatedLittleEndian'] and button_upload['nonFiniteInputRejected'])
check('Completed button upload keeps one owned turn through cancellation and native send retirement',
      button_upload['readyDeadlineMS']==28000 and all(button_upload[k] for k in ['oneSubmissionPerOwnedTurn','preparingAfterCompletedInput','awaitedSendBeforePacing','lateReadyRejected','failedPacketNeverRetried','retainedBufferClearedOnExit','cancelWaitsForPendingSendBeforeReset']))
check('Completed upload component does not claim SDK/main-session wiring,decoder completion or live native success',
      button_upload['completedUtteranceUploaderImplemented'] and not any(button_upload[k] for k in ['hardwareButtonConnected','mainSessionConsumerConnected','SDKUtteranceCompletionVerified','nativeRuntimeVerified','liveWSSVerified','packagedVoiceEnabled']))

button_session=json.loads((ROOT/'Verification/button-session-reference.json').read_text(encoding='utf-8'))
check('Button main-session source passes89 tests includingten new integration cases and14 upload cases',
      button_session['voiceAppMockTests']==89 and button_session['additionalVoiceMockTests']==10 and button_session['uploadMockTests']==14 and button_session['failures']==0
      and all(hashlib.sha256((ROOT/x['path']).read_bytes()).hexdigest()==x['sha256'] for x in button_session['sourceFiles']))
check('Button main-session holds normal capture, suppresses greeting and prepares only completed input',
      all(button_session[k] for k in ['completedInputOwnerRequired','ordinaryCaptureHeldUntilUpload','preparingAfterCompletedInput','buttonGreetingSuppressed','oldOwnerRejected','duplicateSubmissionRejected']))
check('Button main-session serializes actual sends, waits capture handoff and retains leases through late sends',
      all(button_session[k] for k in ['nativeControlAndPCMSendsSerialized','earlyResponseAwaitsCaptureHandoff','lateSendRetirementRetainsLease','requiresFreshSentPCMAndVAD']))
check('Button consumer connected does not imply physical SDK collection or native acceptance',
      button_session['mainSessionConsumerConnected'] and not any(button_session[k] for k in ['hardwareButtonConnected','SDKUtteranceCompletionVerified','nativeRuntimeVerified','liveWSSVerified','packagedVoiceEnabled']))

text_chat=json.loads((ROOT/'Verification/text-chat-reference.json').read_text(encoding='utf-8'))
check('Text chat has12 Core and14 new actual App tests with reviewed current sources',
      text_chat['coreTests']==12 and text_chat['fullCoreTests']==2176 and text_chat['voiceAppMockTests']==103 and text_chat['additionalVoiceMockTests']==14 and text_chat['failures']==0
      and all(hashlib.sha256((ROOT/x['path']).read_bytes()).hexdigest()==x['sha256'] for x in text_chat['sourceFiles'])
      and all(hashlib.sha256(Path(x['path']).read_bytes()).hexdigest()==x['sha256'] for x in text_chat['referenceFiles']))
check('Text chat preserves explicit literal intent,one pending turn and no automatic replay',
      text_chat['utf16Limit']==4000 and all(text_chat[k] for k in ['literalToolAuthority','connectNeverSubmitsDraft','duplicateSubmissionRejected','failedSendNeverReplayed','lateToolResultFenced']))
check('Text chat captures no microphone and optional reading uses playback-only output16 and phone31 regression',
      text_chat['outputMockTests']==16 and text_chat['phoneAudioMockTests']==31 and all(text_chat[k] for k in ['silentDefault','noMicrophonePermissionOrCapture','spokenRepliesPlaybackOnly']))
check('Text chat UI/session source connected without native,rendered or complete Android parity claim',
      all(text_chat[k] for k in ['textSessionConnected','composerConnected','voiceSwitchConfirmed']) and not any(text_chat[k] for k in ['nativeRuntimeVerified','renderedUIVerified','liveWSSVerified','allAndroidChangesPorted','hardwareButtonConnected']))

consent=json.loads((ROOT/'Verification/tool-write-consent-reference.json').read_text(encoding='utf-8'))
check('Write consent has24 Core and3 actual preferences tests at reviewed current hashes',
      consent['coreTests']==24 and consent['fullCoreTests']==2200 and consent['voiceAppMockTests']==106 and consent['additionalAppMockTests']==3 and consent['failures']==0
      and all(hashlib.sha256((ROOT/x['path']).read_bytes()).hexdigest()==x['sha256'] for x in consent['sourceFiles'])
      and all(hashlib.sha256(Path(x['path']).read_bytes()).hexdigest()==x['sha256'] for x in consent['referenceFiles']))
check('Write consent is opt-in and binds exact intent and capability revision',all(consent[k] for k in ['defaultOff','exactCurrentIntentRequired','perCapabilityRevision','readAndCommunicationUnchanged']))
check('Write consent preserves native permission,foreground,execution owner and revocation cancellation',all(consent[k] for k in ['systemPermissionRequired','foregroundRequired','globalExecutionOwnerPreserved','revocationCancelsPendingWrite']))
check('Write consent settings connected without unsupported native or full parity claim',consent['settingsConnected'] and not any(consent[k] for k in ['nativeRuntimeVerified','renderedUIVerified','allAndroidChangesPorted']))

ppl=json.loads((ROOT/'Verification/perplexity-client-reference.json').read_text(encoding='utf-8'))
check('Public search client55 Core,4 App preferences and13 HTTP cases at reviewed current hashes',
      ppl['coreTests']==55 and ppl['fullCoreTests']==2255 and ppl['voiceAppMockTests']==110 and ppl['additionalAppMockTests']==4 and ppl['httpFixtureTests']==13 and ppl['failures']==0
      and all(hashlib.sha256((ROOT/x['path']).read_bytes()).hexdigest()==x['sha256'] for x in ppl['sourceFiles'])
      and all(hashlib.sha256(Path(x['path']).read_bytes()).hexdigest()==x['sha256'] for x in ppl['referenceFiles']))
check('Public search client separates consent,paid retry prohibition and typed execution receipts',all(ppl[k] for k in ['separateDefaultOffConsent','noAutomaticPaidRetry','revocationEpochFenced','typedExecutionReceipt']))
check('Public search client rejects private queries and unsafe evidence URLs',all(ppl[k] for k in ['privateQueryRejected','unsafeEvidenceURLOmitted','clientImplemented','httpAdapterImplemented']))
check('Public search menu connected;customer parallel provider,native and full parity still pending',ppl['consentMenuConnected'] and not any(ppl[k] for k in ['parallelCoordinatorConnected','customerSearchProviderConnected','nativeRuntimeVerified','renderedUIVerified','liveHTTPVerified','allAndroidChangesPorted']))

parallel=json.loads((ROOT/'Verification/parallel-search-reference.json').read_text(encoding='utf-8'))
check('Parallel search37 Core additions and App24 at reviewed current source hashes',parallel['newCoreTests']==37 and parallel['fullCoreTests']==2292 and parallel['searchAppTests']==24 and parallel['failures']==0
      and all(hashlib.sha256((ROOT/x['path']).read_bytes()).hexdigest()==x['sha256'] for x in parallel['sourceFiles']))
check('Parallel search reference records current Android coordinator and evidence contracts',all(hashlib.sha256(Path(x['path']).read_bytes()).hexdigest()==x['sha256'] for x in parallel['referenceFiles']))
check('Customer parallel search connected with shared consent,deadline and physical cancellation fixtures',all(parallel[k] for k in ['parallelCoordinatorConnected','customerSearchProviderConnected','sharedConsentConnected','physicalCancellationFixtureVerified','callerAdmissionPreserved']) and parallel['sharedDeadlineMS']==23000)
check('Provenance preserved while native,rendering,live and full parity remain unverified',parallel['provenancePreserved'] and not any(parallel[k] for k in ['nativeRuntimeVerified','renderedUIVerified','liveHTTPVerified','allAndroidChangesPorted']))

claims=json.loads((ROOT/'Verification/search-claims-reference.json').read_text(encoding='utf-8'))
check('Search claim16 Core cases at current source and Android reference hashes',claims['coreTests']==16 and claims['fullCoreTests']==2308 and claims['failures']==0
      and all(hashlib.sha256((ROOT/x['path']).read_bytes()).hexdigest()==x['sha256'] for x in claims['sourceFiles'])
      and all(hashlib.sha256(Path(x['path']).read_bytes()).hexdigest()==x['sha256'] for x in claims['referenceFiles']))
check('Claims bind retained source observations and compare only matching scope',all(claims[k] for k in ['sourceBoundClaims','providerProvenancePreserved','scopeRequiredBeforeComparison','compactionClearsLinks']))
check('Exact decimal and nanosecond comparison verified without native or full parity claim',claims['exactDecimalStringValues'] and claims['nanosecondTimeComparison'] and not any(claims[k] for k in ['nativeRuntimeVerified','liveHTTPVerified','allAndroidChangesPorted']))

context=json.loads((ROOT/'Verification/source-context-reference.json').read_text(encoding='utf-8'))
check('Source context10 Core and App26 at current source and Android reference hashes',context['coreTests']==10 and context['fullCoreTests']==2318 and context['searchAppTests']==26 and context['failures']==0
      and all(hashlib.sha256((ROOT/x['path']).read_bytes()).hexdigest()==x['sha256'] for x in context['sourceFiles'])
      and all(hashlib.sha256(Path(x['path']).read_bytes()).hexdigest()==x['sha256'] for x in context['referenceFiles']))
check('Session domain hints expire and historical rereads cannot refresh receipt or TTL',context['sessionScopedDomainsConnected'] and context['contextTTLMS']==600000 and context['historicalReadDoesNotRefreshTTL'] and context['currentReceiptPreserved'])
check('Source references do not imply fetch authority or unfinished page-reader connection',context['sourceReferenceNotFetchAuthority'] and not any(context[k] for k in ['pageReaderConnected','historicalPageMergeCustomerConnected','nativeRuntimeVerified','liveHTTPVerified','allAndroidChangesPorted']))

market=json.loads((ROOT/'Verification/market-source-reference.json').read_text(encoding='utf-8'))
check('Market directory10 Core and App27 at current source and Android reference hashes',market['coreTests']==10 and market['fullCoreTests']==2328 and market['searchAppTests']==27 and market['failures']==0
      and all(hashlib.sha256((ROOT/x['path']).read_bytes()).hexdigest()==x['sha256'] for x in market['sourceFiles'])
      and all(hashlib.sha256(Path(x['path']).read_bytes()).hexdigest()==x['sha256'] for x in market['referenceFiles']))
check('Market selectors bound domestic news without restricting prices or foreign markets',all(market[k] for k in ['domainSelectorsConnected','domesticNewsBounded','priceSearchNotPublisherRestricted','foreignMarketNotDomesticRestricted']))
check('Market quote limitations disclosed without turning directory into evidence',market['quoteCapabilityDisclosed'] and market['metadataNotEvidence'] and not any(market[k] for k in ['nativeRuntimeVerified','liveHTTPVerified','allAndroidChangesPorted']))

pages=json.loads((ROOT/'Verification/source-page-reference.json').read_text(encoding='utf-8'))
pageTransport=json.loads((ROOT/'Verification/source-page-http-harness.json').read_text(encoding='utf-8'))
check('Source pages33 Core and App33 with transport19 at current reviewed source and Android hashes',pages['coreTests']==33 and pages['fullCoreTests']==2361 and pages['searchAppTests']==33 and pages['transportMockTests']==19 and pages['failures']==0
      and pageTransport['testsExecuted']==19 and pageTransport['failures']==0
      and all(hashlib.sha256((ROOT/x['path']).read_bytes()).hexdigest()==x['sha256'] for v in [pages,pageTransport] for x in v['sourceFiles'])
      and all(hashlib.sha256(Path(x['path']).read_bytes()).hexdigest()==x['sha256'] for x in pages['referenceFiles']))
check('Current and historical source reads connected with bounded wait and receipt preservation',all(pages[k] for k in ['customerPageReaderConnected','historicalReadConnected','numericIPPinningImplemented','dnsAndSocketCancellationMocked','referenceReadsDoNotCountAsSearch','healthyHistoricalWaitBounded','originalSourceTTLNotExtended']))
check('Source read mocks do not claim native DNS TLS charset or complete Android parity',not any(pages[k] for k in ['nativeRuntimeVerified','liveHTTPVerified','appleIANACharsetVerified','allAndroidChangesPorted']) and not pageTransport['nativeRuntimeVerified'] and not pageTransport['liveHTTPVerified'])

progress=json.loads((ROOT/'Verification/search-progress-reference.json').read_text(encoding='utf-8'))
check('Search progress19 Core voice122 searchApp35 retain current reviewed source and Android hashes',progress['coreTests']==19 and progress['fullCoreTests']==2380 and progress['voiceAppTests']==122 and progress['searchAppTests']==35 and progress['failures']==0
      and all(hashlib.sha256((ROOT/x['path']).read_bytes()).hexdigest()==x['sha256'] for x in progress['sourceFiles'])
      and all(hashlib.sha256(Path(x['path']).read_bytes()).hexdigest()==x['sha256'] for x in progress['referenceFiles']))
check('Nine Android progress recordings match exact bytes without native audibility claim',len(progress['assets'])==9 and all(hashlib.sha256((ROOT/x['path']).read_bytes()).hexdigest()==x['sha256']==hashlib.sha256(Path(x['androidPath']).read_bytes()).hexdigest() and (ROOT/x['path']).stat().st_size==x['bytes'] for x in progress['assets'])
      and not any(progress[k] for k in ['nativeRuntimeVerified','physicalAudioVerified','allAndroidChangesPorted']))
check('Progress only uses fixed local cues with current owner stage audio gates and drained answer handoff',all(progress[k] for k in ['customerProgressConnected','fixedLocalAssetsOnly','queryNotStoredByPolicy','ownerStageAndAudioGates','progressDrainedBeforeAnswer','requestInvocationFenced','mutedTextSkipsAssetLoading']))

translation_warning=json.loads((ROOT/'Verification/translation-warning-reference.json').read_text(encoding='utf-8'))
check('Translation20 new Core cases and2400 full suite preserve reviewed final Android warning source',translation_warning['additionalCoreTests']==20 and translation_warning['fullCoreTests']==2400 and translation_warning['translationAudioAdapterTests']==10 and translation_warning['failures']==0
      and all(hashlib.sha256((ROOT/x['path']).read_bytes()).hexdigest()==x['sha256'] for x in translation_warning['sourceFiles'])
      and all(hashlib.sha256(Path(x['path']).read_bytes()).hexdigest()==x['sha256'] for x in translation_warning['referenceFiles']))
check('Translation lane warning recovery retirement and reentrant cancellation gates connected',all(translation_warning[k] for k in ['laneWarningsConnected','nonemptyAdmittedPCMRequired','retirementDistinctFromRecovery','reentrantRetirementFenced','drainingWarningsSuppressed','sourceWarningOnlyClear']))
check('Translation dropdown preserves twelve labels and unsupported notice without native visual claim',translation_warning['languageDropdownSourceAligned'] and len(translation_warning['languageLabels'])==12 and len(translation_warning['warningMessages'])==3
      and not any(translation_warning[k] for k in ['nativeBuildVerified','uiRendered','physicalAudioVerified','allAndroidChangesPorted']))

normalization=json.loads((ROOT/'Verification/search-normalization-reference.json').read_text(encoding='utf-8'))
check('Source normalization12 additional Core and2412 full suite with actualApp35 retain final reference hashes',normalization['additionalCoreTests']==12 and normalization['fullCoreTests']==2412 and normalization['searchAppTests']==35 and normalization['failures']==0
      and all(hashlib.sha256((ROOT/x['path']).read_bytes()).hexdigest()==x['sha256'] for x in normalization['sourceFiles'])
      and all(hashlib.sha256(Path(x['path']).read_bytes()).hexdigest()==x['sha256'] for x in normalization['referenceFiles']))
check('Source12 news20 normalization omits unattributable claims and keeps complete replacements with receipts',normalization['normalSourceCap']==12 and normalization['newsSourceCap']==20 and all(normalization[k] for k in ['normalizationDropsUnattributableProse','discardedClaimsCleared','priorOmissionSaturates','completeReplacementPreservesReceipts','internalMergeCandidatesRemainUncapped'])
      and not any(normalization[k] for k in ['nativeBuildVerified','liveBackendVerified','allAndroidChangesPorted']))

background=json.loads((ROOT/'Verification/background-voice-reference.json').read_text(encoding='utf-8'))
check('Background voice132 notification14 bridge1 reviewed source and Android hashes',background['voiceTests']==132 and background['notificationTests']==14 and background['bridgeTests']==1 and background['failures']==0
      and all(hashlib.sha256((ROOT/x['path']).read_bytes()).hexdigest()==x['sha256'] for x in background['sourceFiles'])
      and all(hashlib.sha256(Path(x['path']).read_bytes()).hexdigest()==x['sha256'] for x in background['referenceFiles']))
for label,count in [('background-notification-harness',14),('background-notification-bridge',1)]:
    record=json.loads((ROOT/('Verification/'+label+'.json')).read_text(encoding='utf-8'))
    check(label+' actual sources pass controlled lifecycle fixtures; native runtime unverified',record['testsExecuted']==count and record['failures']==0 and not record['nativeRuntimeVerified']
          and all(hashlib.sha256((ROOT/x['path']).read_bytes()).hexdigest()==x['sha256'] for x in record['sourceFiles']))

speech=json.loads((ROOT/'Verification/speech-enhancement-reference.json').read_text(encoding='utf-8'))
check('Glasses speech gain matches all65536 PCM16 values with Core2422 and actual output regressions',speech['sampleValuesCompared']==65536 and speech['fullCoreTests']==2422 and speech['additionalCoreTests']==10 and speech['failures']==0
      and all(hashlib.sha256((ROOT/x['path']).read_bytes()).hexdigest()==x['sha256'] for x in speech['sourceFiles'])
      and all(hashlib.sha256(Path(x['path']).read_bytes()).hexdigest()==x['sha256'] for x in speech['referenceFiles']))
check('Speech enhancement default off; phone and microphone unchanged; response-frozen; physical unverified',not speech['defaultEnabled'] and all(speech[k] for k in ['phoneOutputUnchanged','microphoneUnchanged','responsePreferenceFrozen']) and not any(speech[k] for k in ['nativeBuildVerified','physicalAudioVerified','allAndroidChangesPorted']))
player=json.loads((ROOT/'Verification/translation-player-harness.json').read_text(encoding='utf-8'))
check('Actual translation player and audio factory6 mock cases at current source hashes',player['testsExecuted']==6 and player['failures']==0 and not player['nativeRuntimeVerified'] and all(hashlib.sha256((ROOT/x['path']).read_bytes()).hexdigest()==x['sha256'] for x in player['sourceFiles']))

wake=json.loads((ROOT/'Verification/voice-wake-reference.json').read_text(encoding='utf-8'))
check('Firmware wake16 new Core and9 driver cases retain reviewed source and public SDK hashes',wake['fullCoreTests']==2438 and wake['additionalCoreTests']==16 and wake['driverTests']==41 and wake['additionalDriverTests']==9 and wake['failures']==0
      and all(hashlib.sha256((ROOT/x['path']).read_bytes()).hexdigest()==x['sha256'] for x in wake['sourceFiles'])
      and all(hashlib.sha256(Path(x['path']).read_bytes()).hexdigest()==x['sha256'] for x in wake['referenceFiles']))
check('Firmware wake probes before writes and bounds readback without claiming completed button capture',wake['timeoutMS']==8000 and wake['retryDelayMS']==500 and wake['verifyAttempts']==3 and all(wake[k] for k in ['probeBeforeWrite','persistIntentBeforeAttempt','perDevicePreference','lateCallbackQuarantine'])
      and not any(wake[k] for k in ['nativeBuildVerified','physicalFirmwareVerified','buttonCaptureConnected','allAndroidChangesPorted']))

background_search=json.loads((ROOT/'Verification/background-search-reference.json').read_text(encoding='utf-8'))
check('Owned background public reads retain current tested source and reviewed Android references',background_search['fullCoreTests']==2446 and background_search['additionalCoreTests']==8 and background_search['additionalAppTests']==20 and background_search['failures']==0
      and all(hashlib.sha256((ROOT/x['path']).read_bytes()).hexdigest()==x['sha256'] for x in background_search['sourceFiles'])
      and all(hashlib.sha256(Path(x['path']).read_bytes()).hexdigest()==x['sha256'] for x in background_search['referenceFiles']))
check('Background search keeps bounded Always GPS and consent separate without native success claim',all(background_search[k] for k in ['existingVoiceOwnerRequired','backgroundGPSRequiresExistingAlways','boundedLocationOnly','staleWeatherCacheCommitBlocked'])
      and not any(background_search[k] for k in ['backgroundConsentPrompt','nativeBuildVerified','physicalBackgroundVerified','liveSearchVerified','allAndroidChangesPorted'])
      and 'NSLocationAlwaysAndWhenInUseUsageDescription' in plist)

support=json.loads((ROOT/'Verification/support-reference.json').read_text(encoding='utf-8'))
support_adapter=json.loads((ROOT/'Verification/support-harness.json').read_text(encoding='utf-8'))
check('Support diagnostics25 Core cases retain reviewed source and exact Android allowlist arrays',support['fullCoreTests']==2471 and support['additionalCoreTests']==25 and support['voiceTests']==133 and support['searchTests']==42 and support['failures']==0
      and all(hashlib.sha256((ROOT/x['path']).read_bytes()).hexdigest()==x['sha256'] for x in support['sourceFiles'])
      and all(hashlib.sha256(Path(x['path']).read_bytes()).hexdigest()==x['sha256'] for x in support['referenceFiles'])
      and all(x['android']==x['ios'] for x in json.loads((ROOT/'Verification/support-review/allowlist-comparison.json').read_text(encoding='utf-8'))))
check('Actual diagnostics adapter7 mocks cover read-only facts, checkpoint and verified export scope',support_adapter['testsExecuted']==7 and support_adapter['failures']==0 and not support_adapter['nativeRuntimeVerified']
      and all(hashlib.sha256((ROOT/x['path']).read_bytes()).hexdigest()==x['sha256'] for x in support_adapter['sourceFiles']))
check('Support reports are bounded local files and never claim automatic delivery or native crash capture',support['maximumEvents']==1024 and support['windowMS']==600000 and support['retentionDays']==7 and support['retainedReports']==10 and support['descriptionUTF16']==1000
      and all(support[k] for k in ['entrySnapshotFrozen','immutableVerifiedAttachments','explicitShareConsent'])
      and not any(support[k] for k in ['rawLogsRetained','nativeCrashCaptured','automaticUpload','nativeBuildVerified','UIRendered','physicalShareVerified','appleFileProtectionVerified','allAndroidChangesPorted']))

permissions=json.loads((ROOT/'Verification/permission-settings-reference.json').read_text(encoding='utf-8'))
check('Location/contact settings retain reviewed Android source and explicit permission-only boundaries',permissions['locationAdapterTests']==20 and permissions['contactAdapterTests']==14 and permissions['failures']==0
      and all(hashlib.sha256((ROOT/x['path']).read_bytes()).hexdigest()==x['sha256'] for x in permissions['sourceFiles'])
      and all(hashlib.sha256(Path(x['path']).read_bytes()).hexdigest()==x['sha256'] for x in permissions['referenceFiles'])
      and all(permissions[k] for k in ['readOnlyOnEntry','explicitPermissionRequestOnly','coreSourcesUnchanged'])
      and not any(permissions[k] for k in ['startsGPS','readsContactData','startsCall','automaticAlwaysUpgrade','nativeRuntimeVerified','nativeBuildVerified','UIRendered','allAndroidChangesPorted']))
for name,count in [('location-settings-harness',20),('contact-permission-harness',14)]:
    evidence=json.loads((ROOT/'Verification'/f'{name}.json').read_text(encoding='utf-8'))
    check(f'{name} exact source passes{count} state/lifecycle mock cases',evidence['testsExecuted']==count and evidence['failures']==0 and not evidence['nativeRuntimeVerified']
          and all(hashlib.sha256((ROOT/x['path']).read_bytes()).hexdigest()==x['sha256'] for x in evidence['sourceFiles']))
purpose=plist.get('NSLocationTemporaryUsageDescriptionDictionary',{})
check('Temporary precise-location request has one declared Korean purpose and no automatic Always upgrade',set(purpose)=={'NearbySearchPrecision'} and '정확한 위치' in purpose['NearbySearchPrecision']
      and 'requestAlwaysAuthorization' not in (ROOT/'App/Services/PhoneLocationSettings.swift').read_text(encoding='utf-8'))

phone_context=json.loads((ROOT/'Verification/phone-context-foundation-reference.json').read_text(encoding='utf-8'))
check('Phone context foundation56 new Core cases retain Android derivation and graph reference evidence',phone_context['fullCoreTests']==2527 and phone_context['additionalCoreTests']==56 and phone_context['failures']==0
      and all(hashlib.sha256((ROOT/x['path']).read_bytes()).hexdigest()==x['sha256'] for x in phone_context['sourceFiles'])
      and all(hashlib.sha256(Path(x['path']).read_bytes()).hexdigest()==x['sha256'] for x in phone_context['referenceFiles']))
phone_oracle=json.loads((ROOT/'Verification/phone-context-oracle.json').read_text(encoding='utf-8'))
check('Exact Android Kotlin JVM and Swift derivation agree on175 generated cases',phone_oracle['testsExecuted']==1 and phone_oracle['comparedCases']==175 and phone_oracle['failures']==0
      and all(hashlib.sha256((ROOT/x['path']).read_bytes()).hexdigest()==x['sha256'] for x in phone_oracle['sourceFiles'])
      and all(hashlib.sha256(Path(x['path']).read_bytes()).hexdigest()==x['sha256'] for x in phone_oracle['referenceFiles']))
check('Phone context foundation does not claim customer integration or production encryption verification',not any(phone_context[k] for k in ['customerSettingsConnected','phoneDataReaderConnected','conversationConnected','productionCryptoConnected','productionCryptoVerified','nativeBuildVerified','allAndroidChangesPorted']))

context_reader=json.loads((ROOT/'Verification/phone-context-reader-reference.json').read_text(encoding='utf-8'))
context_reader_run=json.loads((ROOT/'Verification/phone-context-reader-harness.json').read_text(encoding='utf-8'))
check('Phone context reader22 exact-source mocks and Android source references remain current',context_reader['adapterTests']==22 and context_reader_run['testsExecuted']==22 and context_reader_run['failures']==0
      and all(hashlib.sha256((ROOT/x['path']).read_bytes()).hexdigest()==x['sha256'] for x in context_reader['sourceFiles']+context_reader_run['sourceFiles'])
      and all(hashlib.sha256(Path(x['path']).read_bytes()).hexdigest()==x['sha256'] for x in context_reader['referenceFiles']))
check('Phone context reader limits and platform differences remain explicit',context_reader['pastDays']==56 and context_reader['futureDays']==14 and context_reader['maximumEvents']==1000 and context_reader['maximumContacts']==500
      and context_reader['existingPermissionsOnly'] and not any(context_reader[k] for k in ['backgroundReadAllowed','phoneNumbersRead','eventBodiesRead','starredContactsImported','customerSettingsConnected','productionCryptoConnected','conversationConnected','nativeRuntimeVerified','nativeBuildVerified']))

bootstrap=json.loads((ROOT/'Verification/phone-context-bootstrap-reference.json').read_text(encoding='utf-8'))
bootstrap_run=json.loads((ROOT/'Verification/phone-context-bootstrap-harness.json').read_text(encoding='utf-8'))
check('Phone context bootstrap17 exact-source cases retain controller and Android reference hashes',bootstrap['adapterTests']==17 and bootstrap_run['testsExecuted']==17 and bootstrap_run['failures']==0
      and all(hashlib.sha256((ROOT/x['path']).read_bytes()).hexdigest()==x['sha256'] for x in bootstrap['sourceFiles']+bootstrap_run['sourceFiles'])
      and all(hashlib.sha256(Path(x['path']).read_bytes()).hexdigest()==x['sha256'] for x in bootstrap['referenceFiles']))
context_crypto=(ROOT/'App/Services/PhoneContextCrypto.swift').read_text(encoding='utf-8')
check('Phone context cipher source separates domain/key and retains unverified native status',bootstrap['physicalOwnerRetainedUntilReturn'] and bootstrap['deadlineSeconds']==45 and bootstrap['productionCryptoFactoryConfigured']
      and all(token in context_crypto for token in ['phone-bootstrap-aes-v1','TANOCI-PHONE-BOOTSTRAP-V1','kSecAttrSynchronizable as String: false','kSecAttrAccessibleWhenUnlockedThisDeviceOnly','guard status == errSecItemNotFound, create'])
      and not any(bootstrap[k] for k in ['productionCryptoVerified','customerSettingsConnected','conversationConnected','nativeRuntimeVerified','nativeBuildVerified']))

clock=json.loads((ROOT/'Verification/clock-reference.json').read_text(encoding='utf-8'))
check('Clock tool: 16 Core cases, 20 source-connected tools; iOS 26 only and native unverified',
      clock['coreTests']==16 and clock['coreFailures']==0 and clock['connectedToolCount']==20 and clock['customerClockSourceConnected']
      and clock['clockMinimumIOS']=='26.0' and clock['appMinimumIOS']=='17.0'
      and 'MainClockTools(' in app_lifecycle and 'singleCallTools.insert("set_clock")' in app_lifecycle
      and not any(clock[k] for k in ['nativeRuntimeVerified','liveAlarmVerified','widgetRuntimeVerified','UIRendered'])
      and all(hashlib.sha256((ROOT/x['path']).read_bytes()).hexdigest()==x['sha256'] for x in clock['sourceFiles']))
clock_mock=json.loads((ROOT/'Verification/clock-harness.json').read_text(encoding='utf-8'))
check('Actual clock scheduling/readback/management sources: 21 mock API cases',
      clock_mock['testsExecuted']==21 and clock_mock['failures']==0 and not clock_mock['nativeRuntimeVerified']
      and all(hashlib.sha256((ROOT/x['path']).read_bytes()).hexdigest()==x['sha256'] for x in clock_mock['sourceFiles']))
widget=targets['TanosiClockWidget'];widget_id=next(k for k,v in objects.items() if v is widget)
widget_configs=[objects[c]['buildSettings'] for c in objects[widget['buildConfigurationList']]['buildConfigurations']]
widget_plist=plistlib.loads((ROOT/'ClockWidget/Info.plist').read_bytes())
check('Clock countdown extension embedded with dependency in both apps and shared bundle prefix',
      widget['productType']=='com.apple.product-type.app-extension' and not widget['packageProductDependencies']
      and per_target_sources['TanosiClockWidget']=={p.name for folder in ['ClockWidget','ClockShared'] for p in (ROOT/folder).glob('*.swift')}
      and all(c['IPHONEOS_DEPLOYMENT_TARGET']=='26.0' and c['APPLICATION_EXTENSION_API_ONLY']=='YES' and c['SKIP_INSTALL']=='YES'
              and c['PRODUCT_BUNDLE_IDENTIFIER']=='$(TANOSI_APP_BUNDLE_IDENTIFIER).clock' for c in widget_configs)
      and all(any(objects[d]['target']==widget_id for d in targets[n]['dependencies']) for n in ['Tanosi','TanosiDevice'])
      and all(any(objects[p]['isa']=='PBXCopyFilesBuildPhase' and int(objects[p]['dstSubfolderSpec'])==13
                  and [objects[b]['fileRef'] for b in objects[p]['files']]==[widget['productReference']]
                  for p in targets[n]['buildPhases']) for n in ['Tanosi','TanosiDevice'])
      and widget_plist['NSExtension']['NSExtensionPointIdentifier']=='com.apple.widgetkit-extension'
      and plist['NSSupportsLiveActivities'] and plist['NSAlarmKitUsageDescription']
      and 'PRODUCT_BUNDLE_IDENTIFIER = $(TANOSI_APP_BUNDLE_IDENTIFIER)' in config)
widget_parse=json.loads((ROOT/'Verification/swift-frontend-clock-widget-parse.json').read_text(encoding='utf-8'))
check('Clock widget and shared intents: two syntax-only configurations match current sources',
      len(widget_parse['runs'])==2 and all(x['exitCode']==0 for x in widget_parse['runs'])
      and {x['path'] for x in widget_parse['sourceFiles']}=={p.relative_to(ROOT).as_posix() for folder in ['ClockWidget','ClockShared'] for p in (ROOT/folder).glob('*.swift')}
      and all(hashlib.sha256((ROOT/x['path']).read_bytes()).hexdigest()==x['sha256'] for x in widget_parse['sourceFiles']))

weather_adapter=json.loads((ROOT/'Verification/weather-harness.json').read_text(encoding='utf-8'))
check('Current weather exact HTTP/location/cache service sources pass twenty-eight fixture tests with partial parity explicit',
      weather_adapter['testsExecuted']==36 and weather_adapter['failures']==0 and not weather_adapter['nativeRuntimeVerified']
      and omni_tools['weatherCoreTests']==80 and omni_tools['currentWeatherSourceConnected'] and not omni_tools['weatherLiveHTTPVerified']
      and omni_tools['weatherNamedDateLookupConnected'] and omni_tools['weatherDateFollowupRuntimeConnected'] and omni_tools['weatherWebFallbackConnected'] and omni_tools['weatherPeriodicPrefetchConnected']
      and 'MainWeatherTools(' in app_lifecycle and 'singleCallTools.insert("current_weather")' in app_lifecycle
      and all(hashlib.sha256((ROOT/row['path']).read_bytes()).hexdigest()==row['sha256'] for row in weather_adapter['sourceFiles']))

weather_voice=(ROOT/'App/Services/LiveVoiceConversation.swift').read_text(encoding='utf-8')
check('Weather date followup uses shared session context before audio interruption and clears it on teardown/recovery',
      omni_tools['weatherDateFollowupCoreTests']==21 and omni_tools['weatherDateFollowupRuntimeConnected']
      and not omni_tools['weatherDateFollowupNativeRuntimeVerified']
      and 'conversation: weatherConversation' in app_lifecycle and 'weatherConversation: weatherConversation' in app_lifecycle
      and '직전 완료된 도시 날씨 답변 뒤의 짧은 날짜 질문' in app_lifecycle
      and weather_voice.index('weatherConversation?.receive(actions, from: machine, playbackBusy: audio.isPlaying || receiptPlayback != nil)') < weather_voice.index('for action in actions',weather_voice.index('private func receiveLoop'))
      and weather_voice.count('weatherConversation?.reset()')==2)

current_region=json.loads((ROOT/'Verification/current-location-harness.json').read_text(encoding='utf-8'))
check('Current location exact App source passes sixteen mock permission/fix/geocoder/cancellation tests',
      current_region['testsExecuted']==16 and current_region['failures']==0 and not current_region['nativeRuntimeVerified']
      and 'MainCurrentLocationTools(' in app_lifecycle and 'singleCallTools.insert("current_location")' in app_lifecycle
      and omni_tools['currentLocationToolIdleDeadlineMS']==55000
      and all(hashlib.sha256((ROOT/row['path']).read_bytes()).hexdigest()==row['sha256'] for row in current_region['sourceFiles']))

location_state=json.loads((ROOT/'Verification/phone-location-state-harness.json').read_text(encoding='utf-8'))
check('Phone location state exact App source passes eight mocked permission/service/lifecycle tests',
      location_state['testsExecuted']==8 and location_state['failures']==0 and not location_state['nativeRuntimeVerified']
      and all(hashlib.sha256((ROOT/row['path']).read_bytes()).hexdigest()==row['sha256'] for row in location_state['sourceFiles']))

calendar_adapter=json.loads((ROOT/'Verification/phone-today-schedule-harness.json').read_text(encoding='utf-8'))
check('Phone today schedule exact App source passes nineteen mocked EventKit permission/query/insertion/lifecycle tests',
      calendar_adapter['testsExecuted']==19 and calendar_adapter['failures']==0 and not calendar_adapter['nativeRuntimeVerified']
      and all(hashlib.sha256((ROOT/row['path']).read_bytes()).hexdigest()==row['sha256'] for row in calendar_adapter['sourceFiles']))

contacts_adapter=json.loads((ROOT/'Verification/phone-contact-search-harness.json').read_text(encoding='utf-8'))
check('Phone contact search exact App source passes eighteen mocked authorization, filtering, selection revalidation and cancellation tests',
      contacts_adapter['testsExecuted']==18 and contacts_adapter['failures']==0 and not contacts_adapter['nativeRuntimeVerified']
      and 'NSContactsUsageDescription' in plist
      and all(hashlib.sha256((ROOT/row['path']).read_bytes()).hexdigest()==row['sha256'] for row in contacts_adapter['sourceFiles']))

communication_ui=json.loads((ROOT/'Verification/phone-communication-ui-harness.json').read_text(encoding='utf-8'))
check('Phone communication exact App source passes 21 mocked UIKit and MessageUI lifecycle tests',
      communication_ui['testsExecuted']==21 and communication_ui['failures']==0 and not communication_ui['nativeRuntimeVerified']
      and plist['LSApplicationQueriesSchemes']==['tel']
      and all(hashlib.sha256((ROOT/row['path']).read_bytes()).hexdigest()==row['sha256'] for row in communication_ui['sourceFiles']))

live_probes = [json.loads(p.read_text(encoding='utf-8')) for p in (ROOT/'Verification').glob('live-contract-20261007*.json')]
core_run = json.loads((ROOT/'Verification/windows-core-tests.json').read_text(encoding='utf-8'))
tested_paths={row['path'] for row in core_run['sourceFiles']}
expected_tested_paths={p.relative_to(ROOT).as_posix() for parent in ['Sources','Tests'] for p in (ROOT/parent).rglob('*.swift')} - set(core_run['excluded'])
check('Windows Core test evidence matches current tested source files', core_run['passed'] and core_run['testsExecuted']==2534
      and core_run['failures']==0 and tested_paths==expected_tested_paths
      and core_run['packageManifestSHA256']==hashlib.sha256((ROOT/'Package.swift').read_bytes()).hexdigest()
      and all(hashlib.sha256((ROOT/row['path']).read_bytes()).hexdigest()==row['sha256'] for row in core_run['sourceFiles']))
frontend=json.loads((ROOT/'Verification/swift-frontend-parse.json').read_text(encoding='utf-8'))
check('Swift frontend syntax-only parse evidence matches device/simulator customer/developer App configurations',
      len(frontend['runs'])==4 and all(row['exitCode']==0 for row in frontend['runs'])
      and sum('TANOSI_DEVELOPER_TOOLS' in row['defines'] for row in frontend['runs'])==2
      and {row['path'] for row in frontend['sourceFiles']}==expected_app_files
      and all(hashlib.sha256((ROOT/row['path']).read_bytes()).hexdigest()==row['sha256'] for row in frontend['sourceFiles']))
result = dict(checkedAtUTC=datetime.now(timezone.utc).isoformat(), checks=checks,
    allStaticChecksPassed=all(c['passed'] for c in checks),
    swiftTestExecution='2534 Core XCTest passed on Windows Swift 6.0.2; LocalLibrary digest and PersonalMemoStore cipher tested with non-cryptographic adapters; production CryptoKit/Apple file protection unverified; not an iOS App build',
    xcodeBuild='NOT RUN: Windows host, no Xcode',
    simulatorRendering='NOT RUN', realDevice='NOT RUN', liveServerRequests=sum(p['brokerRequests'] for p in live_probes),
    liveContractStatus='HTTP 403; no WebSocket session established' if live_probes else 'NOT RUN',
    caveat='Syntax and project-structure checks are not typechecking, runtime tests, iOS build or acoustic verification.')
out = ROOT/'Verification'; out.mkdir(exist_ok=True)
(out/'local-checks.json').write_text(json.dumps(result, ensure_ascii=False, indent=2)+'\n', encoding='utf-8')
print(json.dumps(dict(staticPassed=result['allStaticChecksPassed'], checkCount=len(checks), swiftFiles=len(syntax), testsAuthored=len(test_names), failures=[c for c in checks if not c['passed']]), ensure_ascii=False, indent=2))
sys.exit(0 if result['allStaticChecksPassed'] else 1)
