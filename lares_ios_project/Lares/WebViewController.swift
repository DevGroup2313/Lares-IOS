// LARES  |  Copyright (c) 2026 Yannie D. Forest. All rights reserved.
// NO LICENCE IS GRANTED. See LICENCE.txt.
//
// The window Lares runs in on iPhone and iPad. The whole app is the bundled
// page lares.html, served from nexus://app/ (a private address of the app's
// own, so the page keeps its settings as it would on a web address). Nothing
// is fetched from the network. What the page may ask of the app: the press felt
// under a finger, the colour round the page, and (from 0.15) to have a few bytes
// sealed and opened by this device's own security chip (Enclave.swift).

import CryptoKit
import LocalAuthentication
import Security
import UIKit
import WebKit

/// Serves the app's bundled page at nexus://app/lares.html, and nothing else.
final class AppSchemeHandler: NSObject, WKURLSchemeHandler {
    static let scheme = "nexus"

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url else { return }
        let path = url.path
        guard path.isEmpty || path == "/" || path == "/lares.html",
              let file = Bundle.main.url(forResource: "lares", withExtension: "html"),
              let data = try? Data(contentsOf: file) else {
            task.didFailWithError(NSError(domain: NSURLErrorDomain, code: NSURLErrorFileDoesNotExist))
            return
        }
        let headers = ["Content-Type": "text/html; charset=utf-8",
                       "Content-Length": "\(data.count)",
                       "Cache-Control": "no-store"]
        guard let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers) else {
            task.didFailWithError(NSError(domain: NSURLErrorDomain, code: NSURLErrorUnknown))
            return
        }
        task.didReceive(response)
        task.didReceive(data)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}
}

/// Holds the window weakly for the page's messages, so the window is not kept alive by them.
final class WeakHandler: NSObject, WKScriptMessageHandler {
    private weak var target: WKScriptMessageHandler?
    init(_ target: WKScriptMessageHandler) { self.target = target }
    func userContentController(_ uc: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(uc, didReceive: message)
    }
}

final class WebViewController: UIViewController, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
    private var webView: WKWebView!
    /// the page's own day paper (#EEF2FB), shown while the page opens
    private let paper = UIColor(red: 0xEE / 255.0, green: 0xF2 / 255.0, blue: 0xFB / 255.0, alpha: 1)
    private let nightPaper = UIColor(red: 0x0B / 255.0, green: 0x10 / 255.0, blue: 0x1E / 255.0, alpha: 1)
    /// the page's theme, as it last said: dark text in the status bar by day, light at night
    private var darkPage = false
    /// the press felt under a finger (her words, 4 December 2026: "the buttons feel empty with no heavy press")
    private let tap = UIImpactFeedbackGenerator(style: .heavy)
    private var selfTestStarted = false
    /// test mode only: a hidden window that tries other addresses, one after another
    private var probeView: WKWebView?
    private var probeBases: [URL]?
    private var probeResults: [String] = []
    private var probeTurn = 0

    override func loadView() {
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(AppSchemeHandler(), forURLScheme: AppSchemeHandler.scheme)
        let uc = config.userContentController
        uc.addUserScript(WKUserScript(source: WebViewController.startJS, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        uc.add(WeakHandler(self), name: "nxTouch")
        uc.add(WeakHandler(self), name: "nxLook")
        uc.add(WeakHandler(self), name: "nxVault")
        uc.add(WeakHandler(self), name: "nxTest")
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.websiteDataStore = .default()

        webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.isOpaque = false
        webView.backgroundColor = paper
        webView.scrollView.backgroundColor = paper
        webView.underPageBackgroundColor = paper
        // the owner's rule for every app in the family: no scroll bar is ever drawn; everything still scrolls
        webView.scrollView.showsVerticalScrollIndicator = false
        webView.scrollView.showsHorizontalScrollIndicator = false
        // 0.12: Safari's Web Inspector, which could read and change the page from a Mac, is shut in the app that is
        // installed; only a build made for testing on a developer's own Mac opens it.
        #if DEBUG
        if #available(iOS 16.4, *) { webView.isInspectable = true }
        #else
        if #available(iOS 16.4, *) { webView.isInspectable = false }
        #endif

        // The page keeps to the safe area (clear of the status bar, the camera and the home indicator); the space
        // round it takes the page's own colour, so nothing shows a seam.
        let root = UIView()
        root.backgroundColor = paper
        webView.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(webView)
        let safe = root.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            webView.topAnchor.constraint(equalTo: safe.topAnchor),
            webView.bottomAnchor.constraint(equalTo: safe.bottomAnchor),
            webView.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
        ])
        view = root
        tap.prepare()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        if let url = URL(string: "\(AppSchemeHandler.scheme)://app/lares.html") {
            webView.load(URLRequest(url: url))
        }
    }

    override var preferredStatusBarStyle: UIStatusBarStyle { darkPage ? .lightContent : .darkContent }

    /// The page says its theme and its colour (a CSS rgb() string); the status bar's text and the colour round the
    /// page follow.
    func setAppearance(dark: Bool, back: String) {
        darkPage = dark
        let bg = WebViewController.color(back) ?? (dark ? nightPaper : paper)
        view.backgroundColor = bg
        webView.backgroundColor = bg
        webView.scrollView.backgroundColor = bg
        webView.underPageBackgroundColor = bg
        setNeedsStatusBarAppearanceUpdate()
    }

    /// "rgb(21, 16, 29)" or "rgba(21, 16, 29, 0.9)" to a colour; nil for anything else (a transparent colour included).
    static func color(_ css: String) -> UIColor? {
        guard css.hasPrefix("rgb") else { return nil }
        let nums = css.split(whereSeparator: { !"0123456789.".contains($0) }).compactMap { Double($0) }
        guard nums.count >= 3 else { return nil }
        let a = nums.count >= 4 ? nums[3] : 1
        guard a > 0.5 else { return nil }
        return UIColor(red: nums[0] / 255, green: nums[1] / 255, blue: nums[2] / 255, alpha: 1)
    }

    // MARK: the page's messages

    func userContentController(_ uc: WKUserContentController, didReceive message: WKScriptMessage) {
        switch message.name {
        case "nxTouch":
            tap.impactOccurred()
            tap.prepare()
        case "nxLook":
            if let d = message.body as? [String: Any] {
                setAppearance(dark: (d["dark"] as? Bool) ?? false, back: (d["bg"] as? String) ?? "")
            }
        case "nxVault":
            // Lares' own page in the app's own window, and nothing else
            let from = message.frameInfo
            guard from.isMainFrame, from.securityOrigin.protocol == AppSchemeHandler.scheme, from.securityOrigin.host == "app",
                  message.webView === webView, let d = message.body as? [String: Any], let op = d["op"] as? String,
                  let n = d["n"] as? Int else { return }
            Store.ask(op, d["arg"] as? [String: Any] ?? [:], UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone") { [weak self] answer in self?.tell(n, answer) }
        case "nxTest":
            print("LARES_SELFTEST PAGE \(message.body)")
            if probeView == nil, probeBases == nil { probeOrigins() }
        case "nxProbe":
            probeResults.append((message.body as? String) ?? "{}")
            nextProbe()
        default:
            break
        }
    }

    // MARK: the page's answers from the device's own security chip (from 0.15)

    private func tell(_ n: Int, _ answer: [String: Any]) {
        guard let url = webView.url, url.scheme == AppSchemeHandler.scheme, url.host == "app",
              let data = try? JSONSerialization.data(withJSONObject: answer), let json = String(data: data, encoding: .utf8) else { return }
        webView.evaluateJavaScript("window.__sg&&window.__sg.keyBack(\(n),\(json))", completionHandler: nil)
    }

    // MARK: navigation: the page stays in the app; a web link goes to Safari

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = action.request.url else { decisionHandler(.cancel); return }
        let scheme = url.scheme?.lowercased() ?? ""
        if scheme == AppSchemeHandler.scheme || scheme == "about" || scheme == "blob" || scheme == "data" {
            decisionHandler(.allow)
            return
        }
        if scheme == "http" || scheme == "https" || scheme == "mailto" {
            UIApplication.shared.open(url)
        }
        decisionHandler(.cancel)
    }

    // a link the page opens in a new window goes to Safari; the page stays
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = navigationAction.request.url, ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
            UIApplication.shared.open(url)
        }
        return nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        // the cloud build starts the app in the iPhone simulator with -nexus_selftest: the page reports what it holds
        if ProcessInfo.processInfo.arguments.contains("-nexus_selftest"), !selfTestStarted {
            selfTestStarted = true
            #if targetEnvironment(simulator)
            Store.tries()
            #endif
            webView.evaluateJavaScript(WebViewController.selfTestJS, completionHandler: nil)
        }
    }

    /// Test mode only: the same check at nexus://app/ (the app's address), nexus://localhost/, http://localhost/ and a
    /// file address, each on a blank page in a hidden window, so one build shows which addresses give the sign-in what it needs.
    private func probeOrigins() {
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(AppSchemeHandler(), forURLScheme: AppSchemeHandler.scheme)
        config.userContentController.add(WeakHandler(self), name: "nxProbe")
        config.websiteDataStore = .default()
        let v = WKWebView(frame: CGRect(x: 0, y: 0, width: 4, height: 4), configuration: config)
        v.isHidden = true
        view.addSubview(v)
        probeView = v
        probeBases = ["nexus://app/", "nexus://localhost/", "http://localhost/"].compactMap { URL(string: $0) } + [Bundle.main.bundleURL]
        nextProbe()
    }

    private func nextProbe() {
        guard let v = probeView, var bases = probeBases else { return }
        probeTurn += 1
        if bases.isEmpty {
            print("LARES_SELFTEST ORIGINS [\(probeResults.joined(separator: ","))]")
            v.removeFromSuperview()
            probeView = nil
            return
        }
        let base = bases.removeFirst()
        probeBases = bases
        let turn = probeTurn
        v.loadHTMLString(WebViewController.probePageHTML, baseURL: base)
        // a page that never answers is noted, and the next address is tried
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in
            guard let self = self, self.probeTurn == turn, self.probeView != nil else { return }
            self.probeResults.append("{\"href\":\"\(base.absoluteString)\",\"error\":\"no answer\"}")
            self.nextProbe()
        }
    }

    /// If the page's process is ever ended by the system (memory), bring it back.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        webView.reload()
    }

    // MARK: alert, confirm and prompt from the page

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        let a = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler() })
        present(a, animated: true)
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        let a = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in completionHandler(false) })
        a.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler(true) })
        present(a, animated: true)
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (String?) -> Void) {
        let a = UIAlertController(title: nil, message: prompt, preferredStyle: .alert)
        a.addTextField { $0.text = defaultText }
        a.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in completionHandler(nil) })
        a.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler(a.textFields?.first?.text) })
        present(a, animated: true)
    }

    // Given to the page before its own code runs: it is inside the Lares app (so its sound leaves the sound session to
    // the app, and a press is felt through nxTouch), and it says its theme whenever it changes.
    static let startJS = """
    (function(){window.__nexusApp="ios";window.__nxErrors=[];
    window.addEventListener("error",function(e){try{if(window.__nxErrors.length<5)window.__nxErrors.push(String(e.message||e));}catch(x){}});
    function say(){try{var d=document.documentElement,b=document.body||d;window.webkit.messageHandlers.nxLook.postMessage(
    {dark:d.getAttribute("data-mode")==="night",bg:getComputedStyle(b).backgroundColor});}catch(x){}}
    function later(){say();setTimeout(say,700);}
    document.addEventListener("DOMContentLoaded",function(){later();
    try{new MutationObserver(later).observe(document.documentElement,{attributes:true,attributeFilter:["data-mode","data-pal"]});}catch(x){}});
    })();
    """

    // What the sign-in needs from the web view (from 0.8): a secure context, the browser's own cryptography (PBKDF2,
    // AES-GCM, ECDSA P-256 with its keys exported and taken back) and the page's storage. Run once, in test mode only.
    static let probeJS = """
    (function(){if(window.__nxProbe)return;var o={done:false};window.__nxProbe=o;var c=window.crypto,s=c&&c.subtle;o.href=String(location.href).slice(0,40);o.secure=!!window.isSecureContext;o.subtle=!!s;try{localStorage.setItem('nexus-selftest','1');o.storage=localStorage.getItem('nexus-selftest')==='1';localStorage.removeItem('nexus-selftest');}catch(e){o.storage=false;}if(!s){o.done=true;return;}var te=new TextEncoder(),ad=te.encode('nexus-selftest'),iv=c.getRandomValues(new Uint8Array(12)),t0=Date.now();function later(ms){return new Promise(function(r){setTimeout(r,ms);});}function until(f,n){return new Promise(function(yes,no){(function go(){var v;try{v=f();}catch(e){v=null;}if(v){yes(v);return;}if(n--<1){no(new Error('waited in vain: '+String(f).slice(0,60)));return;}setTimeout(go,150);})();});}function rules(){window.__nxRan=0;var e=document.createElement('script');e.textContent='window.__nxRan=1';document.body.appendChild(e);e.remove();o.noscript=window.__nxRan===0;return fetch(location.href).then(function(){o.nofetch=false;},function(){o.nofetch=true;});}function worker(){return new Promise(function(r){try{var w=new Worker(URL.createObjectURL(new Blob(['postMessage(1)'],{type:'text/javascript'})));w.onmessage=function(){o.worker=true;r();};w.onerror=function(){o.worker=false;r();};setTimeout(r,3000);}catch(e){o.worker=false;r();}});}function q(x){return document.querySelector(x);}function put(n,v){q('#sgCard [name='+n+']').value=v;}function next(){q('#sgCard button[type=submit]').click();}function walk(){var had={},i,t2=Date.now(),pw='quiet-lantern-brook-41',words=[];for(i=0;i<localStorage.length;i++)had[localStorage.key(i)]=1;if(had['nexus-signin-people']||had['nexus-signin-mark']||had['nexus-signin-lock@owner']){o.walk='a household is here';return;}function clean(){for(var j=localStorage.length-1;j>=0;j--){var k=localStorage.key(j);if(!had[k])localStorage.removeItem(k);}}function sheet(){var t3=Date.now(),rows,kept;function open(s){q('#sgKey').click();return until(function(){return q('#sgMenu [data-sgm=sheet]');},20).then(function(e){e.click();return until(function(){return q(s);},40);});}return open('#sgCard [name=p]').then(function(){put('p',pw);next();return until(function(){return document.querySelectorAll('#sgCard .sg-code li').length===4;},300);}).then(function(){rows=Array.from(document.querySelectorAll('#sgCard .sg-code li')).map(function(l){return l.textContent.replace(/[^0-9A-Z]/g,'');});next();return until(function(){return q('#sgCard [name=rw]');},40);}).then(function(){put('rw',rows[parseInt(q('#sgCard .sg-f>span').textContent.replace(/[^0-9]/g,''),10)-1]);next();return until(function(){return document.getElementById('introDoor').hidden&&window.__sg.state().sheet;},400);}).then(function(){return window.__sg.room.get('storage');}).then(function(v){kept=v.a==='kept';return open('#sgCard [data-sg=sheetcode]');}).then(function(){next();return until(function(){return q('#sgCard [name=sk]');},40);}).then(function(){put('ph',words.join(' '));put('sk',rows.join(' '));next();return until(function(){return /Both papers are right/.test((q('#sgCard .sg-msg')||{}).textContent||'');},300);}).then(function(){o.sheet=kept;o.sheetms=Date.now()-t3;});}function store(){var t4=Date.now(),g=window.__sg.state().store,had2=Object.keys(localStorage);o.store=g;if(!g.on)return;window.__nx.room('people');return until(function(){return q('#room .rhead [data-a=sgAdd]');},40).then(function(e){e.click();return until(function(){return q('#sgCard [name=name]');},40);}).then(function(){put('name','Cleo');q('#sgCard [data-sg=lvl][data-v=little]').click();q('#sgCard [data-sg=pw][data-v=none]').click();next();return until(function(){return /is on the door now/.test(q('#sgCard').textContent);},200);}).then(function(){next();return until(function(){return document.getElementById('introDoor').hidden;},100);}).then(function(){var k=Object.keys(localStorage).filter(function(x){return had2.indexOf(x)<0&&/^nexus-signin-lock@/.test(x);})[0],r=JSON.parse(localStorage.getItem(k));o.quiet=!!r.dev.b&&!r.dev.iv&&!localStorage.getItem('nexus-signin-device');o.storems=Date.now()-t4;if(['face','touch','finger','code'].indexOf(g.by)<0)return;q('#sgKey').click();return until(function(){return q('#sgMenu [data-sgm=here]');},20).then(function(e){e.click();return until(function(){return q('#sgCard .sg-note');},40);}).then(function(){next();return until(function(){return q('#sgCard [name=p]');},40);}).then(function(){put('p',pw);next();return until(function(){var m=(q('#sgCard .sg-msg')||{}).textContent||'';if(m)o.heresaid=m;return document.getElementById('introDoor').hidden&&window.__sg.state().here;},400);}).then(function(){var h=JSON.parse(localStorage.getItem('nexus-signin-lock@owner')).dek.hw;o.here=h.length===1&&!!h[0].b;if(!o.here)return;var g2=window.__sg,kb=g2.keyBack;return new Promise(function(yes){setTimeout(yes,45000);g2.keyBack=function(n,a){if(n!==90001)return kb(n,a);o.again=!!(a&&a.d);if(!o.again)o.againsaid=String(a&&a.why);yes();};window.webkit.messageHandlers.nxVault.postMessage({op:'open',n:90001,arg:{b:h[0].b}});}).then(function(){g2.keyBack=kb;});});});}return until(function(){return window.__sg&&window.__sg.ready&&q('#ndStars .star');},80).then(function(e){e.click();return until(function(){return q('#sgCard [name=p1]');},40);}).then(function(){put('name','Test');put('p1',pw);put('p2',pw);next();return until(function(){return document.querySelectorAll('#sgCard .sg-words li').length===10;},200);}).then(function(){words=Array.from(document.querySelectorAll('#sgCard .sg-words li')).map(function(l){return l.textContent.trim();});next();return until(function(){return q('#sgCard [name=w1]');},40);}).then(function(){var a=Array.from(document.querySelectorAll('#sgCard .sg-f>span:first-child')).map(function(e){return parseInt(e.textContent.replace(/[^0-9]/g,''),10);});put('w1',words[a[0]-1]);put('w2',words[a[1]-1]);next();return until(function(){return document.getElementById('introDoor').hidden;},200);}).then(function(){var g=window.__sg.state();o.kdf=g.kdf.name+' '+(g.kdf.m?Math.round(g.kdf.m/1024)+' MB x '+g.kdf.t:g.kdf.iter);o.held=g.held.join();return window.__sg.room.put('storage',{a:'kept'});}).then(function(){return window.__sg.room.get('storage');}).then(function(v){o.walk=v.a==='kept'&&o.held==='little,some,all';o.walkms=Date.now()-t2;return sheet();}).then(store).then(clean,function(e){clean();throw e;});}function seal(k){return s.encrypt({name:'AES-GCM',iv:iv,additionalData:ad},k,te.encode('sealed')).then(function(x){return s.decrypt({name:'AES-GCM',iv:iv,additionalData:ad},k,x);}).then(function(p){return new TextDecoder().decode(p)==='sealed';});}s.importKey('raw',te.encode('selftest passkey'),'PBKDF2',false,['deriveKey']).then(function(b){return s.deriveKey({name:'PBKDF2',hash:'SHA-256',salt:c.getRandomValues(new Uint8Array(16)),iterations:100000},b,{name:'AES-GCM',length:256},false,['encrypt','decrypt']);}).then(function(k){o.ms=Date.now()-t0;return seal(k);}).then(function(v){o.aes=v;return s.importKey('raw',c.getRandomValues(new Uint8Array(32)),{name:'AES-GCM'},false,['encrypt','decrypt']).then(seal);}).then(function(v){o.raw=v;return s.generateKey({name:'ECDSA',namedCurve:'P-256'},true,['sign','verify']);}).then(function(kp){var m=te.encode('household');return s.sign({name:'ECDSA',hash:'SHA-256'},kp.privateKey,m).then(function(g){return s.verify({name:'ECDSA',hash:'SHA-256'},kp.publicKey,g,m);}).then(function(v){o.ecdsa=v;return s.exportKey('pkcs8',kp.privateKey);}).then(function(p8){o.pkcs8=p8.byteLength>0;return s.importKey('pkcs8',p8,{name:'ECDSA',namedCurve:'P-256'},false,['sign']);}).then(function(){o.reimport=true;return s.exportKey('spki',kp.publicKey);}).then(function(sp){return s.importKey('spki',sp,{name:'ECDSA',namedCurve:'P-256'},false,['verify']);}).then(function(){o.spki=true;});}).then(function(){return Promise.all([1,2].map(function(){return s.generateKey({name:'ECDH',namedCurve:'P-256'},true,['deriveBits']);}));}).then(function(k){return Promise.all([s.deriveBits({name:'ECDH',public:k[1].publicKey},k[0].privateKey,256),s.deriveBits({name:'ECDH',public:k[0].publicKey},k[1].privateKey,256),s.exportKey('pkcs8',k[0].privateKey),s.exportKey('spki',k[0].publicKey)]);}).then(function(b){var x=new Uint8Array(b[0]),y=new Uint8Array(b[1]);o.ecdh=x.length===32&&x.every(function(v,i){return v===y[i];})&&b[2].byteLength>0&&b[3].byteLength>0;return s.importKey('raw',b[0],'HKDF',false,['deriveKey']);}).then(function(k){return s.deriveKey({name:'HKDF',hash:'SHA-256',salt:new Uint8Array(32),info:te.encode('selftest')},k,{name:'AES-GCM',length:256},false,['encrypt','decrypt']).then(seal);}).then(function(v){o.hkdf=v;if(typeof LaresArgon2!=='function')return;var t1=Date.now(),salt=new Uint8Array(16).fill(7),h=LaresArgon2()(te.encode('correct horse'),salt,2,19456,1,32);o.argonms=Date.now()-t1;o.argon=Array.from(h).map(function(x){return ('0'+x.toString(16)).slice(-2);}).join('')==='7132e6a6028b7abb94eb36beb767146777cd7c75426211a827c8a7a5c50d7307';return rules().then(worker).then(walk);}).catch(function(e){o.error=String(e&&e.name||e)+': '+String(e&&e.message||'').slice(0,80);}).then(function(){o.done=true;});})();
    """

    static let selfTestJS = """
    (function(){setTimeout(function(){var r;try{r={title:document.title,sound:typeof window.NXSound!=="undefined",
    drawing:typeof window.NX3!=="undefined",app:window.__nexusApp||"",chars:document.documentElement.outerHTML.length,
    errors:(window.__nxErrors||[]).slice(0,3)};}catch(e){r={error:String(e)};}
    """ + probeJS + """
    var n=0;(function wait(){var o=window.__nxProbe||{};if(o.done||n++>1200){r.crypto=o;
    window.webkit.messageHandlers.nxTest.postMessage(JSON.stringify(r));return;}setTimeout(wait,200);})();},3000);})();
    """

    /// The same check on a blank page at other addresses, in a hidden window: which addresses give the page what the sign-in needs.
    static let probePageHTML = """
    <!doctype html><meta charset="utf-8"><title>probe</title><script>
    """ + probeJS + """
    var n=0;(function wait(){var o=window.__nxProbe||{};if(o.done||n++>100){
    window.webkit.messageHandlers.nxProbe.postMessage(JSON.stringify(o));return;}setTimeout(wait,200);})();
    </script>
    """
}

/// What the page asks of the device's own security chip (from 0.15), and the device's question before it answers. Apart
/// from the window, for the chip works on a thread of its own; every answer is given on the screen's.
private enum Store {
    /// One thing at a time: the chip's own question stands on the screen while it waits.
    private static let line = DispatchQueue(label: "lares.enclave")

    /// How this device can ask, looked at anew each time: the face or finger if one is enrolled, else its code.
    private static func asks() -> (by: String, way: Enclave.Way)? {
        let c = LAContext()
        var no: NSError?
        // shut after too many tries, a face or finger is still the way: the person is told how to open it again
        if c.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &no) || no?.code == LAError.biometryLockout.rawValue {
            if c.biometryType == .faceID { return ("face", .own) }
            if c.biometryType == .touchID { return ("touch", .own) }
        }
        return c.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) ? ("code", .code) : nil
    }

    static func ask(_ op: String, _ arg: [String: Any], _ what: String, _ done: @escaping ([String: Any]) -> Void) {
        func answer(_ o: [String: Any]) { DispatchQueue.main.async { done(o) } }
        func bytes(_ name: String, _ most: Int) -> Data? {
            guard let t = arg[name] as? String, let d = Data(base64Encoded: t), !d.isEmpty, d.count <= most else { return nil }
            return d
        }
        switch op {
        case "look":
            line.async {
                answer(["on": Enclave.works, "kind": "enclave", "hard": true, "by": asks()?.by ?? "unset", "what": what])
            }
        case "seal":
            guard let d = bytes("d", 4096) else { answer(["why": "odd"]); return }
            let ask = arg["ask"] as? Bool ?? false
            line.async {
                do {
                    var by = "quiet", way = Enclave.Way.quiet
                    if ask {
                        guard let a = asks() else { throw Enclave.Why("unset") }
                        (by, way) = (a.by, a.way)
                    }
                    answer(["b": try Enclave.seal(d, way).base64EncodedString(), "by": by])
                } catch { answer(["why": why(error)]) }
            }
        case "open":
            guard let b = bytes("b", 16384), let way = try? Enclave.way(of: b) else { answer(["why": "odd"]); return }
            let say = arg["say"] as? String == "add" ? "Seal your space with this \(what)" : "Open your space"
            func give(_ asked: LAContext?) {
                line.async {
                    do { answer(["d": try Enclave.open(b, asked).base64EncodedString()]) } catch { answer(["why": why(error)]) }
                    asked?.invalidate()
                }
            }
            guard way != .quiet else { give(nil); return }
            guard asks() != nil, let rule = try? Enclave.rule(way) else { answer(["why": "changed"]); return }
            let asked = LAContext()
            asked.localizedFallbackTitle = ""
            if ProcessInfo.processInfo.arguments.contains("-nexus_selftest") { print("LARES_SELFTEST ASKS") }
            asked.evaluateAccessControl(rule, operation: .useKeyKeyExchange, localizedReason: say) { ok, error in
                #if targetEnvironment(simulator)
                // where a simulator does not know this question, the plain one stands in for it. No real device has these lines
                if !ok, why(error) == "odd" {
                    asked.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: say) { ok, error in
                        if ok { give(asked) } else { answer(["why": why(error)]) }
                    }
                    return
                }
                #endif
                if ok { give(asked) } else { answer(["why": why(error)]) }
            }
        case "forget":
            // the chip keeps nothing of Lares': what it sealed is gone once the page lets it go
            answer([:])
        default:
            answer(["why": "odd"])
        }
    }

    /// The system's reasons, in the few codes the page has words for.
    private static func why(_ error: Error?) -> String {
        #if targetEnvironment(simulator)
        print("LARES_SELFTEST REFUSED", short(error))
        #endif
        if let e = error as? Enclave.Why { return e.code }
        if let e = error as? LAError {
            switch e.code {
            case .userCancel, .systemCancel, .appCancel, .userFallback, .notInteractive, .invalidContext: return "cancel"
            case .authenticationFailed: return "no"
            case .biometryLockout: return "shut"
            case .passcodeNotSet: return "unset"
            case .biometryNotEnrolled, .biometryNotAvailable: return "changed"
            default: return "odd"
            }
        }
        // the chip itself refused: its key was made for another face, another device, or before this one was set up anew
        return "changed"
    }

    #if targetEnvironment(simulator)
    private static func short(_ error: Error?) -> String {
        guard let error = error else { return "without a reason" }
        return "\(error as NSError)".replacingOccurrences(of: "\n", with: " ")
    }

    /// In the simulator only: which keys its chip makes at all, so that a limit of the simulator can be told from a fault of Lares'.
    static func tries() {
        line.async {
            for (kept, when) in [("unlocked", kSecAttrAccessibleWhenUnlockedThisDeviceOnly), ("with a code set", kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly)] {
                for (asks, flags) in [("quiet", [.privateKeyUsage]), ("code", [.privateKeyUsage, .devicePasscode]), ("own", [.privateKeyUsage, .biometryCurrentSet])] as [(String, SecAccessControlCreateFlags)] {
                    var said = "no such rule"
                    if let rule = SecAccessControlCreateWithFlags(nil, when, flags, nil) {
                        do { _ = try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: rule); said = "made" } catch { said = short(error) }
                    }
                    print("LARES_SELFTEST CHIP a key that asks: \(asks); kept: \(kept): \(said)")
                }
            }
        }
    }
    #endif
}
