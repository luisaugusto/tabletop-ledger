#!/usr/bin/env python3
"""Validate the narrow shared-scheme surface that PR repairs may publish."""

import re
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

# Fail closed on new executable actions, external launchables, test plans,
# custom working directories, and launch arguments/environment overrides.
ELEMENTS = {
    "Scheme": ("LastUpgradeVersion version", "BuildAction TestAction LaunchAction ProfileAction AnalyzeAction ArchiveAction"),
    "BuildAction": ("parallelizeBuildables buildImplicitDependencies", "BuildActionEntries"),
    "BuildActionEntries": ("", "BuildActionEntry"),
    "BuildActionEntry": ("buildForTesting buildForRunning buildForProfiling buildForArchiving buildForAnalyzing", "BuildableReference"),
    "BuildableReference": ("BuildableIdentifier BlueprintIdentifier BuildableName BlueprintName ReferencedContainer", ""),
    "TestAction": ("buildConfiguration selectedDebuggerIdentifier selectedLauncherIdentifier shouldUseLaunchSchemeArgsEnv codeCoverageEnabled onlyGenerateCoverageForSpecifiedTargets", "Testables CodeCoverageTargets EnvironmentVariables"),
    "EnvironmentVariables": ("", "EnvironmentVariable"),
    "EnvironmentVariable": ("key value isEnabled", ""),
    "Testables": ("", "TestableReference"),
    "TestableReference": ("skipped parallelizable", "BuildableReference"),
    "CodeCoverageTargets": ("", "BuildableReference"),
    "LaunchAction": ("buildConfiguration selectedDebuggerIdentifier selectedLauncherIdentifier launchStyle useCustomWorkingDirectory ignoresPersistentStateOnLaunch debugDocumentVersioning debugServiceExtension allowLocationSimulation", "BuildableProductRunnable"),
    "ProfileAction": ("buildConfiguration shouldUseLaunchSchemeArgsEnv savedToolIdentifier useCustomWorkingDirectory debugDocumentVersioning", "BuildableProductRunnable"),
    "BuildableProductRunnable": ("runnableDebuggingMode", "BuildableReference"),
    "AnalyzeAction": ("buildConfiguration", ""),
    "ArchiveAction": ("buildConfiguration revealArchiveInOrganizer", ""),
}


def valid_node(node):
    if node.tag not in ELEMENTS:
        return False
    attributes, children = ELEMENTS[node.tag]
    if node.attrib.keys() - set(attributes.split()):
        return False
    if (node.text or "").strip() or (node.tail or "").strip():
        return False
    if node.get("useCustomWorkingDirectory", "NO") != "NO":
        return False
    if node.get("savedToolIdentifier", ""):
        return False
    if node.tag == "EnvironmentVariables" and len(node) != 1:
        return False
    if node.tag == "EnvironmentVariable":
        return node.attrib in (
            {"key": "TABLETOP_LEDGER_TEST_JOURNAL", "value": "temporary", "isEnabled": "YES"},
            {"key": "TABLETOP_LEDGER_TEST_JOURNAL", "value": "empty", "isEnabled": "YES"},
        )
    for attr, allowed in (
        ("selectedDebuggerIdentifier", {"Xcode.DebuggerFoundation.Debugger.LLDB", ""}),
        ("selectedLauncherIdentifier", {"Xcode.IDEFoundation.Launcher.LLDB", ""}),
        ("buildConfiguration", {"Debug", "Release"}),
    ):
        if attr in node.attrib and node.get(attr) not in allowed:
            return False
    if node.tag == "BuildableReference":
        if node.get("ReferencedContainer") != "container:GameJournal.xcodeproj":
            return False
        if node.get("BuildableIdentifier", "primary") != "primary":
            return False
        if not all(re.fullmatch(r"[A-Za-z0-9_.-]+", node.get(k, "unused"))
                   for k in ("BlueprintName", "BuildableName")):
            return False
        if not re.fullmatch(r"[0-9A-Fa-f]{24}", node.get("BlueprintIdentifier", "")):
            return False
    return all(child.tag in children.split() and valid_node(child) for child in node)


def valid_scheme(data):
    if len(data) > 65536:
        return False
    try:
        xml = data.decode("utf-8")
        if re.search(r"<!\s*(?:DOCTYPE|ENTITY)\b", xml, re.I):
            return False
        # Only the normal XML declaration is allowed, not arbitrary processing instructions.
        body = re.sub(r"^\s*<\?xml\s+[^?]+\?>", "", xml, count=1)
        if "<?" in body:
            return False
        root = ET.fromstring(xml)
    except (UnicodeError, ET.ParseError, ValueError):
        return False
    return root.tag == "Scheme" and valid_node(root)


if __name__ == "__main__":
    try:
        with Path(sys.argv[1]).open("rb") as scheme:
            ok = valid_scheme(scheme.read(65537))
    except (OSError, IndexError):
        ok = False
    sys.exit(0 if ok else 1)
