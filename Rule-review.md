# Scan Only rule review

The supplemental macOS JSON was parsed as data. Its 70 tool rules and 21 project rules were compared with v3 and the later product decisions. The application only uses its Swift catalog. It neither loads that JSON at runtime nor runs its command strings.

| JSON scope | Result |
| --- | --- |
| Xcode, DeviceSupport, previews, archives and simulator inventory | Matched existing categories. Added per-platform version ranking, LastAccessedDate and selected-project fallback. All systems and devices require review, including unusable ones. |
| SwiftPM and CocoaPods | SwiftPM cache and CocoaPods downloads only. No private catalogues, whole Xcode caches, Carthage, toolchains or extra build services. |
| Gradle and Android | Narrow cache patterns, wrapper URL and matching-version evidence, JDKs, NDK and legacy bundle, SDK platforms, build tools, system images and AVDs. Broad Gradle rules, CMake, extra Android caches, JVM installations and Kotlin/Native are deferred. |
| Maven and package managers | Maven requires review. Added Berry, Cargo registry and managed checkouts, Go build and modules, Dart hosted and pnpm’s unmeasured store. Kept the matching npm, Yarn, Bun, pip, uv and Homebrew locations. No npm logs, npx tools, Deno, pre-commit, Node tool downloads, Python environments or package-manager commands. |
| JetBrains and Android Studio | Installed-product metadata, including Toolbox. Only old caches and index folders. No settings, logs, extensions or history. |
| Docker | Local socket only. Build cache and reclaimable unused images are separate. Other installation types require confirmation of locality. |
| Node, Gradle, React Native, CocoaPods, Swift, Rust, Maven, Flutter, Python | Reused matching folders and strengthened lock, Git and release checks. Deduplicated React Native children through the normal per-project rules. No nested discovery inside node_modules. No dist, extra framework outputs, setup.py-only environments or sbt-only targets. |
| Other tool and project rules | Extra languages, game engines, generic updates, temporary folders, version managers, local SDKs and model caches are outside milestone 1. AI history, VM and container disks, and privileged locations are excluded permanently. |

## Narrow exceptions

The rules match exact tool locations. Personal Keychains, credentials and configuration remain outside scope. A simulator’s own Keychains directory requires a listed device. A shipped NDK certificate requires the exact pip vendor path plus a matching NDK description and revision. Gradle’s configuration-cache keystore requires a version folder and the exact filename. Unpacked Gradle transforms are matched under the hash directory. Package headers named credentials are ordinary names. A uv sdists marker requires a regular zero-byte file and CACHEDIR.TAG. These exceptions cannot override repository, symlink, mount, unreadable-folder or project tracking checks.

Use the private report to compare allocated bytes with private storage and per-folder du values. Its root-specific evidence is intentionally separate from the repository.
