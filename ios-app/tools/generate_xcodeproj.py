#!/usr/bin/env python3
"""
Sinh Kienplayer.xcodeproj/project.pbxproj từ cây thư mục Kienplayer/.
Chạy:  python3 tools/generate_xcodeproj.py
Không phụ thuộc XcodeGen. Chạy lại mỗi khi thêm/xoá file .swift.
"""

import os
import hashlib

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
APP_NAME = "Kienplayer"
BUNDLE_ID = "com.personal.kienplayer"
MARKETING_VERSION = "1.0.24"
BUILD_NUMBER = "24"


def uid(*parts):
    """UUID 24 hex ổn định (cùng input -> cùng UUID, không đổi giữa các lần chạy)."""
    digest = hashlib.md5("|".join(parts).encode("utf-8")).hexdigest().upper()
    return digest[:24]


class Node:
    def __init__(self, path, is_dir):
        self.path = path          # đường dẫn tương đối từ ROOT
        self.is_dir = is_dir
        self.children = []
        self.name = os.path.basename(path)


def collect_files(rel_dir):
    nodes = []
    abs_dir = os.path.join(ROOT, rel_dir)
    for entry in sorted(os.listdir(abs_dir)):
        if entry.startswith("."):
            continue
        rel = os.path.join(rel_dir, entry)
        abs_path = os.path.join(ROOT, rel)
        if os.path.isdir(abs_path):
            if entry.endswith(".xcassets") or entry.endswith(".xcodeproj"):
                nodes.append(Node(rel, False))
            else:
                node = Node(rel, True)
                node.children = collect_files(rel)
                if node.children:
                    nodes.append(node)
        else:
            nodes.append(Node(rel, False))
    return nodes


def file_type(path):
    lower = path.lower()
    if lower.endswith(".swift"):
        return "sourcecode.swift"
    if lower.endswith(".xcassets"):
        return "folder.assetcatalog"
    if lower.endswith(".plist"):
        return "text.plist.xml"
    if lower.endswith(".png"):
        return "image.png"
    if lower.endswith(".jpg") or lower.endswith(".jpeg"):
        return "image.jpeg"
    if lower.endswith(".md"):
        return "net.daringfireball.markdown"
    if lower.endswith(".json"):
        return "text.json"
    return "file"


def file_ref_id(path):
    return uid("fileref", path)


def build_file_id(path):
    return uid("buildfile", path)


def group_id(path):
    return uid("group", path)


def is_source(path):
    return path.endswith(".swift")


def is_resource(path):
    return path.endswith(".xcassets")


def emit_children(nodes, indent, lines):
    """Ghi danh sách children (chỉ UUID tham chiếu) của một PBXGroup."""
    pad = "\t" * indent
    for node in nodes:
        ref = group_id(node.path) if node.is_dir else file_ref_id(node.path)
        lines.append(f"{pad}{ref} /* {node.name} */,\n")


def emit_group_definitions(nodes, lines, indent=2):
    """Ghi định nghĩa PBXGroup cho từng thư mục con (đệ quy)."""
    pad = "\t" * indent
    for node in nodes:
        if not node.is_dir:
            continue
        lines.append(f"{pad}{group_id(node.path)} /* {node.name} */ = {{\n")
        lines.append(f"{pad}\tisa = PBXGroup;\n")
        lines.append(f"{pad}\tchildren = (\n")
        emit_children(node.children, indent + 2, lines)
        lines.append(f"{pad}\t);\n")
        lines.append(f"{pad}\tpath = {node.name};\n")
        lines.append(f"{pad}\tsourceTree = \"<group>\";\n")
        lines.append(f"{pad}}};\n")
        emit_group_definitions(node.children, lines, indent)


def flatten(nodes, out=None):
    if out is None:
        out = []
    for node in nodes:
        if node.is_dir:
            flatten(node.children, out)
        else:
            out.append(node.path)
    return out


def iter_file_nodes(nodes, out=None):
    if out is None:
        out = []
    for node in nodes:
        if node.is_dir:
            iter_file_nodes(node.children, out)
        else:
            out.append(node)
    return out


def build_phase_lines(files, phase_id, comment):
    lines = [f"\t\t{phase_id} /* {comment} */ = {{\n",
             "\t\t\tisa = PBXSourcesBuildPhase;\n",
             "\t\t\tbuildActionMask = 2147483647;\n",
             "\t\t\tfiles = (\n"]
    for path in files:
        lines.append(f"\t\t\t\t{build_file_id(path)} /* {os.path.basename(path)} in Sources */,\n")
    lines += ["\t\t\t);\n", "\t\t\trunOnlyForDeploymentPostprocessing = 0;\n", "\t\t};\n"]
    return lines


def build_resource_phase(files, phase_id):
    lines = [f"\t\t{phase_id} /* Resources */ = {{\n",
             "\t\t\tisa = PBXResourcesBuildPhase;\n",
             "\t\t\tbuildActionMask = 2147483647;\n",
             "\t\t\tfiles = (\n"]
    for path in files:
        lines.append(f"\t\t\t\t{build_file_id(path)} /* {os.path.basename(path)} in Resources */,\n")
    lines += ["\t\t\t);\n", "\t\t\trunOnlyForDeploymentPostprocessing = 0;\n", "\t\t};\n"]
    return lines


def main():
    app_dir = APP_NAME
    nodes = collect_files(app_dir)
    all_files = flatten(nodes)

    sources = [p for p in all_files if is_source(p)]
    resources = [p for p in all_files if is_resource(p)]

    info_plist = os.path.join(app_dir, "Resources", "Info.plist")

    proj_id = uid("project", APP_NAME)
    target_id = uid("target", APP_NAME)
    product_id = uid("product", APP_NAME)
    main_group_id = uid("group", "main")
    app_group_id = group_id(app_dir)
    products_group_id = uid("group", "Products")
    frameworks_group_id = uid("group", "Frameworks")
    sources_phase = uid("phase", "sources")
    frameworks_phase = uid("phase", "frameworks")
    resources_phase = uid("phase", "resources")
    project_cfg_list = uid("cfglist", "project")
    target_cfg_list = uid("cfglist", "target")
    proj_debug = uid("cfg", "project", "Debug")
    proj_release = uid("cfg", "project", "Release")
    target_debug = uid("cfg", "target", "Debug")
    target_release = uid("cfg", "target", "Release")

    frameworks = ["AVFoundation.framework", "AVKit.framework", "Network.framework", "WebKit.framework"]

    lines = []
    lines.append("// !$*UTF8*$!\n")
    lines.append("{\n")
    lines.append("\tarchiveVersion = 1;\n")
    lines.append("\tclasses = {\n\t};\n")
    lines.append("\tobjectVersion = 56;\n")
    lines.append("\tobjects = {\n")

    # ---- PBXBuildFile
    lines.append("\n/* Begin PBXBuildFile section */\n")
    for path in sources + resources:
        lines.append(
            f"\t\t{build_file_id(path)} /* {os.path.basename(path)} in "
            f"{'Sources' if is_source(path) else 'Resources'} */ = "
            f"{{isa = PBXBuildFile; fileRef = {file_ref_id(path)} /* {os.path.basename(path)} */; }};\n"
        )
    lines.append("/* End PBXBuildFile section */\n")

    # ---- PBXFileReference
    lines.append("\n/* Begin PBXFileReference section */\n")
    lines.append(
        f"\t\t{product_id} /* {APP_NAME}.app */ = {{isa = PBXFileReference; explicitFileType = wrapper.application; "
        f"includeInIndex = 0; path = {APP_NAME}.app; sourceTree = BUILT_PRODUCTS_DIR; }};\n"
    )
    for fw in frameworks:
        lines.append(
            f"\t\t{uid('sdk', fw)} /* {fw} */ = {{isa = PBXFileReference; lastKnownFileType = wrapper.framework; "
            f"name = {fw}; path = System/Library/Frameworks/{fw}; sourceTree = SDKROOT; }};\n"
        )
    for node in iter_file_nodes(nodes):
        lines.append(
            f"\t\t{file_ref_id(node.path)} /* {node.name} */ = "
            f"{{isa = PBXFileReference; lastKnownFileType = {file_type(node.path)}; "
            f"name = {node.name}; path = {node.name}; sourceTree = \"<group>\"; }};\n"
        )
    lines.append("/* End PBXFileReference section */\n")

    # ---- PBXFrameworksBuildPhase
    lines.append("\n/* Begin PBXFrameworksBuildPhase section */\n")
    lines.append(f"\t\t{frameworks_phase} /* Frameworks */ = {{\n")
    lines.append("\t\t\tisa = PBXFrameworksBuildPhase;\n")
    lines.append("\t\t\tbuildActionMask = 2147483647;\n")
    lines.append("\t\t\tfiles = (\n")
    for fw in frameworks:
        lines.append(f"\t\t\t\t{uid('buildfile-sdk', fw)} /* {fw} in Frameworks */,\n")
    lines.append("\t\t\t);\n")
    lines.append("\t\t\trunOnlyForDeploymentPostprocessing = 0;\n")
    lines.append("\t\t};\n")
    lines.append("/* End PBXFrameworksBuildPhase section */\n")

    # ---- PBXBuildFile cho frameworks (phải khai báo trước khi dùng)
    # gộp vào section PBXBuildFile ở trên là lý tưởng, nhưng pbxproj cho phép thứ tự bất kỳ
    fw_build_lines = []
    for fw in frameworks:
        fw_build_lines.append(
            f"\t\t{uid('buildfile-sdk', fw)} /* {fw} in Frameworks */ = "
            f"{{isa = PBXBuildFile; fileRef = {uid('sdk', fw)} /* {fw} */; }};\n"
        )

    # ---- PBXGroup
    lines.append("\n/* Begin PBXGroup section */\n")
    # main group
    lines.append(f"\t\t{main_group_id} = {{\n\t\t\tisa = PBXGroup;\n\t\t\tchildren = (\n")
    lines.append(f"\t\t\t\t{app_group_id} /* {APP_NAME} */,\n")
    lines.append(f"\t\t\t\t{frameworks_group_id} /* Frameworks */,\n")
    lines.append(f"\t\t\t\t{products_group_id} /* Products */,\n")
    lines.append("\t\t\t);\n\t\t\tsourceTree = \"<group>\";\n\t\t};\n")

    # app group
    lines.append(f"\t\t{app_group_id} /* {APP_NAME} */ = {{\n\t\t\tisa = PBXGroup;\n\t\t\tchildren = (\n")
    for node in nodes:
        lines.append(f"\t\t\t\t{group_id(node.path) if node.is_dir else file_ref_id(node.path)} /* {node.name} */,\n")
    lines.append("\t\t\t);\n")
    lines.append(f"\t\t\tpath = {APP_NAME};\n\t\t\tsourceTree = \"<group>\";\n\t\t}};\n")

    # sub groups (định nghĩa) — children chỉ là tham chiếu
    group_lines = []
    emit_group_definitions(nodes, group_lines, 2)
    lines.extend(group_lines)

    # frameworks group
    lines.append(f"\t\t{frameworks_group_id} /* Frameworks */ = {{\n\t\t\tisa = PBXGroup;\n\t\t\tchildren = (\n")
    for fw in frameworks:
        lines.append(f"\t\t\t\t{uid('sdk', fw)} /* {fw} */,\n")
    lines.append("\t\t\t);\n\t\t\tname = Frameworks;\n\t\t\tsourceTree = \"<group>\";\n\t\t};\n")

    # products group
    lines.append(f"\t\t{products_group_id} /* Products */ = {{\n\t\t\tisa = PBXGroup;\n\t\t\tchildren = (\n")
    lines.append(f"\t\t\t\t{product_id} /* {APP_NAME}.app */,\n")
    lines.append("\t\t\t);\n\t\t\tname = Products;\n\t\t\tsourceTree = \"<group>\";\n\t\t};\n")
    lines.append("/* End PBXGroup section */\n")

    # ---- PBXNativeTarget
    lines.append("\n/* Begin PBXNativeTarget section */\n")
    lines.append(f"\t\t{target_id} /* {APP_NAME} */ = {{\n")
    lines.append("\t\t\tisa = PBXNativeTarget;\n")
    lines.append(f"\t\t\tbuildConfigurationList = {target_cfg_list} /* Build configuration list for PBXNativeTarget \"{APP_NAME}\" */;\n")
    lines.append("\t\t\tbuildPhases = (\n")
    lines.append(f"\t\t\t\t{sources_phase} /* Sources */,\n")
    lines.append(f"\t\t\t\t{frameworks_phase} /* Frameworks */,\n")
    lines.append(f"\t\t\t\t{resources_phase} /* Resources */,\n")
    lines.append("\t\t\t);\n")
    lines.append("\t\t\tbuildRules = (\n\t\t\t);\n")
    lines.append("\t\t\tdependencies = (\n\t\t\t);\n")
    lines.append(f"\t\t\tname = {APP_NAME};\n")
    lines.append(f"\t\t\tproductName = {APP_NAME};\n")
    lines.append(f"\t\t\tproductReference = {product_id} /* {APP_NAME}.app */;\n")
    lines.append("\t\t\tproductType = \"com.apple.product-type.application\";\n")
    lines.append("\t\t};\n")
    lines.append("/* End PBXNativeTarget section */\n")

    # ---- PBXProject
    lines.append("\n/* Begin PBXProject section */\n")
    lines.append(f"\t\t{proj_id} /* Project object */ = {{\n")
    lines.append("\t\t\tisa = PBXProject;\n")
    lines.append(f"\t\t\tattributes = {{\n")
    lines.append("\t\t\t\tBuildIndependentTargetsInParallel = 1;\n")
    lines.append("\t\t\t\tLastSwiftUpdateCheck = 1500;\n")
    lines.append("\t\t\t\tLastUpgradeCheck = 1500;\n")
    lines.append("\t\t\t\tTargetAttributes = {\n")
    lines.append(f"\t\t\t\t\t{target_id} = {{\n")
    lines.append("\t\t\t\t\t\tCreatedOnToolsVersion = 15.0;\n")
    lines.append("\t\t\t\t\t};\n")
    lines.append("\t\t\t\t};\n")
    lines.append("\t\t\t};\n")
    lines.append(f"\t\t\tbuildConfigurationList = {project_cfg_list} /* Build configuration list for PBXProject \"{APP_NAME}\" */;\n")
    lines.append("\t\t\tcompatibilityVersion = \"Xcode 14.0\";\n")
    lines.append("\t\t\tdevelopmentRegion = vi;\n")
    lines.append("\t\t\thasScannedForEncodings = 0;\n")
    lines.append("\t\t\tknownRegions = (\n\t\t\t\tvi,\n\t\t\t\ten,\n\t\t\t\tBase,\n\t\t\t);\n")
    lines.append(f"\t\t\tmainGroup = {main_group_id};\n")
    lines.append(f"\t\t\tproductRefGroup = {products_group_id} /* Products */;\n")
    lines.append("\t\t\tprojectDirPath = \"\";\n")
    lines.append("\t\t\tprojectRoot = \"\";\n")
    lines.append("\t\t\ttargets = (\n")
    lines.append(f"\t\t\t\t{target_id} /* {APP_NAME} */,\n")
    lines.append("\t\t\t);\n")
    lines.append("\t\t};\n")
    lines.append("/* End PBXProject section */\n")

    # ---- Resources / Sources build phases
    lines.append("\n/* Begin PBXResourcesBuildPhase section */\n")
    lines.extend(build_resource_phase(resources, resources_phase))
    lines.append("/* End PBXResourcesBuildPhase section */\n")

    lines.append("\n/* Begin PBXSourcesBuildPhase section */\n")
    lines.extend(build_phase_lines(sources, sources_phase, "Sources"))
    lines.append("/* End PBXSourcesBuildPhase section */\n")

    # ---- XCBuildConfiguration
    lines.append("\n/* Begin XCBuildConfiguration section */\n")

    common_project_settings = """\t\t\t\tALWAYS_SEARCH_USER_PATHS = NO;
\t\t\t\tCLANG_ANALYZER_NONNULL = YES;
\t\t\t\tCLANG_ENABLE_MODULES = YES;
\t\t\t\tCLANG_ENABLE_OBJC_ARC = YES;
\t\t\t\tCLANG_WARN_BLOCK_CAPTURE_AUTORELEASING = YES;
\t\t\t\tCLANG_WARN_BOOL_CONVERSION = YES;
\t\t\t\tCLANG_WARN_COMMA = YES;
\t\t\t\tCLANG_WARN_CONSTANT_CONVERSION = YES;
\t\t\t\tCLANG_WARN_DEPRECATED_OBJC_IMPLEMENTATIONS = YES;
\t\t\t\tCLANG_WARN_DIRECT_OBJC_ISA_USAGE = YES_ERROR;
\t\t\t\tCLANG_WARN_DOCUMENTATION_COMMENTS = YES;
\t\t\t\tCLANG_WARN_EMPTY_BODY = YES;
\t\t\t\tCLANG_WARN_ENUM_CONVERSION = YES;
\t\t\t\tCLANG_WARN_INFINITE_RECURSION = YES;
\t\t\t\tCLANG_WARN_INT_CONVERSION = YES;
\t\t\t\tCLANG_WARN_OBJC_ROOT_CLASS = YES_ERROR;
\t\t\t\tCLANG_WARN_SUSPICIOUS_MOVE = YES;
\t\t\t\tCLANG_WARN_UNREACHABLE_CODE = YES;
\t\t\t\tCOPY_PHASE_STRIP = NO;
\t\t\t\tENABLE_STRICT_OBJC_MSGSEND = YES;
\t\t\t\tGCC_C_LANGUAGE_STANDARD = gnu17;
\t\t\t\tGCC_NO_COMMON_BLOCKS = YES;
\t\t\t\tGCC_WARN_64_TO_32_BIT_CONVERSION = YES;
\t\t\t\tGCC_WARN_ABOUT_RETURN_TYPE = YES_ERROR;
\t\t\t\tGCC_WARN_UNDECLARED_SELECTOR = YES;
\t\t\t\tGCC_WARN_UNINITIALIZED_AUTOS = YES_AGGRESSIVE;
\t\t\t\tGCC_WARN_UNUSED_FUNCTION = YES;
\t\t\t\tGCC_WARN_UNUSED_VARIABLE = YES;
\t\t\t\tIPHONEOS_DEPLOYMENT_TARGET = 15.0;
\t\t\t\tMTL_FAST_MATH = YES;
\t\t\t\tSDKROOT = iphoneos;
\t\t\t\tSWIFT_VERSION = 5.0;
"""

    target_settings = f"""\t\t\t\tASSETCATALOG_COMPILER_APPICON_NAME = AppIcon;
\t\t\t\tASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME = AccentColor;
\t\t\t\tCODE_SIGN_STYLE = Automatic;
\t\t\t\tCURRENT_PROJECT_VERSION = {BUILD_NUMBER};
\t\t\t\tDEVELOPMENT_TEAM = "";
\t\t\t\tENABLE_PREVIEWS = YES;
\t\t\t\tGENERATE_INFOPLIST_FILE = NO;
\t\t\t\tINFOPLIST_FILE = {APP_NAME}/Resources/Info.plist;
\t\t\t\tLD_RUNPATH_SEARCH_PATHS = (
\t\t\t\t\t"$(inherited)",
\t\t\t\t\t"@executable_path/Frameworks",
\t\t\t\t);
\t\t\t\tMARKETING_VERSION = {MARKETING_VERSION};
\t\t\t\tPRODUCT_BUNDLE_IDENTIFIER = {BUNDLE_ID};
\t\t\t\tPRODUCT_NAME = "$(TARGET_NAME)";
\t\t\t\tSUPPORTED_PLATFORMS = "iphoneos iphonesimulator";
\t\t\t\tSUPPORTS_MACCATALYST = NO;
\t\t\t\tSWIFT_EMIT_LOC_STRINGS = YES;
\t\t\t\tSWIFT_VERSION = 5.0;
\t\t\t\tTARGETED_DEVICE_FAMILY = "1,2";
"""

    lines.append(f"\t\t{proj_debug} /* Debug */ = {{\n\t\t\tisa = XCBuildConfiguration;\n\t\t\tbuildSettings = {{\n")
    lines.append(common_project_settings)
    lines.append("\t\t\t\tDEBUG_INFORMATION_FORMAT = dwarf;\n")
    lines.append("\t\t\t\tENABLE_TESTABILITY = YES;\n")
    lines.append("\t\t\t\tGCC_DYNAMIC_NO_PIC = NO;\n")
    lines.append("\t\t\t\tGCC_OPTIMIZATION_LEVEL = 0;\n")
    lines.append("\t\t\t\tGCC_PREPROCESSOR_DEFINITIONS = (\n\t\t\t\t\t\"DEBUG=1\",\n\t\t\t\t\t\"$(inherited)\",\n\t\t\t\t);\n")
    lines.append("\t\t\t\tONLY_ACTIVE_ARCH = YES;\n")
    lines.append("\t\t\t\tSWIFT_ACTIVE_COMPILATION_CONDITIONS = DEBUG;\n")
    lines.append("\t\t\t\tSWIFT_OPTIMIZATION_LEVEL = \"-Onone\";\n")
    lines.append("\t\t\t};\n\t\t\tname = Debug;\n\t\t};\n")

    lines.append(f"\t\t{proj_release} /* Release */ = {{\n\t\t\tisa = XCBuildConfiguration;\n\t\t\tbuildSettings = {{\n")
    lines.append(common_project_settings)
    lines.append("\t\t\t\tDEBUG_INFORMATION_FORMAT = \"dwarf-with-dsym\";\n")
    lines.append("\t\t\t\tENABLE_NS_ASSERTIONS = NO;\n")
    lines.append("\t\t\t\tSWIFT_COMPILATION_MODE = wholemodule;\n")
    lines.append("\t\t\t\tVALIDATE_PRODUCT = YES;\n")
    lines.append("\t\t\t};\n\t\t\tname = Release;\n\t\t};\n")

    lines.append(f"\t\t{target_debug} /* Debug */ = {{\n\t\t\tisa = XCBuildConfiguration;\n\t\t\tbuildSettings = {{\n")
    lines.append(target_settings)
    lines.append("\t\t\t};\n\t\t\tname = Debug;\n\t\t};\n")

    lines.append(f"\t\t{target_release} /* Release */ = {{\n\t\t\tisa = XCBuildConfiguration;\n\t\t\tbuildSettings = {{\n")
    lines.append(target_settings)
    lines.append("\t\t\t};\n\t\t\tname = Release;\n\t\t};\n")

    lines.append("/* End XCBuildConfiguration section */\n")

    # ---- XCConfigurationList
    lines.append("\n/* Begin XCConfigurationList section */\n")
    lines.append(f"\t\t{project_cfg_list} /* Build configuration list for PBXProject \"{APP_NAME}\" */ = {{\n")
    lines.append("\t\t\tisa = XCConfigurationList;\n")
    lines.append("\t\t\tbuildConfigurations = (\n")
    lines.append(f"\t\t\t\t{proj_debug} /* Debug */,\n")
    lines.append(f"\t\t\t\t{proj_release} /* Release */,\n")
    lines.append("\t\t\t);\n")
    lines.append("\t\t\tdefaultConfigurationIsVisible = 0;\n")
    lines.append("\t\t\tdefaultConfigurationName = Release;\n")
    lines.append("\t\t};\n")

    lines.append(f"\t\t{target_cfg_list} /* Build configuration list for PBXNativeTarget \"{APP_NAME}\" */ = {{\n")
    lines.append("\t\t\tisa = XCConfigurationList;\n")
    lines.append("\t\t\tbuildConfigurations = (\n")
    lines.append(f"\t\t\t\t{target_debug} /* Debug */,\n")
    lines.append(f"\t\t\t\t{target_release} /* Release */,\n")
    lines.append("\t\t\t);\n")
    lines.append("\t\t\tdefaultConfigurationIsVisible = 0;\n")
    lines.append("\t\t\tdefaultConfigurationName = Release;\n")
    lines.append("\t\t};\n")
    lines.append("/* End XCConfigurationList section */\n")

    # ---- frameworks build files (chèn trước khi đóng objects)
    lines.append("\n/* Begin PBXFrameworksBuildFileRefs section */\n")
    for line in fw_build_lines:
        lines.append(line)
    lines.append("/* End PBXFrameworksBuildFileRefs section */\n")

    lines.append("\t};\n")
    lines.append(f"\trootObject = {proj_id} /* Project object */;\n")
    lines.append("}\n")

    proj_dir = os.path.join(ROOT, f"{APP_NAME}.xcodeproj")
    os.makedirs(proj_dir, exist_ok=True)
    with open(os.path.join(proj_dir, "project.pbxproj"), "w", encoding="utf-8") as handle:
        handle.write("".join(lines))

    write_scheme(proj_dir, target_id)
    print(f"OK: {len(sources)} swift files, {len(resources)} asset catalogs")
    print(f"project: {proj_dir}/project.pbxproj")


def write_scheme(proj_dir, target_id):
    scheme_dir = os.path.join(proj_dir, "xcshareddata", "xcschemes")
    os.makedirs(scheme_dir, exist_ok=True)
    scheme = f"""<?xml version="1.0" encoding="UTF-8"?>
<Scheme LastUpgradeVersion = "1500" version = "1.7">
   <BuildAction parallelizeBuildables = "YES" buildImplicitDependencies = "YES">
      <BuildActionEntries>
         <BuildActionEntry buildForTesting = "YES" buildForRunning = "YES" buildForProfiling = "YES" buildForArchiving = "YES" buildForAnalyzing = "YES">
            <BuildableReference
               BuildableIdentifier = "primary"
               BlueprintIdentifier = "{target_id}"
               BuildableName = "{APP_NAME}.app"
               BlueprintName = "{APP_NAME}"
               ReferencedContainer = "container:{APP_NAME}.xcodeproj">
            </BuildableReference>
         </BuildActionEntry>
      </BuildActionEntries>
   </BuildAction>
   <TestAction buildConfiguration = "Debug" selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB" shouldUseLaunchSchemeArgsEnv = "YES">
      <Testables>
      </Testables>
   </TestAction>
   <LaunchAction buildConfiguration = "Debug" selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB" launchStyle = "0" useCustomWorkingDirectory = "NO" ignoresPersistentStateOnLaunch = "NO" debugDocumentVersioning = "YES" debugServiceExtension = "internal" allowLocationSimulation = "YES">
      <BuildableProductRunnable runnableDebuggingMode = "0">
         <BuildableReference
            BuildableIdentifier = "primary"
            BlueprintIdentifier = "{target_id}"
            BuildableName = "{APP_NAME}.app"
            BlueprintName = "{APP_NAME}"
            ReferencedContainer = "container:{APP_NAME}.xcodeproj">
         </BuildableReference>
      </BuildableProductRunnable>
   </LaunchAction>
   <ProfileAction buildConfiguration = "Release" shouldUseLaunchSchemeArgsEnv = "YES" savedToolIdentifier = "" useCustomWorkingDirectory = "NO" debugDocumentVersioning = "YES">
      <BuildableProductRunnable runnableDebuggingMode = "0">
         <BuildableReference
            BuildableIdentifier = "primary"
            BlueprintIdentifier = "{target_id}"
            BuildableName = "{APP_NAME}.app"
            BlueprintName = "{APP_NAME}"
            ReferencedContainer = "container:{APP_NAME}.xcodeproj">
         </BuildableReference>
      </BuildableProductRunnable>
   </ProfileAction>
   <AnalyzeAction buildConfiguration = "Debug">
   </AnalyzeAction>
   <ArchiveAction buildConfiguration = "Release" revealArchiveInOrganizer = "YES">
   </ArchiveAction>
</Scheme>
"""
    with open(os.path.join(scheme_dir, f"{APP_NAME}.xcscheme"), "w", encoding="utf-8") as handle:
        handle.write(scheme)


if __name__ == "__main__":
    main()
