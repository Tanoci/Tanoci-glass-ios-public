"""Generate simulator and real-device targets. Run before pod install, not after."""
from pathlib import Path
import hashlib
import json
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[1]
objects = {}


def oid(label):
    return hashlib.sha256(label.encode()).hexdigest()[:24].upper()


def add(label, isa, **fields):
    key = oid(label)
    objects[key] = dict(isa=isa, **fields)
    return key


def render(value, indent=0):
    if isinstance(value, dict):
        lines = ["{"]
        for key, item in value.items():
            lines.append("\t" * (indent + 1) + json.dumps(key) + " = " + render(item, indent + 1) + ";")
        lines.append("\t" * indent + "}")
        return "\n".join(lines)
    if isinstance(value, list):
        return "(" + ", ".join(render(item, indent) for item in value) + ("," if value else "") + ")"
    if isinstance(value, int):
        return str(value)
    return json.dumps(value, ensure_ascii=False)


sources = []
app_children = []
for path in sorted((ROOT / "App").rglob("*.swift")):
    app_path = path.relative_to(ROOT / "App").as_posix()
    file_ref = add(str(path.relative_to(ROOT)), "PBXFileReference", lastKnownFileType="sourcecode.swift", path=app_path, sourceTree="<group>")
    app_children.append(file_ref)
    sources.append(add("build-" + app_path, "PBXBuildFile", fileRef=file_ref))
shared_children = []
for path in sorted((ROOT / 'ClockShared').glob('*.swift')):
    ref = add('clock-shared-'+path.name,'PBXFileReference',lastKnownFileType='sourcecode.swift',path=path.name,sourceTree='<group>')
    shared_children.append(ref)
    sources.append(add('app-clock-shared-'+path.name,'PBXBuildFile',fileRef=ref))
shared_group = add('clock-shared-group','PBXGroup',children=shared_children,path='ClockShared',sourceTree='<group>')
info = add("info", "PBXFileReference", lastKnownFileType="text.plist.xml", path="Info.plist", sourceTree="<group>")
assets = add("assets", "PBXFileReference", lastKnownFileType="folder.assetcatalog", path="Assets.xcassets", sourceTree="<group>")
privacy = add("app-privacy", "PBXFileReference", lastKnownFileType="text.xml", path="PrivacyInfo.xcprivacy", sourceTree="<group>")
app_group = add("app-group", "PBXGroup", children=app_children + [info, assets, privacy], path="App", sourceTree="<group>")
base_config = add("base-config", "PBXFileReference", lastKnownFileType="text.xcconfig", path="Config/Base.xcconfig", sourceTree="SOURCE_ROOT")
package_file = add("manifest", "PBXFileReference", lastKnownFileType="sourcecode.swift", path="Package.swift", sourceTree="<group>")
core_group = add("core-group", "PBXFileReference", lastKnownFileType="folder", path="Sources", sourceTree="<group>")
tests_group = add("tests-group", "PBXFileReference", lastKnownFileType="folder", path="Tests", sourceTree="<group>")
product = add("product", "PBXFileReference", explicitFileType="wrapper.application", includeInIndex=0, path="Tanosi.app", sourceTree="BUILT_PRODUCTS_DIR")
products = add("products", "PBXGroup", children=[product], name="Products", sourceTree="<group>")
main_group = add("main", "PBXGroup", children=[app_group, shared_group, core_group, tests_group, package_file, base_config, products], sourceTree="<group>")
local_package = add("package", "XCLocalSwiftPackageReference", relativePath=".")
haishin_package = add('haishin-package', 'XCRemoteSwiftPackageReference',
    repositoryURL='https://github.com/HaishinKit/HaishinKit.swift', requirement={'kind':'exactVersion','version':'2.2.5'})
logboard_package = add('logboard-package', 'XCRemoteSwiftPackageReference',
    repositoryURL='https://github.com/shogo4405/Logboard.git', requirement={'kind':'exactVersion','version':'2.6.0'})
litert_package = add('litert-package', 'XCRemoteSwiftPackageReference',
    repositoryURL='https://github.com/google-ai-edge/LiteRT-LM', requirement={'kind':'exactVersion','version':'0.18.0'})
dependency = add("core-product", "XCSwiftPackageProductDependency", package=local_package, productName="TanosiCore")
link = add("link-core", "PBXBuildFile", productRef=dependency)
source_phase = add("sources", "PBXSourcesBuildPhase", buildActionMask=2147483647, files=sources, runOnlyForDeploymentPostprocessing=0)
framework_phase = add("frameworks", "PBXFrameworksBuildPhase", buildActionMask=2147483647, files=[link], runOnlyForDeploymentPostprocessing=0)
resource_phase = add("resources", "PBXResourcesBuildPhase", buildActionMask=2147483647, files=[add('build-assets', 'PBXBuildFile', fileRef=assets), add('build-privacy', 'PBXBuildFile', fileRef=privacy)], runOnlyForDeploymentPostprocessing=0)

project_configs, target_configs = [], []
for name in ["Debug", "Release"]:
    project_configs.append(add("project-" + name, "XCBuildConfiguration", name=name, buildSettings={
        "CLANG_ENABLE_MODULES": "YES", "SDKROOT": "iphoneos", "SWIFT_VERSION": "5.0",
        "IPHONEOS_DEPLOYMENT_TARGET": "17.0", "SWIFT_OPTIMIZATION_LEVEL": "-Onone" if name == "Debug" else "-O",
        "SWIFT_ACTIVE_COMPILATION_CONDITIONS": "DEBUG $(inherited)" if name == "Debug" else "$(inherited)",
        "DEBUG_INFORMATION_FORMAT": "dwarf" if name == "Debug" else "dwarf-with-dsym",
        "ENABLE_TESTABILITY": "YES" if name == "Debug" else "NO"
    }))
    target_configs.append(add("target-" + name, "XCBuildConfiguration", name=name, baseConfigurationReference=base_config, buildSettings={
        "INFOPLIST_FILE": "App/Info.plist", "GENERATE_INFOPLIST_FILE": "NO",
        "SUPPORTED_PLATFORMS": "iphoneos iphonesimulator", "SUPPORTS_MACCATALYST": "NO",
        "LD_RUNPATH_SEARCH_PATHS": ["$(inherited)", "@executable_path/Frameworks"]
    }))
project_config_list = add("project-configs", "XCConfigurationList", buildConfigurations=project_configs, defaultConfigurationIsVisible=0, defaultConfigurationName="Release")
target_config_list = add("target-configs", "XCConfigurationList", buildConfigurations=target_configs, defaultConfigurationIsVisible=0, defaultConfigurationName="Release")
target = add("app-target", "PBXNativeTarget", buildConfigurationList=target_config_list, buildPhases=[source_phase, framework_phase, resource_phase], buildRules=[], dependencies=[], name="Tanosi", packageProductDependencies=[dependency], productName="Tanosi", productReference=product, productType="com.apple.product-type.application")
device_configs = []
for name in ['Debug', 'Release']:
    ref = add('device-config-file-'+name, 'PBXFileReference', lastKnownFileType='text.xcconfig', path=f'Config/Device-{name}.xcconfig', sourceTree='SOURCE_ROOT')
    objects[main_group]['children'].append(ref)
    device_configs.append(add('device-config-'+name, 'XCBuildConfiguration', name=name, baseConfigurationReference=ref, buildSettings={
        'INFOPLIST_FILE':'App/Info.plist', 'GENERATE_INFOPLIST_FILE':'NO',
        'SUPPORTED_PLATFORMS':'iphoneos', 'SUPPORTS_MACCATALYST':'NO',
        'LD_RUNPATH_SEARCH_PATHS':['$(inherited)', '@executable_path/Frameworks']
    }))
device_config_list = add('device-configs','XCConfigurationList',buildConfigurations=device_configs,defaultConfigurationIsVisible=0,defaultConfigurationName='Release')
vendor_links, vendor_embeds, vendor_refs = [], [], []
for name in ['CRPSmartGlasses','JL_OTALib','JL_HashPair','JLLogHelper','SpeexKit','MZEncryptSDK','openssl']:
    ref = add('vendor-'+name,'PBXFileReference',lastKnownFileType='wrapper.framework',path=f'{name}.framework',sourceTree='<group>')
    vendor_refs.append(ref)
    vendor_links.append(add('vendor-link-'+name,'PBXBuildFile',fileRef=ref))
    # Mach-O inspection: only these two are dylibs. The five other
    # framework executables are static archives and must not be embedded.
    if name in ['CRPSmartGlasses', 'SpeexKit']:
        vendor_embeds.append(add('vendor-embed-'+name,'PBXBuildFile',fileRef=ref,settings={'ATTRIBUTES':['CodeSignOnCopy','RemoveHeadersOnCopy']}))
vendor_group = add('vendor-group','PBXGroup',children=vendor_refs,path='Vendor/Frameworks',sourceTree='<group>')
objects[main_group]['children'].append(vendor_group)
device_core = add('device-core-product','XCSwiftPackageProductDependency',package=local_package,productName='TanosiCore')
device_core_link = add('device-core-link','PBXBuildFile',productRef=device_core)
device_sources = add('device-sources','PBXSourcesBuildPhase',buildActionMask=2147483647,files=[add('device-'+objects[r]['path'],'PBXBuildFile',fileRef=r) for r in app_children + shared_children],runOnlyForDeploymentPostprocessing=0)
device_frameworks = add('device-frameworks','PBXFrameworksBuildPhase',buildActionMask=2147483647,files=[device_core_link]+vendor_links,runOnlyForDeploymentPostprocessing=0)
device_embed = add('device-embed','PBXCopyFilesBuildPhase',buildActionMask=2147483647,dstPath='',dstSubfolderSpec=10,files=vendor_embeds,name='Embed Vendor Frameworks',runOnlyForDeploymentPostprocessing=0)
device_strip_vendor_architectures = add('device-strip-vendor-architectures','PBXShellScriptBuildPhase',buildActionMask=2147483647,files=[],inputPaths=['$(TARGET_BUILD_DIR)/$(FRAMEWORKS_FOLDER_PATH)/SpeexKit.framework/SpeexKit'],name='Strip Unsupported Vendor Architectures',outputPaths=[],runOnlyForDeploymentPostprocessing=0,shellPath='/bin/sh',shellScript='/bin/sh "${SRCROOT}/Scripts/strip_unsupported_vendor_architectures.sh"\n',showEnvVarsInLog=0)
device_resources = add('device-resources','PBXResourcesBuildPhase',buildActionMask=2147483647,files=[add('device-build-assets','PBXBuildFile',fileRef=assets), add('device-build-privacy','PBXBuildFile',fileRef=privacy)],runOnlyForDeploymentPostprocessing=0)
device_product = add('device-product','PBXFileReference',explicitFileType='wrapper.application',includeInIndex=0,path='TanosiDevice.app',sourceTree='BUILT_PRODUCTS_DIR')
objects[products]['children'].append(device_product)
device_target = add('device-target','PBXNativeTarget',buildConfigurationList=device_config_list,buildPhases=[device_sources,device_frameworks,device_resources,device_embed,device_strip_vendor_architectures],buildRules=[],dependencies=[],name='TanosiDevice',packageProductDependencies=[device_core],productName='TanosiDevice',productReference=device_product,productType='com.apple.product-type.application')
for target_id, phase_id, prefix in [(target, framework_phase, 'app'), (device_target, device_frameworks, 'device')]:
    for product_name, package_id in [('HaishinKit', haishin_package), ('RTMPHaishinKit', haishin_package), ('Logboard', logboard_package), ('LiteRTLM', litert_package)]:
        dep = add(prefix+'-package-'+product_name, 'XCSwiftPackageProductDependency', package=package_id, productName=product_name)
        objects[target_id]['packageProductDependencies'].append(dep)
        objects[phase_id]['files'].append(add(prefix+'-link-'+product_name,'PBXBuildFile',productRef=dep))
widget_children = []
for path in sorted((ROOT/'ClockWidget').glob('*.swift')):
    widget_children.append(add('clock-widget-'+path.name,'PBXFileReference',lastKnownFileType='sourcecode.swift',path=path.name,sourceTree='<group>'))
widget_info = add('clock-widget-info','PBXFileReference',lastKnownFileType='text.plist.xml',path='Info.plist',sourceTree='<group>')
widget_assets = add('clock-widget-assets','PBXFileReference',lastKnownFileType='folder.assetcatalog',path='Assets.xcassets',sourceTree='<group>')
objects[main_group]['children'].append(add('clock-widget-group','PBXGroup',children=widget_children+[widget_info,widget_assets],path='ClockWidget',sourceTree='<group>'))
widget_product = add('clock-widget-product','PBXFileReference',explicitFileType='wrapper.app-extension',includeInIndex=0,path='TanosiClockWidget.appex',sourceTree='BUILT_PRODUCTS_DIR')
objects[products]['children'].append(widget_product)
widget_configs = []
for name in ['Debug','Release']:
    widget_configs.append(add('clock-widget-config-'+name,'XCBuildConfiguration',name=name,baseConfigurationReference=base_config,buildSettings={
        'PRODUCT_BUNDLE_IDENTIFIER':'$(TANOSI_APP_BUNDLE_IDENTIFIER).widget', 'PRODUCT_NAME':'TanosiClockWidget',
        'INFOPLIST_FILE':'ClockWidget/Info.plist','GENERATE_INFOPLIST_FILE':'NO','IPHONEOS_DEPLOYMENT_TARGET':'26.0',
        'SUPPORTED_PLATFORMS':'iphoneos iphonesimulator','SUPPORTS_MACCATALYST':'NO',
        'APPLICATION_EXTENSION_API_ONLY':'YES','SKIP_INSTALL':'YES',
        'LD_RUNPATH_SEARCH_PATHS':['$(inherited)','@executable_path/Frameworks','@executable_path/../../Frameworks']}))
widget_config_list = add('clock-widget-configs','XCConfigurationList',buildConfigurations=widget_configs,defaultConfigurationIsVisible=0,defaultConfigurationName='Release')
widget_sources = add('clock-widget-sources','PBXSourcesBuildPhase',buildActionMask=2147483647,
    files=[add('clock-widget-build-'+objects[r]['path'],'PBXBuildFile',fileRef=r) for r in widget_children+shared_children],runOnlyForDeploymentPostprocessing=0)
widget_frameworks = add('clock-widget-frameworks','PBXFrameworksBuildPhase',buildActionMask=2147483647,files=[],runOnlyForDeploymentPostprocessing=0)
widget_resources = add('clock-widget-resources','PBXResourcesBuildPhase',buildActionMask=2147483647,files=[add('clock-widget-build-assets','PBXBuildFile',fileRef=widget_assets)],runOnlyForDeploymentPostprocessing=0)
widget_target = add('clock-widget-target','PBXNativeTarget',buildConfigurationList=widget_config_list,buildPhases=[widget_sources,widget_frameworks,widget_resources],buildRules=[],dependencies=[],name='TanosiClockWidget',packageProductDependencies=[],productName='TanosiClockWidget',productReference=widget_product,productType='com.apple.product-type.app-extension')
project = add("project", "PBXProject", attributes={"BuildIndependentTargetsInParallel": "YES", "LastUpgradeCheck": "2600"}, buildConfigurationList=project_config_list, compatibilityVersion="Xcode 14.0", developmentRegion="ko", hasScannedForEncodings=0, knownRegions=["ko", "en", "Base"], mainGroup=main_group, packageReferences=[local_package,haishin_package,logboard_package,litert_package], productRefGroup=products, projectDirPath="", projectRoot="", targets=[target, device_target, widget_target])
for host, prefix in [(target,'app'),(device_target,'device')]:
    proxy = add(prefix+'-clock-widget-proxy','PBXContainerItemProxy',containerPortal=project,proxyType=1,remoteGlobalIDString=widget_target,remoteInfo='TanosiClockWidget')
    objects[host]['dependencies'].append(add(prefix+'-clock-widget-dependency','PBXTargetDependency',target=widget_target,targetProxy=proxy))
    embed = add(prefix+'-embed-clock-widget','PBXCopyFilesBuildPhase',buildActionMask=2147483647,dstPath='',dstSubfolderSpec=13,
        files=[add(prefix+'-clock-widget-embed-file','PBXBuildFile',fileRef=widget_product,settings={'ATTRIBUTES':['RemoveHeadersOnCopy']})],name='Embed Clock Extension',runOnlyForDeploymentPostprocessing=0)
    objects[host]['buildPhases'].append(embed)
document = dict(archiveVersion=1, classes={}, objectVersion=56, objects=objects, rootObject=project)
project_dir = ROOT / "Tanosi.xcodeproj"
project_dir.mkdir(exist_ok=True)
(project_dir / "project.pbxproj").write_text("// !$*UTF8*$!\n" + render(document) + "\n", encoding="utf-8")

scheme = ET.Element("Scheme", LastUpgradeVersion="1600", version="1.3")
build = ET.SubElement(scheme, "BuildAction", parallelizeBuildables="YES", buildImplicitDependencies="YES")
entries = ET.SubElement(build, "BuildActionEntries")
entry = ET.SubElement(entries, "BuildActionEntry", buildForTesting="YES", buildForRunning="YES", buildForProfiling="YES", buildForArchiving="YES", buildForAnalyzing="YES")


def reference(parent):
    ET.SubElement(parent, "BuildableReference", BuildableIdentifier="primary", BlueprintIdentifier=target, BuildableName="Tanosi.app", BlueprintName="Tanosi", ReferencedContainer="container:Tanosi.xcodeproj")


reference(entry)
ET.SubElement(scheme, "TestAction", buildConfiguration="Debug", selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB", selectedLauncherIdentifier="Xcode.IDEFoundation.Launcher.LLDB", shouldUseLaunchSchemeArgsEnv="YES")
launch = ET.SubElement(scheme, "LaunchAction", buildConfiguration="Debug", selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB", selectedLauncherIdentifier="Xcode.IDEFoundation.Launcher.LLDB", launchStyle="0", useCustomWorkingDirectory="NO", ignoresPersistentStateOnLaunch="NO", debugDocumentVersioning="YES", allowLocationSimulation="YES")
reference(ET.SubElement(launch, "BuildableProductRunnable", runnableDebuggingMode="0"))
profile = ET.SubElement(scheme, "ProfileAction", buildConfiguration="Release", shouldUseLaunchSchemeArgsEnv="YES", savedToolIdentifier="", useCustomWorkingDirectory="NO", debugDocumentVersioning="YES")
reference(ET.SubElement(profile, "BuildableProductRunnable", runnableDebuggingMode="0"))
ET.SubElement(scheme, "AnalyzeAction", buildConfiguration="Debug")
ET.SubElement(scheme, "ArchiveAction", buildConfiguration="Release", revealArchiveInOrganizer="YES")
scheme_dir = project_dir / "xcshareddata" / "xcschemes"
scheme_dir.mkdir(parents=True, exist_ok=True)
ET.indent(scheme)
ET.ElementTree(scheme).write(scheme_dir / "TanosiSimulator.xcscheme", encoding="utf-8", xml_declaration=True)
for ref in scheme.findall('.//BuildableReference'):
    ref.set('BlueprintIdentifier', device_target)
    ref.set('BlueprintName', 'TanosiDevice')
    ref.set('BuildableName', 'TanosiDevice.app')
ET.ElementTree(scheme).write(scheme_dir / 'Tanosi.xcscheme', encoding='utf-8', xml_declaration=True)
ET.ElementTree(scheme).write(scheme_dir / 'TanosiDevice.xcscheme', encoding='utf-8', xml_declaration=True)
print(f'Generated {len(app_children)} app sources, iPhone Tanosi scheme, simulator verification scheme and 7 vendor links')
