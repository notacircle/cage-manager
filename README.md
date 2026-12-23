<p align="center"><img src="preview.png" width="100" alt="Cage Manager"></p>

# Cage Manager for macOS

Run several [Claude Cage](https://github.com/Lee-xeo/Claude-Cage) profiles from a single installation. Give each profile its own settings, downloads and numbered shortcut. Open any profile from the menu bar, Finder or Dock.

**[Download Cage Manager 1.3.1 for Apple Silicon](https://github.com/notacircle/cage-manager/raw/refs/heads/main/dist/Cage-Manager-1.3.1-arm64.dmg)** · [SHA-256](https://github.com/notacircle/cage-manager/raw/refs/heads/main/dist/Cage-Manager-1.3.1-arm64.dmg.sha256) · [Releases](https://github.com/notacircle/cage-manager/releases)

## Install from the disk image

1. Use a Mac with Apple Silicon and macOS 14 or later. Install [Claude Cage](https://github.com/Lee-xeo/Claude-Cage/releases) at `/Applications/Cage.app`. Cage Manager relies on the `CLAUDE_CAGE_CONFIG` support in Cage 0.2.8. Cage has its own system requirements.
2. Download the DMG and its matching checksum file. To verify the download, open Terminal in the download folder and run `shasum -a 256 -c Cage-Manager-1.3.1-arm64.dmg.sha256`. Expect `OK`.
3. Open the DMG, drag **Cage Manager** to **Applications**, eject the image and launch the installed copy. No compiler is needed.
4. The build is ad hoc signed and has no Apple Developer ID or notarization. macOS may block the first launch. If you trust the source and verified the download, check **System Settings → Privacy & Security** for **Open Anyway** after attempting to open the app. Stop if the checksum fails or macOS reports malware.

Cage Manager is an independent utility. It does not include Cage, accounts, proxy settings or virtual disks.

## Create and open a profile

1. Click **Create** or press **⌘N**. Add an optional label such as “Work”. The label appears in the manager and menu.
2. Click **Create**. The first available number is used. Existing folders and shortcuts are skipped.
3. Click **Launch**. Complete the initial setup in Cage, configure your network and sign in. Cage creates the virtual environment and manages its disk.
4. Repeat for additional profiles. Configure each account, proxy and set of shared projects separately. Choose CPU and memory limits in Cage.
5. Click the folder icon to reveal a numbered shortcut in `~/Applications`. Drag it to the Dock for direct access. Shortcuts also work when the manager has quit.

**Show** brings a tracked instance to the front. **Restore Shortcuts** recreates missing launchers and upgrades older manager launchers after saving a backup. To stop a virtual machine, use Cage's own controls.

## Change paths and import profiles

Stop the virtual environment and quit its Cage app before changing paths. Make a separate backup first. Click the gear beside a profile to inspect its paths. **Reveal** opens Finder. **Save Name** changes the display label and leaves directories and shortcut numbers unchanged.

| Action | Result |
| --- | --- |
| **Import… → Choose Profile…** | Register an existing, trusted folder containing `environment.json` in place with a new number and shortcut. The picker shows hidden folders. |
| **Configuration Path → Choose…** | Switch the current number to a different existing profile, including its storage and downloads. No settings are merged. |
| **Storage Path → Move…** | Copy the active VM state to new storage and link the profile to it. Use a local APFS volume with ownership enabled. |
| **Storage Path → Reconnect…** | Reattach previously managed storage with a matching storage ID. Select the directory containing `state`. Available only for registered storage. |
| **Downloads Path → Choose…** | Link a dedicated existing folder without copying previous downloads. Its contents may be accessible to the guest. |
| **Downloads Path → Move…** | Copy downloads to a new folder and link it to the profile. |
| **Move Profile…** | Copy configuration, active VM state (including external state) and downloads. The new profile holds its own state and uses a sibling folder ending in `-downloads`. External project folders stay in place. |

For a move, enter a **new folder name** under an existing parent. Keep paths short for VM socket limits. Allow space for both copies. The manager checks copied files with SHA-256 before switching. Original data stays on disk. A replaced local state or downloads directory gets a backup suffix. For linked directories the original data remains at the old target. Verify the new profile before retiring backups. Never run both copies of the same VM.

If interrupted, keep both locations intact. An unfinished link update can leave an `N.transfer` file in the manager support directory that blocks launch. Check the links, storage ID, metadata and backups before clearing the marker or retrying with a fresh destination.

## Menu bar and login

The orange character wearing a hat and blue tie opens the menu. Use it to open the manager, create a profile, launch or show a profile, restore shortcuts, change login behavior or quit. Click outside the menu or press Escape to dismiss it.

Choose either preview next to **Icon** in the main window. The selected character has a border and checkmark. The menu also shows both options. The monochrome version adapts to the menu bar. Your choice is saved locally and does not change the full-color Dock icon.

The red close button and **⌘W** hide the window and Dock icon. Reopen the app from the menu bar or Finder. Press **⌘Q** to see a confirmation. **Return** hides the manager in the menu bar. **Escape** cancels. Press **⌘Q** again while the prompt is open or click **Quit** to exit. Choosing **Quit Cage Manager** from the menu exits directly. Running Cage instances stay open.

Enable **Open at Login** in the window or menu to start just the manager when you sign in. This is off by default. If macOS requests approval, use **System Settings → General → Login Items**. Uncheck the setting to disable it.

## Upgrade from an earlier version

1. Choose **Quit Cage Manager** from the menu. Replace the app in its existing location. Avoid keeping two active installations in Applications and ~/Applications.
2. Open the updated manager and click **Restore Shortcuts** to update the launch code embedded in older numbered apps. Keep your profile folders in place.
3. Check **Open at Login** and try one profile before starting the rest. Update Cage separately.

## Storage and launch behavior

Replace N with the profile number, for example `~/.cc-1/`.

| Path | Contents |
| --- | --- |
| `~/.cc-N/` | Profile data and, after setup, `config.json` |
| `~/.cc-N-downloads/` | Dedicated downloads folder |
| `~/Applications/Cage N.app` | Numbered launcher |
| `~/Library/Application Support/Cage Manager/` | Labels in `N.profile`, absolute paths or legacy folder names in `N.directory`, session records and locks |

The manager lists registered profiles. It does not automatically import an existing default Cage profile. A legacy folder mapping can point to a different hidden folder inside the user's home directory.

The SwiftUI window, AppKit menu and numbered launchers share one launch function. Each shortcut embeds a copy of the executable and a profile number in its property list. The launcher obtains a per-profile file lock before reading the session. It checks the process ID and kernel start time before looking up the app window. For older session records it checks the bundle identifier and launch date. It activates an existing instance or opens a new one with `NSWorkspace`, passing the absolute profile configuration path via `CLAUDE_CAGE_CONFIG`. It holds the lock until the launch callback records the session.

Duplicate protection applies to profiles launched through this manager and updated shortcuts. Processes started independently or with missing session records may not be recognized. **Show** indicates a tracked app process, not the state of its guest OS.

Profiles run under the same macOS user and share the installed Cage app. System permissions, some app preferences and explicitly shared project folders can be common to several profiles. Changes to a shared project are visible to all profiles using it. Available memory, CPU and disk space limit how many environments can run at once.

## Back up and remove

Save your work, stop the environments and quit both apps before backup. Include the manager's support folder, profile directories, downloads, the actual virtual disk locations configured in Cage and any external projects. Follow symbolic links to identify separately stored data. Keep backups private.

To remove the manager, disable **Open at Login**, quit and move the manager and its numbered launchers to the Trash. This leaves profile data in place. To hide one profile, move its shortcut and corresponding `N.profile` marker to a backup folder after stopping it. Restore the marker and use **Restore Shortcuts** to bring it back. Verify your backup before removing any virtual disk.

## Troubleshooting

- **Cage missing.** Check the exact path `/Applications/Cage.app`.
- **Missing launcher.** Check write access to `~/Applications` and use **Restore Shortcuts**. If an unrelated app uses the same name, resolve that conflict first.
- **Unexpected first-run setup.** Stop and verify the profile number, configuration path and storage location. Avoid resetting a disk during diagnosis.
- **Menu bar icon missing.** Check the available space in the menu bar and reopen the manager from Finder.
- **Build error.** Check `xcode-select -p`, `xcrun --find swiftc` and `xcrun --show-sdk-path`. Select the intended toolchain in Xcode → Settings → Locations.

## Build from source

Install Xcode with the Swift compiler and macOS SDK, then open it once to finish setup. The app uses SwiftUI, AppKit and Service Management. Shortcut creation uses the system tools `codesign` and `iconutil`.

```bash
git clone git@github.com:notacircle/cage-manager.git
cd cage-manager
bash build.sh --test
bash test-launch.sh
bash build.sh
open "build/Cage Manager.app"
```

Alternatively, download the source ZIP, extract it and start from the first build command in the extracted folder. Run tests in a logged-in macOS desktop session. The first test checks creation, numbering, legacy mapping shortcut restoration, import, relocation, storage identity and conflicting paths. The launch test opens temporary probe applications and submits 48 requests across two profiles, including a restart. Neither test launches a real Cage environment.

Run `bash dmg.sh` to build and verify a compressed image and write its checksum under `build/`. For a release, update the version in Info.plist, release notes and download links. Place the matching DMG and checksum in `dist/`. The GitHub Actions workflow verifies both files before publishing the release.

## Credits

The manager icon is adapted from Claude Cage. See [CAGE-LICENSE.txt](CAGE-LICENSE.txt) for the upstream license. Numbered launchers use the icon of the local Cage installation.
