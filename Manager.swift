import AppKit
import Combine
import Darwin
import ServiceManagement
import SwiftUI

let fm = FileManager.default
#if SELF_TEST
  let home = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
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
  if task.terminationStatus != 0 { throw Failure("Не удалось создать значок.") }
}
struct Profile: Identifiable {
  let id: Int
  var name: String { "Cage \(id)" }
  var root: URL {
    // Optional home-relative folder for profiles created by older launchers.
    let path = store.appendingPathComponent("\(id).directory")
    if let name = try? String(contentsOf: path, encoding: .utf8).trimmingCharacters(
      in: .whitespacesAndNewlines),
      name.hasPrefix("."), name.count > 2, !name.contains("/"), !name.contains("..")
    {
      return home.appendingPathComponent(name)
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
  var running: NSRunningApplication? {
    guard let data = try? Data(contentsOf: session),
      let rec = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      let pid = rec["pid"] as? Int32, let date = rec["date"] as? Double,
      let app = NSRunningApplication(processIdentifier: pid), app.bundleIdentifier == defaultsID,
      abs((app.launchDate?.timeIntervalSince1970 ?? 0) - date) < 0.001
    else { return nil }
    return app
  }
  func makeShortcut() throws {
    if exists(shortcut) {
      guard Bundle(url: shortcut)?.bundleIdentifier == "local.cagemanager.profile.\(id)" else {
        throw Failure("Имя \(name).app уже занято.")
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
      "CFBundlePackageType": "APPL", "CFBundleVersion": "1", "LSUIElement": true,
      "ProfileNumber": id,
    ]
    try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(
      to: contents.appendingPathComponent("Info.plist"))
    let signer = Process()
    signer.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
    signer.arguments = ["--force", "--sign", "-", tmp.path]
    try signer.run()
    signer.waitUntilExit()
    guard signer.terminationStatus == 0 else { throw Failure("Не удалось подписать ярлык.") }
    try fm.moveItem(at: tmp, to: shortcut)
  }
  func create(_ label: String) throws {
    #if !SELF_TEST
      guard exists(cage) else { throw Failure("Сначала установите /Applications/Cage.app.") }
    #endif
    try folder(store)
    guard id > 0, !exists(root), !exists(downloads), !exists(shortcut), !exists(marker) else {
      throw Failure("Папка или ярлык уже существует.")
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
    if let app = running {
      app.activate(options: [.activateAllWindows])
      complete(nil)
      return
    }
    guard exists(cage), exists(root), exists(root.appendingPathComponent("environment.json")),
      exists(marker)
    else {
      complete("Проверьте /Applications/Cage.app и каталог профиля.")
      return
    }
    let lockFD = open(store.appendingPathComponent("\(id).lock").path, O_CREAT | O_RDWR, 0o600)
    guard lockFD >= 0, flock(lockFD, LOCK_EX | LOCK_NB) == 0 else {
      if lockFD >= 0 { close(lockFD) }
      complete("Этот профиль уже запускается.")
      return
    }
    let opts = NSWorkspace.OpenConfiguration()
    opts.createsNewApplicationInstance = true
    opts.activates = true
    opts.environment = ["CLAUDE_CAGE_CONFIG": config.path]
    NSWorkspace.shared.openApplication(at: cage, configuration: opts) { app, error in
      DispatchQueue.main.async {
        defer { close(lockFD) }
        if let app = app, let date = app.launchDate {
          try? save(["pid": app.processIdentifier, "date": date.timeIntervalSince1970], session)
        }
        complete(error?.localizedDescription)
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
  while exists(p.shortcut) || exists(p.root) || exists(p.downloads) { p = Profile(id: p.id + 1) }
  return p
}
final class Settings: ObservableObject {
  @Published var login = SMAppService.mainApp.status == .enabled
  @Published var pending = SMAppService.mainApp.status == .requiresApproval
  @Published var creating = false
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
    if !creating {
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
            contentsOf: Bundle.main.url(forResource: "Manager", withExtension: "icns")!)!
        ).resizable().frame(width: 52, height: 52)
        VStack(alignment: .leading, spacing: 4) {
          Text("Cage Manager").font(.title.bold())
          Text("Независимые профили").foregroundStyle(.secondary)
        }
        Spacer()
        Button {
          settings.newProfile()
        } label: {
          Label("Создать", systemImage: "plus")
        }.buttonStyle(.borderedProminent).controlSize(.large).keyboardShortcut("n")
      }.padding(20)
      Divider()
      ScrollView {
        LazyVStack(spacing: 10) {
          if list.isEmpty {
            ContentUnavailableView(
              "Профилей пока нет", systemImage: "square.stack.3d.up",
              description: Text("Нажмите «Создать» или ⌘N, чтобы добавить первый профиль."))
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
                    ? "~/" + p.root.lastPathComponent : "Требуется первичная настройка"
                ).font(.caption).foregroundStyle(.secondary)
              }
              Spacer()
              Button {
                NSWorkspace.shared.activateFileViewerSelecting([p.shortcut])
              } label: {
                Image(systemName: "folder")
              }.help("Показать ярлык в Finder")
              Button(p.running == nil ? "Запустить" : "Показать") {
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
          "Запускать при входе",
          isOn: Binding(get: { settings.login }, set: { settings.setLogin($0) })
        ).toggleStyle(.checkbox)
          .help("При входе в macOS запускать только Cage Manager")
        if settings.pending {
          Button("Разрешить…") { SMAppService.openSystemSettingsLoginItems() }
        }
        Spacer()
        Button("Восстановить ярлыки") {
          do { for p in list { try p.makeShortcut() } } catch {
            errorText = error.localizedDescription
          }
        }
      }.padding(16)
    }.frame(minWidth: 540, minHeight: 340).onReceive(timer) { _ in list = profiles() }
      .sheet(isPresented: $settings.creating) {
        VStack(alignment: .leading, spacing: 16) {
          Text("Создать " + nextProfile().name).font(.title2.bold())
          Text(
            "У нового профиля будут свои настройки, загрузки и диск. При первом запуске настройте прокси и войдите в аккаунт."
          ).fixedSize(horizontal: false, vertical: true)
          TextField("Метка в менеджере (необязательно)", text: $settings.label)
          HStack {
            Spacer()
            Button("Отмена") { settings.creating = false }.keyboardShortcut(.cancelAction)
            Button("Создать") {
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
final class Delegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate {
  lazy var settings = Settings()
  var status: NSStatusItem?
  func installMenu() {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    let icon = NSImage(
      systemSymbolName: "square.stack.3d.up.fill", accessibilityDescription: "Cage Manager")
    icon?.isTemplate = true
    item.button?.image = icon
    item.button?.toolTip = "Cage Manager"
    let menu = NSMenu()
    menu.delegate = self
    item.menu = menu
    status = item
  }
  func menuNeedsUpdate(_ menu: NSMenu) {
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
    add("Открыть Cage Manager", #selector(showWindow), "macwindow")
    add("Создать профиль…", #selector(createProfile), "plus")
    let list = profiles()
    if !list.isEmpty {
      menu.addItem(.separator())
      for p in list {
        let active = p.running != nil
        add(
          (active ? "Показать " : "Запустить ") + p.title, #selector(runProfile(_:)),
          active ? "macwindow.on.rectangle" : "play.fill"
        ).tag = p.id
      }
    }
    menu.addItem(.separator())
    add("Восстановить ярлыки", #selector(restore), "arrow.clockwise")
    let login = add(
      settings.pending ? "Разрешить автозапуск…" : "Запускать при входе", #selector(toggleLogin),
      "power")
    login.state = settings.login ? .on : .off
    menu.addItem(.separator())
    add("Завершить Cage Manager", #selector(quitManager), "power.circle")
  }
  @objc func showWindow() {
    NSApp.setActivationPolicy(.regular)
    window?.deminiaturize(nil)
    window?.makeKeyAndOrderFront(nil)
    NSApp.activate()
  }
  @objc func createProfile() {
    showWindow()
    settings.newProfile()
  }
  @objc func toggleLogin() { settings.setLogin(!settings.login) }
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
  func windowShouldClose(_ sender: NSWindow) -> Bool {
    sender.orderOut(nil)
    NSApp.setActivationPolicy(.accessory)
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
    installMenu()
    NSApp.setActivationPolicy(.regular)
    let menu = NSMenu()
    let item = menu.addItem(withTitle: "Cage Manager", action: nil, keyEquivalent: "")
    let appMenu = NSMenu()
    appMenu.addItem(
      withTitle: "Скрыть окно", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
    appMenu.addItem(
      withTitle: "Завершить Cage Manager", action: #selector(NSApplication.terminate(_:)),
      keyEquivalent: "q")
    item.submenu = appMenu
    let edit = menu.addItem(withTitle: "Правка", action: nil, keyEquivalent: "")
    let sub = NSMenu(title: "Правка")
    for (t, s, k) in [
      ("Вырезать", "cut:", "x"), ("Копировать", "copy:", "c"), ("Вставить", "paste:", "v"),
      ("Выбрать всё", "selectAll:", "a"),
    ] { sub.addItem(withTitle: t, action: Selector(s), keyEquivalent: k) }
    edit.submenu = sub
    NSApp.mainMenu = menu
    let w = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 580, height: 420),
      styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
      backing: .buffered, defer: false)
    w.title = "Cage Manager"
    w.titleVisibility = .hidden
    w.titlebarAppearsTransparent = true
    w.contentView = NSHostingView(rootView: Panel(settings: settings).padding(.top, 18))
    w.setContentSize(NSSize(width: 580, height: 420))
    w.center()
    w.isReleasedWhenClosed = false
    window = w
    w.delegate = self
    showWindow()
  }
  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}
#if SELF_TEST
  try folder(home)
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
  try fm.removeItem(at: Profile(id: 1).shortcut)
  try Profile(id: 1).makeShortcut()
  try ".example-profile".write(
    to: store.appendingPathComponent("1.directory"), atomically: true, encoding: .utf8)
  precondition(Profile(id: 1).root.lastPathComponent == ".example-profile")
  try folder(Profile(id: 3).root)
  precondition(nextProfile().id == 4)
  print("OK: isolated profiles, numbered launchers, restore and collision handling")
#else
  let delegate = Delegate()
  let app = NSApplication.shared
  app.delegate = delegate
  app.run()
#endif
