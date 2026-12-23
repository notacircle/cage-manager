import AppKit
import Combine
import Darwin
import ServiceManagement
import SwiftUI

let fm = FileManager.default
#if SELF_TEST
  let home = URL(fileURLWithPath: "/private/tmp/cm-" + UUID().uuidString.prefix(12))
#else
  let home = fm.homeDirectoryForCurrentUser
#endif
let apps = home.appendingPathComponent("Applications")
let store = home.appendingPathComponent("Library/Application Support/Cage Manager")
let cage = URL(fileURLWithPath: "/Applications/Cage.app")
let defaultsID = "io.github.lee-xeo.claude-cage"
let launcher = Bundle.main.object(forInfoDictionaryKey: "ProfileNumber") as? Int
struct Failure: LocalizedError {
  let message: String
  init(_ text: String) { message = text }
  var errorDescription: String? { message }
}
func folder(_ u: URL) throws {
  try fm.createDirectory(
    at: u, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
}
func exists(_ u: URL) -> Bool { fm.fileExists(atPath: u.path) }
func save(_ obj: [String: Any], _ u: URL) throws {
  try JSONSerialization.data(withJSONObject: obj).write(to: u, options: .atomic)
  try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: u.path)
}
func writeIcon(_ id: Int, _ destination: URL) throws {
  let dir = destination.deletingLastPathComponent().appendingPathComponent("Number.iconset")
  try folder(dir)
  let original = NSWorkspace.shared.icon(forFile: cage.path)
  let color = NSColor(
    calibratedHue: (CGFloat(id - 1) * 0.382 + 0.60).truncatingRemainder(dividingBy: 1),
    saturation: 0.78, brightness: 0.78, alpha: 1)
  for n in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
      let px = n * scale
      let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
      )!
      NSGraphicsContext.saveGraphicsState()
      NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
      let width = CGFloat(px)
      original.draw(in: NSRect(x: 0, y: 0, width: width, height: width))
      let size = width * 0.42
      let rect = NSRect(x: width * 0.54, y: width * 0.04, width: size, height: size)
      NSColor.white.setFill()
      NSBezierPath(ovalIn: rect).fill()
      color.setFill()
      NSBezierPath(ovalIn: rect.insetBy(dx: width * 0.018, dy: width * 0.018)).fill()
      let number = String(id) as NSString
      let attrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(
          ofSize: size * min(0.65, 1.14 / CGFloat(number.length)), weight: .heavy),
        .foregroundColor: NSColor.white,
      ]
      let textSize = number.size(withAttributes: attrs)
      number.draw(
        at: NSPoint(x: rect.midX - textSize.width / 2, y: rect.midY - textSize.height / 2),
        withAttributes: attrs)
      NSGraphicsContext.restoreGraphicsState()
      let suffix = scale == 1 ? "" : "@2x"
      try bitmap.representation(using: .png, properties: [:])!.write(
        to: dir.appendingPathComponent("icon_\(n)x\(n)\(suffix).png"))
    }
  }
  let task = Process()
  task.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
  task.arguments = ["-c", "icns", dir.path, "-o", destination.path]
  try task.run()
  task.waitUntilExit()
  try fm.removeItem(at: dir)
  if task.terminationStatus != 0 { throw Failure("Could not create the icon.") }
}
struct Profile: Identifiable {
  let id: Int
  var name: String { "Cage \(id)" }
  var root: URL {
    // Optional home-relative folder for profiles created by older launchers.
    let path = store.appendingPathComponent("\(id).directory")
    if let name = try? String(contentsOf: path, encoding: .utf8).trimmingCharacters(
      in: .whitespacesAndNewlines),
      !name.isEmpty
    {
      if name.hasPrefix("/") { return URL(fileURLWithPath: name) }
      if name.hasPrefix("."), name.count > 2, !name.contains("/"), !name.contains("..") {
        return home.appendingPathComponent(name)
      }
      return child(store, "invalid-configuration")

    }
    return home.appendingPathComponent(".cc-\(id)")
  }
  var downloads: URL { home.appendingPathComponent(root.lastPathComponent + "-downloads") }
  var config: URL { root.appendingPathComponent("config.json") }
  var shortcut: URL { apps.appendingPathComponent(name + ".app") }
  var marker: URL { store.appendingPathComponent("\(id).profile") }
  var session: URL { store.appendingPathComponent("\(id).session") }
  var title: String {
    let custom = (try? String(contentsOf: marker, encoding: .utf8)) ?? ""
    return custom.isEmpty ? name : name + " · " + custom
  }
  static func birth(_ pid: Int32) -> UInt64? {
    guard pid > 0 else { return nil }
    var info = proc_bsdinfo()
    let bytes = Int32(MemoryLayout<proc_bsdinfo>.size)
    guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, bytes) == bytes else { return nil }
    return info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec
  }
  var livePID: Int32? {
    guard let data = try? Data(contentsOf: session),
      let rec = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      let pid = rec["pid"] as? Int32, pid > 0
    else { return nil }
    if let start = rec["birth"] as? String, let actual = Self.birth(pid) {
      return String(actual) == start ? pid : nil
    }
    // Older launchers recorded only the Launch Services date.
    if let app = NSRunningApplication(processIdentifier: pid),
      let date = rec["date"] as? Double, let launch = app.launchDate,
      let bundle = app.bundleIdentifier
    {
      return bundle == defaultsID && abs(launch.timeIntervalSince1970 - date) < 0.001 ? pid : nil
    }
    return kill(pid, 0) == 0 ? pid : nil
  }
  var running: NSRunningApplication? {
    guard let pid = livePID, let app = NSRunningApplication(processIdentifier: pid),
      app.bundleIdentifier == defaultsID
    else { return nil }
    return app
  }
  func makeShortcut() throws {
    // Replace only our own older generated launchers, preserving a rollback copy.
    var old: URL?
    if exists(shortcut), let bundle = Bundle(url: shortcut),
      bundle.bundleIdentifier == "local.cagemanager.profile.\(id)",
      bundle.object(forInfoDictionaryKey: "ProfileNumber") as? Int == id,
      let version = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
      (Int(version) ?? Int.max) < 6
    {
      old = child(store, "Launcher-\(id)-" + UUID().uuidString + ".backup")
    }
    if exists(shortcut) && old == nil {
      guard Bundle(url: shortcut)?.bundleIdentifier == "local.cagemanager.profile.\(id)" else {
        throw Failure("The name \(name).app is already in use.")
      }
      return
    }
    try folder(apps)
    let tmp = apps.appendingPathComponent(".\(UUID().uuidString).app")
    defer { try? fm.removeItem(at: tmp) }
    let contents = tmp.appendingPathComponent("Contents")
    try folder(contents.appendingPathComponent("MacOS"))
    try folder(contents.appendingPathComponent("Resources"))
    try fm.copyItem(
      at: Bundle.main.executableURL!, to: contents.appendingPathComponent("MacOS/CageManager"))
    try writeIcon(id, contents.appendingPathComponent("Resources/Cage.icns"))
    let plist: [String: Any] = [
      "CFBundleExecutable": "CageManager", "CFBundleIdentifier": "local.cagemanager.profile.\(id)",
      "CFBundleName": name, "CFBundleDisplayName": name, "CFBundleIconFile": "Cage.icns",
      "CFBundlePackageType": "APPL", "CFBundleVersion": "6", "LSUIElement": true,
      "ProfileNumber": id,
    ]
    try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(
      to: contents.appendingPathComponent("Info.plist"))
    let signer = Process()
    signer.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
    signer.arguments = ["--force", "--sign", "-", tmp.path]
    try signer.run()
    signer.waitUntilExit()
    guard signer.terminationStatus == 0 else { throw Failure("Could not sign the shortcut.") }
    if let old = old { try fm.moveItem(at: shortcut, to: old) }
    do { try fm.moveItem(at: tmp, to: shortcut) } catch {
      if let old = old, !present(shortcut) { try fm.moveItem(at: old, to: shortcut) }
      throw error
    }
  }
  func create(_ label: String) throws {
    #if !SELF_TEST
      guard exists(cage) else { throw Failure("Install Cage in /Applications/Cage.app first.") }
    #endif
    try folder(store)
    guard id > 0, !exists(root), !exists(downloads), !exists(shortcut), !exists(marker) else {
      throw Failure("A folder or shortcut already exists.")
    }
    try fm.createDirectory(
      at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    try fm.createDirectory(
      at: downloads, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    try save(["directory": downloads.path], root.appendingPathComponent("environment.json"))
    try label.write(to: marker, atomically: true, encoding: .utf8)
    try makeShortcut()
  }
  func launch(_ complete: @escaping (String?) -> Void) {
    let lockFD = open(
      store.appendingPathComponent("\(id).lock").path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW,
      0o600)
    guard lockFD >= 0 else {
      complete("Cannot open the profile lock.")
      return
    }
    guard flock(lockFD, LOCK_EX | LOCK_NB) == 0 else {
      let busy = errno == EWOULDBLOCK
      close(lockFD)
      complete(busy ? nil : "Cannot lock this profile.")
      return
    }
    // Read the session only after acquiring the cross-process lock. A previous
    // launcher may have finished writing it while this request was waiting.
    if livePID != nil {
      close(lockFD)
      _ = running?.activate(options: [.activateAllWindows])
      complete(nil)
      return
    }
    guard exists(cage), exists(root), exists(root.appendingPathComponent("environment.json")),
      exists(marker)
    else {
      close(lockFD)
      complete("Check /Applications/Cage.app and the profile folder.")
      return
    }
    if present(child(store, "\(id).transfer")) {
      close(lockFD)
      complete("An interrupted path change needs recovery. Check Cage Manager’s support folder.")
      return
    }
    let layout = Layout(root: root)
    do {
      guard !present(child(root, "environment-storage-pending.json")),
        link(layout.defaultDownloads) == nil || directory(layout.defaultDownloads),
        link(layout.anchor) == nil || directory(layout.anchor)
      else { throw Failure("Reconnect the profile drive or finish Cage storage recovery.") }
      if present(layout.registration) {
        try layout.validateStorage(layout.storage)
        guard same(layout.anchor, layout.state) else {
          throw Failure("Storage link mismatch. Check Profile Settings.")
        }
      }
    } catch {
      close(lockFD)
      complete(error.localizedDescription)
      return
    }
    let opts = NSWorkspace.OpenConfiguration()
    opts.createsNewApplicationInstance = true
    opts.activates = true
    opts.environment = ["CLAUDE_CAGE_CONFIG": config.path]
    NSWorkspace.shared.openApplication(at: cage, configuration: opts) { app, error in
      DispatchQueue.main.async {
        defer { close(lockFD) }
        guard let app = app, app.processIdentifier > 0 else {
          complete(
            error?.localizedDescription
              ?? "The app did not report a running session. Check Cage before retrying.")
          return
        }
        do {
          let pid = app.processIdentifier
          var record: [String: Any] = ["pid": pid]
          if let start = Self.birth(pid) { record["birth"] = String(start) }
          if let date = app.launchDate { record["date"] = date.timeIntervalSince1970 }
          try save(record, session)
          complete(nil)
        } catch {
          complete(
            "Cage opened, but its session could not be saved. Close it before launching again.")
        }
      }
    }
  }
}
func profiles() -> [Profile] {
  let extra = ((try? fm.contentsOfDirectory(at: store, includingPropertiesForKeys: nil)) ?? [])
    .compactMap {
      $0.pathExtension == "profile" ? Int($0.deletingPathExtension().lastPathComponent) : nil
    }.filter { $0 > 0 && $0 < Int.max }
  return extra.sorted().map(Profile.init)
}
func nextProfile() -> Profile {
  var p = Profile(id: (profiles().last?.id ?? 0) + 1)
  while present(p.mapping) || present(p.shortcut) || present(p.root) || present(p.downloads) {
    p = Profile(id: p.id + 1)
  }
  return p
}
final class Settings: ObservableObject {
  @Published var monochrome = UserDefaults.standard.bool(forKey: "MonochromeMenuIcon") {
    didSet {
      UserDefaults.standard.set(monochrome, forKey: "MonochromeMenuIcon")
      iconChanged?(monochrome)
    }
  }
  var iconChanged: ((Bool) -> Void)?
  @Published var login = SMAppService.mainApp.status == .enabled
  @Published var pending = SMAppService.mainApp.status == .requiresApproval
  @Published var creating = false
  @Published var editing: Profile?
  @Published var importing = false
  @Published var transferring = false
  @Published var label = ""
  func refresh() {
    login = SMAppService.mainApp.status == .enabled
    pending = SMAppService.mainApp.status == .requiresApproval
  }
  func setLogin(_ enabled: Bool) {
    defer { refresh() }
    do {
      if enabled {
        if SMAppService.mainApp.status == .requiresApproval {
          SMAppService.openSystemSettingsLoginItems()
        } else if SMAppService.mainApp.status != .enabled {
          try SMAppService.mainApp.register()
          if SMAppService.mainApp.status == .requiresApproval {
            SMAppService.openSystemSettingsLoginItems()
          }
        }
      } else {
        try SMAppService.mainApp.unregister()
      }
    } catch { NSAlert(error: error).runModal() }
  }
  func newProfile() {
    if !creating && editing == nil && !importing && !transferring {
      label = ""
      creating = true
    }
  }
}
struct Panel: View {
  @ObservedObject var settings: Settings
  @State var list = profiles()
  @State var errorText = ""
  @State var busy = Set<Int>()
  let timer = Timer.publish(every: 2, on: .main, in: .common).autoconnect()
  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 14) {
        Image(
          nsImage: NSImage(
            contentsOf: Bundle.main.url(forResource: "ManagerHat", withExtension: "icns")!)!
        ).resizable().frame(width: 52, height: 52)
        VStack(alignment: .leading, spacing: 4) {
          Text("Cage Manager").font(.title.bold())
          Text("Independent profiles").foregroundStyle(.secondary)
        }
        Spacer()
        Button("Import…") { settings.importing = true }.controlSize(.large).help(
          "Import Existing Profile")
        Button {
          settings.newProfile()
        } label: {
          Label("Create", systemImage: "plus")
        }.buttonStyle(.borderedProminent).controlSize(.large).keyboardShortcut("n")
      }.padding(20)
      Divider()
      ScrollView {
        LazyVStack(spacing: 10) {
          if list.isEmpty {
            ContentUnavailableView(
              "No profiles yet", systemImage: "square.stack.3d.up",
              description: Text("Click Create or press ⌘N to add your first profile."))
          }
          ForEach(list) { p in
            HStack(spacing: 12) {
              Text("\(p.id)").font(.title3.bold().monospacedDigit()).foregroundStyle(
                Color.accentColor
              ).frame(width: 38, height: 38).background(
                Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 11))
              VStack(alignment: .leading, spacing: 5) {
                Text(p.title).font(.headline).lineLimit(1)
                Text(
                  exists(p.config)
                    ? (p.root.path as NSString).abbreviatingWithTildeInPath : "Setup required"
                ).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
              }
              Spacer()
              Button {
                settings.editing = p
              } label: {
                Image(systemName: "gearshape")
              }.help("Profile Settings").accessibilityLabel("Settings for " + p.name)
              Button {
                NSWorkspace.shared.activateFileViewerSelecting([p.shortcut])
              } label: {
                Image(systemName: "folder")
              }.help("Show shortcut in Finder")
              Button(p.livePID == nil ? "Launch" : "Show") {
                busy.insert(p.id)
                p.launch { msg in
                  busy.remove(p.id)
                  errorText = msg ?? ""
                }
              }.disabled(busy.contains(p.id)).frame(minWidth: 88)
            }.padding(14).background(.background, in: RoundedRectangle(cornerRadius: 14))
          }
        }.padding(18)
      }.background(Color.secondary.opacity(0.055))
      Divider()
      HStack {
        Toggle(
          "Open at Login",
          isOn: Binding(get: { settings.login }, set: { settings.setLogin($0) })
        ).toggleStyle(.checkbox)
          .help("Open only Cage Manager when you log in to macOS")
        if settings.pending {
          Button("Allow…") { SMAppService.openSystemSettingsLoginItems() }
        }
        Spacer()
        HStack(spacing: 5) {
          Text("Icon").foregroundStyle(.secondary).padding(.trailing, 2)
          ForEach([false, true], id: \.self) { mono in
            let chosen = settings.monochrome == mono
            let title = mono ? "Monochrome" : "Color"
            Button {
              settings.monochrome = mono
            } label: {
              HStack(spacing: 3) {
                Image(nsImage: menuBarIcon(mono))
                  .renderingMode(mono ? .template : .original)
                  .interpolation(.none)
                  .frame(width: 22, height: 20)
                Image(systemName: "checkmark").font(.system(size: 10, weight: .bold))
                  .foregroundStyle(Color.accentColor).opacity(chosen ? 1 : 0)
              }.frame(width: 50, height: 32)
                .background(
                  chosen ? Color.accentColor.opacity(0.13) : Color.secondary.opacity(0.08),
                  in: RoundedRectangle(cornerRadius: 9)
                )
                .overlay(
                  RoundedRectangle(cornerRadius: 9).strokeBorder(
                    chosen ? Color.accentColor : Color.secondary.opacity(0.2),
                    lineWidth: chosen ? 1.5 : 1)
                )
                .contentShape(Rectangle())
            }.buttonStyle(.plain).help(title + " menu bar icon").accessibilityLabel(
              title + " menu bar icon"
            ).accessibilityAddTraits(chosen ? .isSelected : [])
          }
        }
        Spacer()
        Button("Restore Shortcuts") {
          do { for p in list { try p.makeShortcut() } } catch {
            errorText = error.localizedDescription
          }
        }
      }.padding(16)
    }.frame(minWidth: 540, minHeight: 340).onReceive(timer) { _ in list = profiles() }
      .sheet(item: $settings.editing) { p in PathEditor(settings: settings, p: p, adding: false) }
      .sheet(isPresented: $settings.importing) {
        PathEditor(settings: settings, p: nextProfile(), adding: true)
      }
      .sheet(isPresented: $settings.creating) {
        VStack(alignment: .leading, spacing: 16) {
          Text("Create " + nextProfile().name).font(.title2.bold())
          Text(
            "This profile gets its own settings, downloads and disk. Set up your proxy and sign in when you first open Cage."
          ).fixedSize(horizontal: false, vertical: true)
          TextField("Profile label (optional)", text: $settings.label)
          HStack {
            Spacer()
            Button("Cancel") { settings.creating = false }.keyboardShortcut(.cancelAction)
            Button("Create") {
              settings.creating = false
              do {
                try nextProfile().create(
                  String(settings.label.trimmingCharacters(in: .whitespacesAndNewlines).prefix(48)))
                list = profiles()
              } catch { errorText = error.localizedDescription }
            }.keyboardShortcut(.defaultAction)
          }
        }.padding(24).frame(width: 400)
      }.alert(
        "Cage Manager",
        isPresented: Binding(get: { !errorText.isEmpty }, set: { if !$0 { errorText = "" } })
      ) {
        Button("OK") { errorText = "" }
      } message: {
        Text(errorText)
      }
  }
}
// Pixel coordinates keep the hat and tie readable at menu bar scale.
func menuBarIcon(_ mono: Bool = false) -> NSImage {
  if mono {
    let template = NSImage(size: NSSize(width: 20, height: 18), flipped: false) { _ in
      NSGraphicsContext.current?.shouldAntialias = false
      let glyph = [
        "      ########      ",
        "      ########      ",
        "                    ",
        "   ##############   ",
        "   ##############   ",
        "                    ",
        "   ##############   ",
        "   ###  ####  ###   ",
        "   ###  ####  ###   ",
        "   ###  ####  ###   ",
        " ################## ",
        " #####        ##### ",
        " ######  ##  ###### ",
        "   ##### ## #####   ",
        "   #### #### ####   ",
        "    # # #### # #    ",
        "    # #  ##  # #    ",
        "         ##         ",
      ]
      NSColor.black.setFill()
      for (y, line) in glyph.enumerated() {
        for (x, c) in line.enumerated() where c == "#" {
          NSBezierPath(rect: NSRect(x: x, y: 17 - y, width: 1, height: 1)).fill()
        }
      }
      return true
    }
    template.isTemplate = true
    template.accessibilityDescription = "Cage Manager"
    return template
  }
  let image = NSImage(size: NSSize(width: 20, height: 18), flipped: false) { _ in
    NSGraphicsContext.current?.shouldAntialias = false
    let orange = NSColor(srgbRed: 1, green: 0.42, blue: 0.21, alpha: 1)
    let ink = NSColor(white: 0.09, alpha: 1)
    let blue = NSColor(srgbRed: 0.10, green: 0.35, blue: 1, alpha: 1)
    let edge = NSColor.white.withAlphaComponent(0.82)
    func box(_ color: NSColor, _ x: Int, _ top: Int, _ w: Int, _ h: Int) {
      color.setFill()
      NSBezierPath(rect: NSRect(x: x, y: 18 - top - h, width: w, height: h)).fill()
    }
    box(orange, 3, 6, 14, 9)
    box(orange, 1, 10, 18, 3)
    for x in [4, 7, 12, 15] { box(orange, x, 15, 1, 2) }
    for x in [6, 12] { box(ink, x, 7, 2, 3) }
    box(edge, 5, 0, 10, 5)
    box(edge, 2, 3, 16, 3)
    box(ink, 6, 1, 8, 3)
    box(.systemYellow, 6, 3, 8, 1)
    box(ink, 3, 4, 14, 2)
    box(.white, 6, 11, 8, 1)
    box(.white, 7, 12, 6, 1)
    box(blue, 9, 11, 2, 6)
    box(blue, 8, 14, 4, 2)
    box(blue, 9, 17, 2, 1)
    return true
  }
  image.isTemplate = false
  image.accessibilityDescription = "Cage Manager"
  return image
}
final class Delegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate {
  lazy var settings = Settings()
  var status: NSStatusItem?
  func installMenu() {
    let item = NSStatusBar.system.statusItem(withLength: 26)
    let icon = menuBarIcon(settings.monochrome)
    settings.iconChanged = { [weak item] mono in item?.button?.image = menuBarIcon(mono) }
    item.button?.image = icon
    item.button?.toolTip = "Cage Manager"
    let menu = NSMenu()
    menu.delegate = self
    item.menu = menu
    status = item
  }
  private var outsideClick: Any?
  private var focusChange: NSObjectProtocol?
  private weak var trackingMenu: NSMenu?

  func menuWillOpen(_ menu: NSMenu) {
    stopWatching()
    trackingMenu = menu
    // Finder may already be active when the user clicks the desktop.
    // Watch only button presses delivered outside our process while tracking.
    outsideClick = NSEvent.addGlobalMonitorForEvents(matching: [
      .leftMouseDown, .rightMouseDown, .otherMouseDown,
    ]) { [weak menu] _ in
      menu?.cancelTrackingWithoutAnimation()
    }
    focusChange = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
    ) { [weak menu] note in
      guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
        app.processIdentifier != ProcessInfo.processInfo.processIdentifier
      else { return }
      menu?.cancelTrackingWithoutAnimation()
    }
  }
  func applicationDidResignActive(_ notification: Notification) {
    trackingMenu?.cancelTrackingWithoutAnimation()
  }
  func stopWatching() {
    if let outsideClick { NSEvent.removeMonitor(outsideClick) }
    if let focusChange { NSWorkspace.shared.notificationCenter.removeObserver(focusChange) }
    outsideClick = nil
    focusChange = nil
    trackingMenu = nil
  }
  func menuDidClose(_ menu: NSMenu) { stopWatching() }
  func menuNeedsUpdate(_ menu: NSMenu) {
    guard trackingMenu == nil else { return }
    menu.removeAllItems()
    settings.refresh()
    @discardableResult func add(_ name: String, _ selector: Selector, _ symbol: String)
      -> NSMenuItem
    {
      let row = menu.addItem(withTitle: name, action: selector, keyEquivalent: "")
      row.target = self
      row.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
      return row
    }
    add("Open Cage Manager", #selector(showWindow), "macwindow")
    if settings.transferring || settings.editing != nil || settings.importing || settings.creating {
      return
    }
    add("New Profile…", #selector(createProfile), "plus")
    add("Import Existing Profile…", #selector(importProfile), "square.and.arrow.down")
    let list = profiles()
    if !list.isEmpty {
      menu.addItem(.separator())
      for p in list {
        let active = p.livePID != nil
        add(
          (active ? "Show " : "Launch ") + p.title, #selector(runProfile(_:)),
          active ? "macwindow.on.rectangle" : "play.fill"
        ).tag = p.id
      }
    }
    menu.addItem(.separator())
    add("Restore Shortcuts", #selector(restore), "arrow.clockwise")
    let login = add(
      settings.pending ? "Allow Open at Login…" : "Open at Login", #selector(toggleLogin),
      "power")
    login.state = settings.login ? .on : .off
    menu.addItem(.separator())
    for mono in [false, true] {
      let row = add(mono ? "Monochrome Icon" : "Color Icon", #selector(selectIcon(_:)), "circle")
      row.image = menuBarIcon(mono)
      row.tag = mono ? 1 : 0
      row.state = settings.monochrome == mono ? .on : .off
    }
    menu.addItem(.separator())
    add("Quit Cage Manager", #selector(quitManager), "power.circle")
  }
  @objc func showWindow() {
    NSApp.setActivationPolicy(.regular)
    window?.deminiaturize(nil)
    window?.makeKeyAndOrderFront(nil)
    NSApp.activate()
  }
  @objc func importProfile() {
    showWindow()
    settings.importing = true
  }
  @objc func createProfile() {
    showWindow()
    settings.newProfile()
  }
  @objc func selectIcon(_ sender: NSMenuItem) { settings.monochrome = sender.tag == 1 }
  @objc func toggleLogin() { settings.setLogin(!settings.login) }
  private var quitPrompt: NSAlert?
  private var quitKeys: Any?

  private func installQuitShortcut() {
    // Limit confirmation to keyboard events in the manager. Explicit menu commands,
    // system termination and the numbered launchers keep their normal behavior.
    quitKeys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
      guard let self, modifiers == .command,
        event.characters(byApplyingModifiers: .command)?.lowercased() == "q"
          || event.charactersIgnoringModifiers?.lowercased() == "q"
      else { return event }
      if !event.isARepeat { self.confirmQuit() }
      return nil
    }
  }

  private func confirmQuit() {
    guard !settings.transferring else { NSSound.beep(); return }
    if let prompt = quitPrompt {
      prompt.buttons[1].performClick(nil)
      return
    }
    guard var parent = window else { return }
    if !parent.isVisible || parent.isMiniaturized { showWindow() }
    while let sheet = parent.attachedSheet { parent = sheet }
    let alert = NSAlert()
    alert.messageText = "Quit Cage Manager?"
    alert.informativeText =
      "Hide the window to keep Cage Manager in the menu bar. Press ⌘Q again to quit. Running Cage profiles will stay open."
    alert.addButton(withTitle: "Hide in Menu Bar").keyEquivalent = "\r"
    let quit = alert.addButton(withTitle: "Quit")
    quit.keyEquivalent = "q"
    quit.keyEquivalentModifierMask = .command
    alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
    quitPrompt = alert
    alert.beginSheetModal(for: parent) { [weak self] result in
      guard let self else { return }
      self.quitPrompt = nil
      switch result {
      case .alertFirstButtonReturn:
        DispatchQueue.main.async {
          if !self.settings.transferring { self.hideManager() }
        }
      case .alertSecondButtonReturn: DispatchQueue.main.async { self.quitManager() }
      default: break
      }
    }
  }

  private func hideManager() {
    window?.orderOut(nil)
    NSApp.setActivationPolicy(.accessory)
  }

  @objc func quitManager() { NSApp.terminate(nil) }
  @objc func restore() {
    do { for p in profiles() { try p.makeShortcut() } } catch {
      showWindow()
      NSAlert(error: error).runModal()
    }
  }
  @objc func runProfile(_ sender: NSMenuItem) {
    Profile(id: sender.tag).launch { [weak self] msg in
      if let msg = msg {
        self?.showWindow()
        let alert = NSAlert()
        alert.messageText = msg
        alert.runModal()
      }
    }
  }
  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    if launcher == nil && settings.transferring {
      NSSound.beep()
      return .terminateCancel
    }
    return .terminateNow
  }
  func windowShouldClose(_ sender: NSWindow) -> Bool {
    if settings.transferring || sender.attachedSheet != nil { return false }
    hideManager()
    return false
  }
  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool
  {
    if launcher == nil { showWindow() }
    return true
  }
  func applicationDidBecomeActive(_ notification: Notification) {
    if launcher == nil { settings.refresh() }
  }

  var window: NSWindow?
  func applicationDidFinishLaunching(_ notification: Notification) {
    if let n = launcher {
      Profile(id: n).launch { message in
        if let message = message {
          let alert = NSAlert()
          alert.messageText = message
          alert.runModal()
        }
        NSApp.terminate(nil)
      }
      return
    }
    if let url = Bundle.main.url(forResource: "ManagerHat", withExtension: "icns"),
      let icon = NSImage(contentsOf: url)
    {
      NSApp.applicationIconImage = icon
      NSApp.dockTile.display()
    }
    installMenu()
    installQuitShortcut()
    NSApp.setActivationPolicy(.regular)
    let menu = NSMenu()
    let item = menu.addItem(withTitle: "Cage Manager", action: nil, keyEquivalent: "")
    let appMenu = NSMenu()
    appMenu.addItem(
      withTitle: "Hide Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
    appMenu.addItem(
      withTitle: "Quit Cage Manager", action: #selector(NSApplication.terminate(_:)),
      keyEquivalent: "q")
    item.submenu = appMenu
    let edit = menu.addItem(withTitle: "Edit", action: nil, keyEquivalent: "")
    let sub = NSMenu(title: "Edit")
    for (t, s, k) in [
      ("Cut", "cut:", "x"), ("Copy", "copy:", "c"), ("Paste", "paste:", "v"),
      ("Select All", "selectAll:", "a"),
    ] { sub.addItem(withTitle: t, action: Selector(s), keyEquivalent: k) }
    edit.submenu = sub
    NSApp.mainMenu = menu
    let w = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 646, height: 440),
      styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
      backing: .buffered, defer: false)
    w.title = "Cage Manager"
    w.titleVisibility = .hidden
    w.titlebarAppearsTransparent = true
    w.contentView = NSHostingView(rootView: Panel(settings: settings).padding(.top, 18))
    w.setContentSize(NSSize(width: 646, height: 440))
    w.center()
    w.isReleasedWhenClosed = false
    window = w
    w.delegate = self
    showWindow()
  }
  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}
#if SELF_TEST
  try fm.createDirectory(
    at: home, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
  defer { try? fm.removeItem(at: home) }
  precondition(profiles().isEmpty)
  try nextProfile().create("Test")
  try nextProfile().create("")
  precondition(profiles().map(\.id) == [1, 2])
  for profile in profiles() {
    precondition(exists(profile.shortcut))
    precondition(exists(profile.downloads))
    precondition(exists(profile.root.appendingPathComponent("environment.json")))
    precondition(
      Bundle(url: profile.shortcut)?.object(forInfoDictionaryKey: "ProfileNumber") as? Int
        == profile.id)
  }
  try pathTests()
  try fm.removeItem(at: Profile(id: 1).shortcut)
  try Profile(id: 1).makeShortcut()
  try ".example-profile".write(
    to: store.appendingPathComponent("1.directory"), atomically: true, encoding: .utf8)
  precondition(Profile(id: 1).root.lastPathComponent == ".example-profile")
  try folder(Profile(id: 5).root)
  precondition(nextProfile().id == 6)
  print("OK: isolated profiles, numbered launchers, restore and collision handling")
#else
  let delegate = Delegate()
  let app = NSApplication.shared
  app.delegate = delegate
  app.run()
#endif
