#!/usr/bin/env bash
# SPDX-License-Identifier: LGPL-3.0-or-later
# ============================================================================
#  engine-workspace.sh - generate a temporary Swift-package-only Xcode
#  workspace with a shared DishEngineTests scheme inside a caller-owned
#  scratch directory.
#
#  Suites that only exercise DishEngineTests (`test.sh lock-stats` and
#  `e2e_local.sh`) use this workspace so xcodebuild compiles only DishCore,
#  DishKernel, DishEngine and DishEngineTests — skipping Dish, DishApp,
#  DishTests, DishUITests, DishCoreTests, ArchitectureTests, actool and
#  AppIntents metadata processing without touching project.yml or
#  Dish.xcodeproj.
#
#  Usage: engine-workspace.sh <scratch-dir>
#  Prints the path to the generated .xcworkspace.
# ============================================================================

set -euo pipefail

[ $# -eq 1 ] || { echo "usage: engine-workspace.sh <scratch-dir>" >&2; exit 2; }

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
scratch="$1"
workspace="${scratch}/DishEngineOnly.xcworkspace"
schemes="${workspace}/xcshareddata/xcschemes"

mkdir -p "${schemes}"

cat > "${workspace}/contents.xcworkspacedata" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<Workspace
   version = "1.0">
   <FileRef
      location = "absolute:${repo_root}">
   </FileRef>
</Workspace>
EOF

cat > "${schemes}/DishEngineTests.xcscheme" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<Scheme
   LastUpgradeVersion = "2600"
   version = "1.7">
   <BuildAction
      parallelizeBuildables = "YES"
      buildImplicitDependencies = "YES">
      <BuildActionEntries>
         <BuildActionEntry
            buildForTesting = "YES"
            buildForRunning = "NO"
            buildForProfiling = "NO"
            buildForArchiving = "NO"
            buildForAnalyzing = "NO">
            <BuildableReference
               BuildableIdentifier = "primary"
               BlueprintIdentifier = "DishEngineTests"
               BuildableName = "DishEngineTests"
               BlueprintName = "DishEngineTests"
               ReferencedContainer = "container:${repo_root}">
            </BuildableReference>
         </BuildActionEntry>
      </BuildActionEntries>
   </BuildAction>
   <TestAction
      buildConfiguration = "Debug"
      shouldUseLaunchSchemeArgsEnv = "YES">
      <Testables>
         <TestableReference
            skipped = "NO">
            <BuildableReference
               BuildableIdentifier = "primary"
               BlueprintIdentifier = "DishEngineTests"
               BuildableName = "DishEngineTests"
               BlueprintName = "DishEngineTests"
               ReferencedContainer = "container:${repo_root}">
            </BuildableReference>
         </TestableReference>
      </Testables>
   </TestAction>
</Scheme>
EOF

echo "${workspace}"
