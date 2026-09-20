#!/usr/bin/env python3
"""Generate the checked-in Xcode project; no third-party project generator required."""
from pathlib import Path
import hashlib, json

ROOT = Path(__file__).resolve().parents[1]
objects = {}
def ident(label): return hashlib.sha256(label.encode()).hexdigest()[:24].upper()
def quote(value): return json.dumps(str(value), ensure_ascii=False)
def obj(label, isa, **fields):
    key = ident(label)
    objects[key] = '{ isa = ' + isa + '; ' + ' '.join(f'{k} = {v};' for k,v in fields.items()) + ' }'
    return key
def array(values): return '(' + ', '.join(values) + (',' if values else '') + ')'
def settings(values): return '{ ' + ' '.join(f'{k} = {quote(v)};' for k,v in values.items()) + ' }'
def configlist(label, values):
    configs = []
    for mode in ['Debug','Release']:
        v = dict(values)
        v.update({'SWIFT_OPTIMIZATION_LEVEL': '-Onone' if mode == 'Debug' else '-O',
                  'DEBUG_INFORMATION_FORMAT': 'dwarf' if mode == 'Debug' else 'dwarf-with-dsym'})
        if mode == 'Debug': v['ENABLE_TESTABILITY'] = 'YES'
        configs.append(obj(label+mode,'XCBuildConfiguration',name=quote(mode),buildSettings=settings(v)))
    return obj(label+'configs','XCConfigurationList',buildConfigurations=array(configs),defaultConfigurationIsVisible='0',defaultConfigurationName='Release')

file_refs=[];app_sources=[];resources=[];test_sources=[]
for path in sorted((ROOT/'VelaIPA').rglob('*')) + [ROOT/'Tests/CoreTests.swift']:
    if not path.is_file(): continue
    rel=path.relative_to(ROOT).as_posix()
    types={'.swift':'sourcecode.swift','.c':'sourcecode.c.c','.h':'sourcecode.c.h','.plist':'text.plist.xml','.js':'sourcecode.javascript'}
    ref=obj('file:'+rel,'PBXFileReference',lastKnownFileType=quote(types.get(path.suffix,'text')),path=quote(rel),sourceTree=quote('<group>'))
    file_refs.append(ref)
    if path.suffix in ['.swift','.c','.js']:
        build=obj('build:'+rel,'PBXBuildFile',fileRef=ref)
        (test_sources if rel.startswith('Tests/') else resources if path.suffix=='.js' else app_sources).append(build)

app_product=obj('app-product','PBXFileReference',explicitFileType=quote('wrapper.application'),includeInIndex='0',path=quote('VelaIPA.app'),sourceTree='BUILT_PRODUCTS_DIR')
test_product=obj('test-product','PBXFileReference',explicitFileType=quote('wrapper.cfbundle'),includeInIndex='0',path=quote('VelaIPATests.xctest'),sourceTree='BUILT_PRODUCTS_DIR')
products=obj('products','PBXGroup',children=array([app_product,test_product]),name='Products',sourceTree=quote('<group>'))
main_group=obj('main-group','PBXGroup',children=array(file_refs+[products]),sourceTree=quote('<group>'))
def phase(label, isa, files): return obj(label,isa,buildActionMask='2147483647',files=array(files),runOnlyForDeploymentPostprocessing='0')
app_phases=[phase('app-sources','PBXSourcesBuildPhase',app_sources),phase('app-frameworks','PBXFrameworksBuildPhase',[]),phase('app-resources','PBXResourcesBuildPhase',resources)]
test_phases=[phase('test-sources','PBXSourcesBuildPhase',test_sources),phase('test-frameworks','PBXFrameworksBuildPhase',[]),phase('test-resources','PBXResourcesBuildPhase',[])]
project_settings={'CLANG_ENABLE_MODULES':'YES','CLANG_ENABLE_OBJC_ARC':'YES','GCC_C_LANGUAGE_STANDARD':'gnu11',
    'IPHONEOS_DEPLOYMENT_TARGET':'17.0','SDKROOT':'iphoneos','SWIFT_VERSION':'5.0','SWIFT_STRICT_CONCURRENCY':'minimal',
    'GCC_WARN_64_TO_32_BIT_CONVERSION':'YES','CLANG_WARN_DOCUMENTATION_COMMENTS':'YES'}
app_settings={'PRODUCT_NAME':'$(TARGET_NAME)','PRODUCT_BUNDLE_IDENTIFIER':'com.qiusan.velaipa','INFOPLIST_FILE':'VelaIPA/Info.plist',
    'GENERATE_INFOPLIST_FILE':'NO','SWIFT_OBJC_BRIDGING_HEADER':'VelaIPA/VelaIPA-Bridging-Header.h','OTHER_LDFLAGS':'$(inherited) -lz',
    'CODE_SIGN_STYLE':'Automatic','TARGETED_DEVICE_FAMILY':'1,2','MARKETING_VERSION':'0.1.19','CURRENT_PROJECT_VERSION':'20',
    'SUPPORTED_PLATFORMS':'iphoneos iphonesimulator','SUPPORTS_MACCATALYST':'NO','LD_RUNPATH_SEARCH_PATHS':'$(inherited) @executable_path/Frameworks'}
app_id=obj('app-target','PBXNativeTarget',buildConfigurationList=configlist('app',app_settings),buildPhases=array(app_phases),buildRules='()',dependencies='()',name='VelaIPA',productName='VelaIPA',productReference=app_product,productType=quote('com.apple.product-type.application'))
proxy=obj('test-proxy','PBXContainerItemProxy',containerPortal=ident('project'),proxyType='1',remoteGlobalIDString=app_id,remoteInfo='VelaIPA')
dependency=obj('test-dependency','PBXTargetDependency',target=app_id,targetProxy=proxy)
test_settings={'PRODUCT_NAME':'$(TARGET_NAME)','PRODUCT_BUNDLE_IDENTIFIER':'com.qiusan.velaipa.tests','GENERATE_INFOPLIST_FILE':'YES',
    'TEST_HOST':'$(BUILT_PRODUCTS_DIR)/VelaIPA.app/VelaIPA',
    'BUNDLE_LOADER':'$(TEST_HOST)','CODE_SIGN_STYLE':'Automatic','TARGETED_DEVICE_FAMILY':'1,2',
    'LD_RUNPATH_SEARCH_PATHS':'$(inherited) @executable_path/Frameworks @loader_path/Frameworks'}
test_id=obj('test-target','PBXNativeTarget',buildConfigurationList=configlist('test',test_settings),buildPhases=array(test_phases),buildRules='()',dependencies=array([dependency]),name='VelaIPATests',productName='VelaIPATests',productReference=test_product,productType=quote('com.apple.product-type.bundle.unit-test'))
project_id=obj('project','PBXProject',attributes='{ LastUpgradeCheck = 1600; BuildIndependentTargetsInParallel = YES; }',
    buildConfigurationList=configlist('project',project_settings),compatibilityVersion=quote('Xcode 14.0'),developmentRegion='zh-Hans',
    knownRegions=array([quote('zh-Hans'),'en','Base']),mainGroup=main_group,productRefGroup=products,projectDirPath=quote(''),projectRoot=quote(''),targets=array([app_id,test_id]))
text='// !$*UTF8*$!\n{ archiveVersion = 1; classes = {}; objectVersion = 56; objects = {\n'
text+='\n'.join(f'{k} = {v};' for k,v in objects.items())
text+=f'\n}}; rootObject = {project_id}; }}\n'
(ROOT/'VelaIPA.xcodeproj/project.pbxproj').write_text(text)
scheme=f'''<?xml version="1.0" encoding="UTF-8"?>
<Scheme LastUpgradeVersion="1600" version="1.3">
 <BuildAction parallelizeBuildables="YES" buildImplicitDependencies="YES"><BuildActionEntries>
  <BuildActionEntry buildForTesting="YES" buildForRunning="YES" buildForProfiling="YES" buildForArchiving="YES" buildForAnalyzing="YES"><BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{app_id}" BuildableName="VelaIPA.app" BlueprintName="VelaIPA" ReferencedContainer="container:VelaIPA.xcodeproj"/></BuildActionEntry>
 </BuildActionEntries></BuildAction>
 <TestAction buildConfiguration="Debug" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.IDEFoundation.Launcher.LLDB" shouldUseLaunchSchemeArgsEnv="YES"><Testables>
  <TestableReference skipped="NO"><BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{test_id}" BuildableName="VelaIPATests.xctest" BlueprintName="VelaIPATests" ReferencedContainer="container:VelaIPA.xcodeproj"/></TestableReference>
 </Testables></TestAction>
 <LaunchAction buildConfiguration="Debug" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.IDEFoundation.Launcher.LLDB" launchStyle="0" useCustomWorkingDirectory="NO" ignoresPersistentStateOnLaunch="NO" debugDocumentVersioning="YES" debugServiceExtension="internal" allowLocationSimulation="YES"><BuildableProductRunnable runnableDebuggingMode="0"><BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{app_id}" BuildableName="VelaIPA.app" BlueprintName="VelaIPA" ReferencedContainer="container:VelaIPA.xcodeproj"/></BuildableProductRunnable></LaunchAction>
 <ProfileAction buildConfiguration="Release" shouldUseLaunchSchemeArgsEnv="YES" savedToolIdentifier="" useCustomWorkingDirectory="NO" debugDocumentVersioning="YES"><BuildableProductRunnable runnableDebuggingMode="0"><BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{app_id}" BuildableName="VelaIPA.app" BlueprintName="VelaIPA" ReferencedContainer="container:VelaIPA.xcodeproj"/></BuildableProductRunnable></ProfileAction>
 <AnalyzeAction buildConfiguration="Debug"/>
 <ArchiveAction buildConfiguration="Release" revealArchiveInOrganizer="YES"/>
</Scheme>'''
(ROOT/'VelaIPA.xcodeproj/xcshareddata/xcschemes/VelaIPA.xcscheme').write_text(scheme)
print('Generated VelaIPA.xcodeproj with app and hosted XCTest targets')
