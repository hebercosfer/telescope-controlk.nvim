# The CMake project of the folder Neovim works in

Approved by the owner 2026-12-16, from the v0.3.0 release-candidate test (a superbuild whose
sub-projects took over `cm` as files in them were opened). Ships in 0.3.

## Intent
`cm`, `cmo` and `ct` keep one project and one build folder while the user moves through it: the
project of the folder Neovim was started in (its global working directory, which `:cd` moves), not
of the file in the current window.

## Rules
1. A build folder chosen under the start folder names the project: the source folder in its
   `CMakeCache.txt`. This works from above the project too (a superbuild in `superbuild/`).
2. Otherwise the project is found from the start folder, as it was from the buffer's folder.
3. Otherwise (no CMake from there) it is found from the buffer's folder, as before.
4. A choice is saved under the start folder when that folder is a project's (a git checkout or
   a folder with a CMakeLists.txt at or above it; never the home folder) and holds the CMake root
   or is inside it; else under the CMake root, as before. Under the start folder the value is kept
   absolute when the two differ.
5. Entries saved under CMake roots by the release candidates keep working.

## Approaches
- **Chosen:** key the choice by the start folder and take the project from the build folder's
  cache. One choice per working session, and it finds a project below the start folder.
- Keep the key at the CMake root and only search from the start folder: a superbuild started
  above its CMakeLists.txt would still follow the buffer.
- A per-project file in the repository: refused earlier (T25), the folder is each developer's.

## Trade-off
A file of another project opened in the same session still gets the start folder's project,
until `:cd`.
