import AppKit
import CryptoKit
import Darwin
import SwiftUI

typealias Report = (String) -> Void
private let storageFile = "environment-storage.json"
private let environmentFile = "environment.json"
private let markerFile = ".cage-storage-id"
private let pendingFile = "environment-storage-pending.json"

func child(_ parent: URL, _ name: String) -> URL { parent.appendingPathComponent(name) }
func physical(_ url: URL) -> URL { url.standardizedFileURL.resolvingSymlinksInPath() }
func present(_ u: URL) -> Bool {
  var s = stat()
  return lstat(u.path, &s) == 0
}
func link(_ u: URL) -> String? { try? fm.destinationOfSymbolicLink(atPath: u.path) }
func directory(_ u: URL) -> Bool {
  var flag: ObjCBool = false
  return fm.fileExists(atPath: u.path, isDirectory: &flag) && flag.boolValue
}
func readObject(_ u: URL) throws -> [String: Any] {
  guard link(u) == nil,
    let j = try JSONSerialization.jsonObject(with: Data(contentsOf: u)) as? [String: Any]
  else { throw Failure("Invalid " + u.lastPathComponent) }
  return j
}
func separate(_ a: URL, _ b: URL) -> Bool {
  let x = physical(a).path.lowercased() + "/"
  let y = physical(b).path.lowercased() + "/"
  return !x.hasPrefix(y) && !y.hasPrefix(x)
}
func same(_ a: URL, _ b: URL) -> Bool {
  physical(a).path.caseInsensitiveCompare(physical(b).path) == .orderedSame
}
func requireVolume(_ dir: URL) throws {
  var v = statfs()
  guard statfs(dir.path, &v) == 0 else {
    throw Failure("The volume is unavailable. Reconnect it and try again.")
  }
  let type = withUnsafePointer(to: &v.f_fstypename) { ptr in
    String(cString: UnsafeRawPointer(ptr).assumingMemoryBound(to: CChar.self))
  }
  guard type == "apfs", v.f_flags & UInt32(MNT_LOCAL) != 0,
    v.f_flags & UInt32(MNT_IGNORE_OWNERSHIP) == 0
  else {
    throw Failure("Use a local APFS volume with ownership enabled.")
  }
}
func verifyCopy(_ a: URL, _ b: URL, _ report: Report) throws {
  var sa = stat()
  var sb = stat()
  guard lstat(a.path, &sa) == 0, lstat(b.path, &sb) == 0, sa.st_mode == sb.st_mode else {
    throw Failure("File or permissions mismatch: " + a.lastPathComponent)
  }
  if let target = link(a) {
    guard link(b) == target else { throw Failure("Link mismatch: " + a.lastPathComponent) }
  } else if directory(a) {
    let names = try fm.contentsOfDirectory(atPath: a.path).sorted()
    guard names == (try fm.contentsOfDirectory(atPath: b.path).sorted()) else {
      throw Failure("Folder contents changed during the copy.")
    }
    for n in names { try verifyCopy(child(a, n), child(b, n), report) }
  } else {
    guard sa.st_mode & S_IFMT == S_IFREG, sa.st_size == sb.st_size else {
      throw Failure("Unsupported or changed file: " + a.lastPathComponent)
    }
    let f = try FileHandle(forReadingFrom: a)
    let g = try FileHandle(forReadingFrom: b)
    defer {
      try? f.close()
      try? g.close()
    }
    var h = SHA256()
    var k = SHA256()
    var count: Int64 = 0
    while let data = try f.read(upToCount: 4_194_304), !data.isEmpty {
      guard let other = try g.read(upToCount: data.count), other.count == data.count else {
        throw Failure("Incomplete copy.")
      }
      h.update(data: data)
      k.update(data: other)
      count += Int64(data.count)
      if sa.st_size > 134_217_728 && count % 134_217_728 == 0 {
        report("Verifying " + a.lastPathComponent + " · " + String(count * 100 / sa.st_size) + "%")
      }
    }
    guard count == sa.st_size, h.finalize() == k.finalize() else {
      throw Failure("SHA-256 mismatch: " + a.lastPathComponent)
    }
  }
}
func copyChecked(_ a: URL, _ b: URL, _ report: Report) throws {
  guard !present(b), separate(a, b) else { throw Failure("Select a new, separate destination.") }
  report("Copying " + a.lastPathComponent + "…")
  try fm.copyItem(at: a, to: b)
  report("Checking files and permissions…")
  try verifyCopy(a, b, report)
}
func checkSocketPaths(_ root: URL, _ state: URL) throws {
  let lima = child(state, "lima")
  let entries = directory(lima) ? try fm.contentsOfDirectory(atPath: lima.path) : []
  for n in entries + ["base-building"] where !n.hasPrefix("_") {
    guard (root.path + "/state/lima/" + n + "/ssh.sock.1234567890123456").utf8.count < 104 else {
      throw Failure(
        "The configuration path is too long for Lima. Choose a shorter name or move only storage.")
    }
  }
}
func stopped(_ state: URL) throws {
  let lima = child(state, "lima")
  if !present(lima) { return }
  for name in try fm.contentsOfDirectory(atPath: lima.path) {
    let d = child(lima, name)
    if !directory(d) { continue }
    for f in try fm.contentsOfDirectory(atPath: d.path) where f.hasSuffix(".pid") {
      guard
        let pid = Int32(
          try String(contentsOf: child(d, f), encoding: .utf8).trimmingCharacters(
            in: .whitespacesAndNewlines)), pid > 0, kill(pid, 0) != 0, errno == ESRCH
      else { throw Failure("Stop the virtual machine in Cage before changing paths.") }
    }
  }
}
final class PathLocks {
  var fds = [Int32]()
  func take(_ u: URL) throws {
    let fd = open(u.path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
    guard fd >= 0, flock(fd, LOCK_EX | LOCK_NB) == 0 else {
      if fd >= 0 { close(fd) }
      throw Failure("Profile busy or inaccessible. Stop the environment and quit Cage first.")
    }
    fds.append(fd)
  }
  deinit { for fd in fds { close(fd) } }
}
struct Layout {
  let root: URL
  var anchor: URL { child(root, "state") }
  var defaultDownloads: URL { URL(fileURLWithPath: root.path + "-downloads") }
  var environment: URL { child(root, environmentFile) }
  var registration: URL { child(root, storageFile) }
  var downloads: URL {
    if present(defaultDownloads) { return physical(defaultDownloads) }
    if let path = (try? readObject(environment))?["directory"] as? String, path.hasPrefix("/") {
      return URL(fileURLWithPath: path)
    }
    return defaultDownloads
  }
  var storage: URL {
    if let path = (try? readObject(registration))?["directory"] as? String, path.hasPrefix("/") {
      return URL(fileURLWithPath: path)
    }
    return physical(anchor)
  }
  var state: URL { present(registration) ? child(storage, "state") : physical(anchor) }
  func validateStorage(_ dest: URL) throws {
    let record = try readObject(registration)
    guard let id = record["id"] as? String, id.count == 32,
      try String(contentsOf: child(dest, markerFile), encoding: .utf8) == id,
      directory(child(dest, "state")), link(child(dest, "state")) == nil
    else {
      throw Failure(
        "Storage does not belong to this profile. Choose the folder containing its matching .cage-storage-id."
      )
    }
  }
  func check(_ locks: PathLocks, allowDisconnected: Bool = false) throws {
    guard directory(root), !present(child(root, pendingFile)) else {
      throw Failure(
        "Profile missing or Cage migration pending. Reconnect the original disk or finish recovery in Cage."
      )
    }
    let env = try readObject(environment)
    guard let path = env["directory"] as? String, path.hasPrefix("/") else {
      throw Failure("Choose a profile with a valid environment.json.")
    }
    for file in ["control.lock", "desktop-entry/control.lock", "environment-storage.lock"] {
      let lock = child(root, file)
      if present(lock) { try locks.take(lock) }
    }
    if present(registration) && !allowDisconnected {
      try validateStorage(storage)
      guard same(anchor, state) else {
        throw Failure("The storage link does not match the registered location.")
      }
    }
    if directory(state) {
      try stopped(state)
    } else if !allowDisconnected && (present(anchor) || present(registration)) {
      throw Failure("Storage is offline. Reconnect it first.")
    }
  }
  func setDownloads(_ new: URL) throws {
    var env = try readObject(environment)
    guard let initial = env["directory"] as? String else {
      throw Failure("Invalid environment directory.")
    }
    if env["identity_directory"] == nil { env["identity_directory"] = initial }
    env["directory"] = new.path
    try save(env, environment)
  }
}
enum PathTask: String {
  case attach = "Import Existing Profile"
  case switchRoot = "Use Existing Profile"
  case move = "Move Profile"
  case disk = "Move Storage"
  case reconnect = "Reconnect Storage"
  case downloads = "Use Downloads Folder"
  case transfer = "Move Downloads"
  var existing: Bool {
    self == .attach || self == .switchRoot || self == .reconnect || self == .downloads
  }
  var message: String {
    switch self {
    case .attach:
      return "Register this trusted Cage configuration in place. No data will be copied."
    case .switchRoot:
      return
        "Point this launcher at another existing profile. The previous profile will remain on disk."
    case .move:
      return
        "Copy and verify configuration, VM storage and downloads, then switch this launcher. Keep the originals as backups. External projects stay in place."
    case .disk:
      return
        "Copy and verify the VM storage, then switch the state link. Keep the previous storage as a backup."
    case .reconnect:
      return
        "Use an existing storage copy with the same Cage storage ID. This can switch to an older snapshot."
    case .downloads:
      return
        "Use this dedicated folder for transfers. Its contents will be available to Cage. Existing downloads will stay in their previous folder or a sibling backup."
    case .transfer:
      return
        "Copy and verify downloads before changing the transfer folder. Keep the originals as a backup."
    }
  }
}
extension Profile {
  var mapping: URL { child(store, "\(id).directory") }
  var label: String { (try? String(contentsOf: marker, encoding: .utf8)) ?? "" }
  func assign(_ target: URL) throws {
    try target.path.write(to: mapping, atomically: true, encoding: .utf8)
  }
  func change(_ task: PathTask, _ target: URL, _ report: Report) throws -> String {
    try folder(store)
    let locks = PathLocks()
    defer { withExtendedLifetime(locks) {} }
    try locks.take(child(store, "paths.lock"))
    try locks.take(child(store, "\(id).lock"))
    guard !present(child(store, "\(id).transfer")) else {
      throw Failure("Check the interrupted transfer record in Cage Manager’s support folder first.")
    }
    guard livePID == nil else { throw Failure("Quit this Cage before changing paths.") }
    let old = Layout(root: root)
    if task == .downloads || task == .transfer || task == .disk || task == .move {
      if link(old.defaultDownloads) != nil && !directory(old.defaultDownloads) {
        throw Failure("Reconnect the downloads drive first.")
      }
    }
    if task != .attach && !present(marker) { throw Failure("This profile is not registered.") }
    let dest = child(physical(target.deletingLastPathComponent()), target.lastPathComponent)
    guard
      ![".ssh", ".aws", ".gnupg", ".config", "Library", "Applications"].contains(
        dest.lastPathComponent)
    else { throw Failure("Choose a dedicated folder.") }
    guard !dest.path.contains("\n"),
      dest.path == dest.path.trimmingCharacters(in: .whitespacesAndNewlines),
      separate(dest, store), separate(dest, apps), separate(dest, cage), !same(dest, home),
      dest.path != "/"
    else {
      throw Failure("Choose a dedicated folder outside the manager and application directories.")
    }
    if task.existing {
      let volumeRoot = try dest.resourceValues(forKeys: [.isVolumeKey]).isVolume ?? false
      guard !volumeRoot else { throw Failure("Choose a dedicated folder inside the volume.") }
      guard directory(dest), link(dest) == nil else {
        throw Failure("Choose an existing folder, not a symbolic link.")
      }
    } else if present(dest) {
      throw Failure("Choose a new folder name. Existing items will not be overwritten.")
    }
    try requireVolume(task.existing ? dest : dest.deletingLastPathComponent())
    let others = profiles().filter { $0.id != id }

    var excluded = [URL]()
    for p in others {
      let layout = Layout(root: p.root)
      excluded += [p.root, layout.storage, layout.downloads]
      if let paths = (try? readObject(child(p.root, "projects.json")))?["paths"] as? [String] {
        excluded += paths.filter { $0.hasPrefix("/") }.map { URL(fileURLWithPath: $0) }
      }
    }
    func safe(_ path: URL) throws {
      guard excluded.allSatisfy({ separate(path, $0) }) else {
        throw Failure(
          "The destination overlaps a registered profile, disk or project. Select a separate folder."
        )
      }
    }
    if task != .attach {
      if task != .switchRoot || directory(root) {
        try old.check(locks, allowDisconnected: task == .reconnect || task == .switchRoot)
      }
      if task == .switchRoot || task == .move { try makeShortcut() }
      excluded += [old.root, old.downloads]
      if task != .reconnect { excluded.append(old.storage) }
      if let paths = (try? readObject(child(root, "projects.json")))?["paths"] as? [String] {
        excluded += paths.filter { $0.hasPrefix("/") }.map { URL(fileURLWithPath: $0) }
      }
    }
    try safe(dest)
    if task == .reconnect && !same(dest, old.storage) && !separate(dest, old.storage) {
      throw Failure("Choose a separate storage folder.")
    }
    if task == .attach || task == .switchRoot {
      let incoming = Layout(root: dest)
      guard present(child(dest, "config.json")) || present(incoming.environment) else {
        throw Failure("Select the folder containing environment.json.")
      }
      try incoming.check(locks)
      try checkSocketPaths(dest, incoming.state)
      try safe(incoming.storage)
      try safe(incoming.downloads)
      guard separate(dest, incoming.downloads) else {
        throw Failure("Downloads must be outside the profile.")
      }
      if task == .attach {
        guard !present(marker), !present(mapping), !present(shortcut) else {
          throw Failure("Profile number already in use. Try again.")
        }
        try makeShortcut()
        do {
          try assign(dest)
          try "".write(to: marker, atomically: true, encoding: .utf8)
        } catch {
          try? fm.removeItem(at: shortcut)
          try? fm.removeItem(at: mapping)
          throw error
        }
      } else {
        try assign(dest)
      }
      return name + " now uses " + dest.path
    }
    let token = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    if task == .move {
      let next = Layout(root: dest)
      if present(old.registration) && link(old.anchor) == nil {
        throw Failure("Expected a managed state link. Check storage in Cage.")
      }
      try safe(next.defaultDownloads)
      guard !present(next.defaultDownloads), directory(old.downloads),
        separate(old.downloads, old.root)
      else {
        throw Failure("Check the source downloads folder and the new sibling -downloads path.")
      }
      try checkSocketPaths(dest, old.state)
      try copyChecked(old.root, dest, report)
      if link(old.anchor) != nil {
        guard link(next.anchor) != nil else {
          throw Failure("Cannot verify the copied storage link.")
        }
        try fm.removeItem(at: next.anchor)
        try copyChecked(old.state, next.anchor, report)
        if present(next.registration) { try fm.removeItem(at: next.registration) }
        let copiedID = child(next.anchor, markerFile)
        if present(copiedID) { try fm.removeItem(at: copiedID) }
      }
      try copyChecked(old.downloads, next.defaultDownloads, report)
      try next.setDownloads(next.defaultDownloads)
      try assign(dest)
      return "Profile moved. Original configuration kept at " + old.root.path
    }
    let isDisk = task == .disk || task == .reconnect
    if !isDisk && !separate(old.downloads, old.root) {
      throw Failure("Downloads must be separate from the profile.")
    }
    if task == .downloads {
      if !(try fm.contentsOfDirectory(atPath: dest.path)).isEmpty {
        let forbidden = [
          ".ssh", "config.json", "environment.json", "lima", ".cage-storage-id", ".git",
        ]
        if forbidden.contains(where: { present(child(dest, $0)) }) {
          throw Failure("Select a dedicated transfer folder, not a profile or project.")
        }

      }
    }
    let anchor = isDisk ? old.anchor : old.defaultDownloads
    let record = isDisk ? old.registration : old.environment
    let backup =
      isDisk
      ? child(root, "state-backup-" + token)
      : URL(fileURLWithPath: anchor.path + ".backup-" + String(token.prefix(8)))
    var metadata = [String: Any]()
    if task == .reconnect && present(anchor) && link(anchor) == nil {
      throw Failure("An existing local state folder cannot be replaced by reconnecting.")
    }
    if isDisk {
      if present(old.registration) { metadata = try readObject(old.registration) }
      if task == .reconnect {
        try old.validateStorage(dest)
        try stopped(child(dest, "state"))
        guard !same(old.anchor, child(dest, "state")) else {
          throw Failure("This storage is already connected.")
        }
      } else {
        try fm.createDirectory(
          at: dest, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        if directory(old.state) {
          try copyChecked(old.state, child(dest, "state"), report)
        } else {
          try folder(child(dest, "state"))
        }
        for d in [dest, child(dest, "state")] {
          let marker = child(d, markerFile)
          guard link(marker) == nil else { throw Failure("Unexpected storage marker link.") }
          try token.write(to: marker, atomically: true, encoding: .utf8)
        }
        metadata["id"] = token
      }
      var backups = metadata["backups"] as? [String] ?? []
      if present(anchor) { backups.append(link(anchor) == nil ? backup.path : old.storage.path) }
      metadata["backups"] = backups.filter { $0 != dest.path }
      metadata["directory"] = dest.path
    } else if task == .transfer {
      try copyChecked(old.downloads, dest, report)
    }
    if !isDisk && present(anchor) && link(anchor) == nil {
      guard let configured = try readObject(old.environment)["directory"] as? String,
        same(URL(fileURLWithPath: configured), anchor)
      else {
        throw Failure("Downloads path mismatch. Check the original folder before changing it.")
      }
    }
    let had = present(anchor)
    // Keep an explicit recovery record across the two filesystem changes.
    let journal = child(store, "\(id).transfer")
    guard !present(journal) else {
      throw Failure(
        "A previous change was interrupted. Check the recovery record in Cage Manager’s support folder."
      )
    }
    try save(
      [
        "anchor": anchor.path, "backup": backup.path, "target": dest.path,
        "operation": task.rawValue,
      ], journal)
    let originalRecord = present(record) ? (try? Data(contentsOf: record)) : nil
    if present(record) && originalRecord == nil {
      try? fm.removeItem(at: journal)
      throw Failure("Cannot read the original settings.")
    }
    do {
      if had { try fm.moveItem(at: anchor, to: backup) }
      try fm.createSymbolicLink(
        at: anchor, withDestinationURL: isDisk ? child(dest, "state") : dest)
      if isDisk { try save(metadata, record) } else { try old.setDownloads(dest) }
    } catch {
      if present(backup) || !had {
        if link(anchor) != nil { try fm.removeItem(at: anchor) }
        if had && !present(anchor) { try fm.moveItem(at: backup, to: anchor) }
        if let originalRecord = originalRecord {
          try originalRecord.write(to: record, options: .atomic)
          try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: record.path)
        } else if present(record) {
          try fm.removeItem(at: record)
        }
      }
      try? fm.removeItem(at: journal)
      throw error
    }
    try fm.removeItem(at: journal)
    return "Updated " + anchor.lastPathComponent + ". "
      + (had ? "Previous location retained at " + backup.path : "")
  }
}
#if SELF_TEST
  func pathTests() throws {
    let first = Profile(id: 1)
    let second = Profile(id: 2)
    let original = first.root
    let download = first.downloads
    let state = child(original, "state")
    let sample = "lima/example/disk"
    try folder(child(state, "lima/example"))
    try Data(repeating: 0x42, count: 6_250_000).write(to: child(state, sample))
    try Data("data".utf8).write(to: child(download, "sample"))
    try save(["dummy": true], first.config)
    let imported = Profile(id: 4)
    func reject(_ action: () throws -> String) throws {
      do { _ = try action() } catch { return }
      throw Failure("Expected this operation to be refused.")
    }
    let quiet: Report = { _ in }
    try reject { try imported.change(.attach, first.root, quiet) }
    try reject { try first.change(.move, second.root, quiet) }
    try reject { try first.change(.disk, child(state, "nested"), quiet) }
    try save(["pid": getpid(), "birth": String(Profile.birth(getpid())!)], first.session)
    try reject { try first.change(.disk, child(home, "busy"), quiet) }
    try fm.removeItem(at: first.session)
    let testLock = child(original, "control.lock")
    do {
      let locks = PathLocks()
      try locks.take(testLock)
      try withExtendedLifetime(locks) {
        try reject { try first.change(.transfer, child(home, "busy"), quiet) }
      }
    }
    let storage = child(home, "storage")
    _ = try first.change(.disk, storage, quiet)
    precondition(same(state, child(storage, "state")))
    try verifyCopy(child(state, sample), child(storage, "state/" + sample), quiet)
    let clone = child(home, "storage2")
    try fm.copyItem(at: storage, to: clone)
    try reject { try first.change(.reconnect, download, quiet) }
    _ = try first.change(.reconnect, clone, quiet)
    precondition(same(state, child(clone, "state")))
    let transfers = child(home, "transfers")
    _ = try first.change(.transfer, transfers, quiet)
    precondition(same(download, transfers))
    let newDownloads = child(home, "new-downloads")
    try folder(newDownloads)
    _ = try first.change(.downloads, newDownloads, quiet)
    precondition(same(download, newDownloads))
    let copy = child(home, "moved")
    _ = try first.change(.move, copy, quiet)
    precondition(same(first.root, copy))
    let env = try readObject(child(copy, environmentFile))
    precondition(env["identity_directory"] as? String == download.path)
    precondition(
      directory(original) && directory(newDownloads) && link(child(copy, "state")) == nil)
    try verifyCopy(child(copy, "state/" + sample), child(state, sample), quiet)
    _ = try imported.change(.attach, original, quiet)
    precondition(same(imported.root, original))
    try reject { try first.change(.switchRoot, original, quiet) }
    let alternate = child(home, "alternate")
    try folder(alternate)
    try save(["directory": alternate.path + "-downloads"], child(alternate, environmentFile))
    _ = try first.change(.switchRoot, alternate, quiet)
    precondition(same(first.root, alternate))
    print(
      "OK: import, rebind, storage, downloads, SHA-256, identity, live process, locks, collisions")
  }

#endif
struct PathEditor: View {
  @ObservedObject var settings: Settings
  let p: Profile
  let adding: Bool
  @Environment(\.dismiss) var dismiss
  @State private var name = ""
  @State private var message = ""
  @State private var problem = false
  @State private var revision = 0
  var layout: Layout { Layout(root: p.root) }
  func select(_ task: PathTask) {
    let panel: NSSavePanel
    if task.existing {
      let pick = NSOpenPanel()
      pick.canChooseDirectories = true
      pick.canChooseFiles = false
      pick.allowsMultipleSelection = false
      pick.showsHiddenFiles = true
      panel = pick
    } else {
      panel = NSSavePanel()
      panel.nameFieldStringValue =
        "Cage-\(p.id)" + (task == .disk ? "-Storage" : task == .transfer ? "-Downloads" : "")
    }
    panel.title = task.rawValue
    panel.message =
      task.existing
      ? "Select an existing, trusted folder." : "Enter a new folder name on a local APFS drive."
    panel.prompt = "Continue"
    guard panel.runModal() == .OK, let dest = panel.url else { return }
    if !task.existing && present(dest) {
      message = "Choose an unused folder name."
      problem = true
      return
    }
    let a = NSAlert()
    a.messageText = task.rawValue + "?"
    a.informativeText = task.message + "\n\n" + dest.path
    a.addButton(withTitle: task.rawValue)
    a.addButton(withTitle: "Cancel")
    guard a.runModal() == .alertFirstButtonReturn else { return }
    settings.transferring = true
    problem = false
    message = "Checking profile…"
    let profile = p
    DispatchQueue.global(qos: .userInitiated).async {
      let result = Result {
        try profile.change(task, dest) { s in DispatchQueue.main.async { message = s } }
      }
      DispatchQueue.main.async {
        settings.transferring = false
        switch result {
        case .success(let s):
          message = s
          revision += 1
          if adding { dismiss() }
        case .failure(let e):
          problem = true
          message = e.localizedDescription
        }
      }
    }
  }
  func row(_ title: String, _ path: URL, _ task: PathTask, _ second: PathTask? = nil) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack {
        Text(title).font(.headline)
        Spacer()
        Button("Reveal") { NSWorkspace.shared.activateFileViewerSelecting([path]) }.disabled(
          !present(path))
        Button(task == .reconnect ? "Reconnect…" : "Choose…") { select(task) }.disabled(
          task == .reconnect && !present(layout.registration))
        if let second = second { Button("Move…") { select(second) } }
      }
      Text(path.path).font(.callout.monospaced()).foregroundStyle(.secondary).textSelection(
        .enabled
      ).lineLimit(2).truncationMode(.middle)
    }.padding(.vertical, 4)
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text(adding ? "Import Existing Profile" : p.name + " Settings").font(.title2.bold())
      if adding {
        Text(
          "Choose the folder containing environment.json. Hidden folders are visible. Import registers the profile in place and creates a numbered shortcut."
        ).fixedSize(horizontal: false, vertical: true)
      } else {
        HStack {
          Text("Profile Name")
          TextField("Optional label", text: $name)
          Button("Save Name") {
            do {
              try String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(48)).write(
                to: p.marker, atomically: true, encoding: .utf8)
              problem = false
              message = "Name saved."
            } catch {
              problem = true
              message = error.localizedDescription
            }
          }
        }
        Divider()
        VStack(spacing: 10) {
          row("Configuration Path", layout.root, .switchRoot)
          Divider()
          row("Storage Path", layout.storage, .reconnect, .disk)
          Divider()
          row("Downloads Path", layout.downloads, .downloads, .transfer)
        }.id(revision)
        Text(
          "Stop the environment and quit Cage before changing paths. Use Choose to link an existing folder. Move verifies a copy and keeps the original."
        ).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      }
      if !message.isEmpty {
        HStack {
          if settings.transferring { ProgressView().controlSize(.small) }
          Text(message).foregroundStyle(problem ? Color.red : Color.secondary).textSelection(
            .enabled
          ).fixedSize(horizontal: false, vertical: true)
        }
      }
      Divider()
      HStack {
        if !adding { Button("Move Profile…") { select(.move) } }
        Spacer()
        Button(adding ? "Cancel" : "Done") { dismiss() }.keyboardShortcut(.cancelAction)
        if adding { Button("Choose Profile…") { select(.attach) }.keyboardShortcut(.defaultAction) }
      }
    }.padding(24).frame(width: 580).onAppear { name = p.label }.disabled(settings.transferring)
      .interactiveDismissDisabled(settings.transferring)
  }
}
