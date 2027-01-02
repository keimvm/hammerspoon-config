// 貼り付けの予約を試す入力欄。native は NSTextView、web は段落を持つ WebKit の contenteditable。
// probe.lua と $PROBE_DIR のファイルでやり取りする。本文の段落は | で区切る。
import Cocoa
import WebKit

let kind = CommandLine.arguments[1]
let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["PROBE_DIR"]!)
let app = NSApplication.shared
app.setActivationPolicy(.regular)

let window = NSWindow(contentRect: NSRect(x: kind == "web" ? 800 : 80, y: 250, width: 640, height: 420),
                      styleMask: [.titled, .closable], backing: .buffered, defer: false)
window.title = kind

let menu = NSMenu()
let edit = NSMenu(title: "Edit")
for (action, key) in [("copy:", "c"), ("paste:", "v")] {
    edit.addItem(withTitle: action, action: NSSelectorFromString(action), keyEquivalent: key)
}
menu.addItem(NSMenuItem())
menu.addItem(withTitle: "Edit", action: nil, keyEquivalent: "").submenu = edit
app.mainMenu = menu

let text = NSTextView(frame: window.contentView!.bounds)
text.font = .systemFont(ofSize: 22)
text.isRichText = false
let web = WKWebView(frame: window.contentView!.bounds)
web.loadHTMLString("""
<!DOCTYPE html><meta charset=utf-8><style>body{font:22px Helvetica}</style>
<div id=body contenteditable style="min-height:300px"></div>
<script>
const body = document.getElementById('body');
function load(text, pos, length) {
  body.replaceChildren(...text.split('|').map(line => {
    const p = document.createElement('p');
    p.append(line || document.createElement('br'));
    return p;
  }));
  const at = offset => {
    for (const p of body.children) {
      if (offset <= p.textContent.length) return p.textContent ? [p.firstChild, offset] : [p, 0];
      offset -= p.textContent.length + 1;
    }
  };
  body.focus();
  getSelection().setBaseAndExtent(...at(pos), ...at(pos + length));
}
function read() {
  return { text: [...body.children].map(p => p.textContent).join('|'), focus: document.hasFocus() };
}
</script>
""", baseURL: nil)
let field: NSView = kind == "web" ? web : text
window.contentView = field

func publish(_ value: String, focus: Bool) {
    let state: [String: Any] = ["text": value, "focus": focus && app.isActive && window.isKeyWindow]
    let data = try! JSONSerialization.data(withJSONObject: state)
    try! data.write(to: dir.appendingPathComponent(kind + ".out"), options: .atomic)
}

Timer.scheduledTimer(withTimeInterval: 0.02, repeats: true) { _ in
    let path = dir.appendingPathComponent(kind + ".in")
    if let data = try? Data(contentsOf: path),
       let request = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
        try! FileManager.default.removeItem(at: path)
        // 応答しないアプリを再現する。AX の問い合わせは時間切れになる。
        if let seconds = request["stall"] as? Double { return Thread.sleep(forTimeInterval: seconds) }
        if request["activate"] != nil {
            app.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }
        let value = request["text"] as! String, pos = request["pos"] as! Int, length = request["length"] as! Int
        app.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(field)
        if kind == "web" {
            let json = String(data: try! JSONSerialization.data(withJSONObject: [value]), encoding: .utf8)!
            web.evaluateJavaScript("load(\(json)[0], \(pos), \(length))")
        } else {
            text.string = value
            text.setSelectedRange(NSRange(location: pos, length: length))
        }
    }
    if kind == "web" {
        web.evaluateJavaScript("read()") { result, _ in
            guard let state = result as? [String: Any] else { return }
            publish(state["text"] as! String, focus: state["focus"] as! Bool)
        }
    } else {
        publish(text.string, focus: window.firstResponder == text)
    }
}
app.run()
