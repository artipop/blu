import Foundation

/// A page that "builds itself" in front of you: the mock agent's result and the stage demo (D37).
/// Written to Caches, so it opens in the preview as an ordinary file page.
nonisolated enum DemoPreview {
    /// Writes the page for `instruction` and returns its file URL (nil if Caches is not writable).
    static func write(instruction: String, id: String) -> URL? {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appending(path: "blu/demo", directoryHint: .isDirectory)
        let file = base.appending(path: "\(id).html")
        do {
            try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
            try html(instruction: instruction).write(to: file, atomically: true, encoding: .utf8)
            return file
        } catch {
            return nil
        }
    }

    static func html(instruction: String) -> String {
        let title = instruction
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
        let done = String(localized: "Done")
        let language = Locale.current.language.languageCode?.identifier ?? "en"
        return """
        <!doctype html><html lang="\(language)"><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <title>\(title)</title>
        <style>
        :root { --bg:#0d1020; --card:#171b33; --ink:#eef0ff; --dim:#8d93b8; --a:#7c8cff; --b:#ff7ab6; }
        * { box-sizing:border-box; margin:0 }
        body { font:16px/1.5 -apple-system,system-ui; background:radial-gradient(1200px 600px at 20% -10%,#26306a,var(--bg));
               color:var(--ink); min-height:100vh; overflow-x:hidden }
        .in { opacity:0; transform:translateY(18px); transition:opacity .6s, transform .6s cubic-bezier(.2,.8,.2,1) }
        .in.on { opacity:1; transform:none }
        nav { display:flex; gap:28px; align-items:center; padding:22px 48px; border-bottom:1px solid #ffffff14 }
        nav b { font-size:20px; background:linear-gradient(90deg,var(--a),var(--b)); -webkit-background-clip:text; color:transparent }
        nav span { color:var(--dim) }
        .hero { padding:72px 48px 40px; max-width:980px }
        h1 { font-size:54px; line-height:1.05; letter-spacing:-.02em; min-height:1.1em }
        h1 .caret { display:inline-block; width:3px; height:.9em; background:var(--b); margin-left:4px; animation:blink 1s infinite }
        @keyframes blink { 50% { opacity:0 } }
        .lead { color:var(--dim); font-size:20px; margin-top:18px; max-width:620px }
        .btn { display:inline-block; margin-top:28px; padding:14px 26px; border-radius:14px; font-weight:600;
               background:linear-gradient(90deg,var(--a),var(--b)); color:#fff }
        .grid { display:grid; grid-template-columns:repeat(3,1fr); gap:20px; padding:20px 48px 60px }
        .card { background:var(--card); border:1px solid #ffffff12; border-radius:20px; padding:24px; min-height:150px }
        .card i { display:block; width:42px; height:42px; border-radius:12px; margin-bottom:16px;
                  background:linear-gradient(135deg,var(--a),var(--b)) }
        .card p { color:var(--dim); margin-top:6px }
        .bar { height:8px; border-radius:4px; background:#ffffff14; margin-top:16px; overflow:hidden }
        .bar div { height:100%; width:0; background:linear-gradient(90deg,var(--a),var(--b)); transition:width 1.6s ease }
        .toast { position:fixed; right:28px; bottom:28px; background:#1f8f5a; color:#fff; padding:12px 18px;
                 border-radius:12px; font-weight:600 }
        </style></head><body>
        <nav class="in"><b>\(String(localized: "Project"))</b><span>\(String(localized: "Home"))</span>\
        <span>\(String(localized: "Catalog"))</span><span>\(String(localized: "About"))</span></nav>
        <section class="hero"><h1 id="h"><span class="caret"></span></h1>
          <p class="lead in">\(String(localized: "An agent built this page: this is how a result looks when the blob scatters."))</p>
          <a class="btn in">\(String(localized: "Take a look"))</a></section>
        <section class="grid">
          <div class="card in"><i></i><b>\(String(localized: "Menu"))</b><p>\(String(localized: "Navigation on top, three sections."))</p>\
        <div class="bar"><div></div></div></div>
          <div class="card in"><i></i><b>\(String(localized: "Catalog"))</b><p>\(String(localized: "Cards appear one by one."))</p>\
        <div class="bar"><div></div></div></div>
          <div class="card in"><i></i><b>\(done)</b><p>\(String(localized: "Checked and built."))</p>\
        <div class="bar"><div></div></div></div>
        </section>
        <div class="toast in">✓ \(done)</div>
        <script>
        const text = \(jsonString(title.isEmpty ? done : title));
        const h = document.getElementById('h'), caret = h.firstChild;
        const items = [...document.querySelectorAll('.in')];
        const wait = ms => new Promise(r => setTimeout(r, ms));
        (async () => {
          await wait(500); items[0].classList.add('on'); await wait(350);
          for (const ch of text) { h.insertBefore(document.createTextNode(ch), caret); await wait(38); }
          for (const el of items.slice(1)) {
            await wait(420); el.classList.add('on');
            const bar = el.querySelector('.bar div'); if (bar) setTimeout(() => bar.style.width = '100%', 200);
          }
        })();
        </script></body></html>
        """
    }

    private static func jsonString(_ text: String) -> String {
        let data = (try? JSONEncoder().encode(text)) ?? Data("\"\"".utf8)
        return String(decoding: data, as: UTF8.self)
    }
}
